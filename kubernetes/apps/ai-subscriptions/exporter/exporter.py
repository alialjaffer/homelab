#!/usr/bin/env python3
"""Prometheus exporter for AI coding subscriptions.

Sources
-------
OmniRoute  (in-cluster, http://omniroute.omniroute.svc.cluster.local:20128)
    The single place every AI subscription key is registered. It already polls
    each provider's own quota endpoint, so it owns the only real usage history
    we have. Two management endpoints are used, both behind the OmniRoute login
    (password from the OMNROUTE management secret, never an API key):
      /api/usage/utilization?range=7d  -> per provider/window remaining percent
      /api/provider-stats              -> request and token counters
    The quota snapshots it returns are hourly buckets, seven days deep.

OpenKodo   (https://api.openkodo.dev)
    Not registered in OmniRoute, so it is polled directly. Its plugin usage
    endpoint reports the three rolling spend windows as used/cap pairs.

Everything is exported as gauges with a `provider` label so a single Grafana
dashboard can compare subscriptions regardless of what each one meters.
"""

from __future__ import annotations

import json
import logging
import os
import ssl
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

LOG = logging.getLogger("ai-subs-exporter")

LISTEN_PORT = int(os.environ.get("PORT", "9101"))
OMNIROUTE_URL = os.environ.get("OMNIROUTE_URL", "http://omniroute.omniroute.svc.cluster.local:20128")
OMNIROUTE_PASSWORD = os.environ.get("OMNIROUTE_PASSWORD", "")
OPENKODO_URL = os.environ.get("OPENKODO_URL", "https://api.openkodo.dev")
OPENKODO_KEY = os.environ.get("OPENKODO_KEY", "")
SCRAPE_TIMEOUT = float(os.environ.get("SCRAPE_TIMEOUT_SECONDS", "25"))
HTTP_TIMEOUT = float(os.environ.get("HTTP_TIMEOUT_SECONDS", "15"))

# Monthly price per subscription, in USD. These are the prices the owner pays,
# not what the provider says the credits are worth, so cost-per-dollar below is
# honest about the money leaving the account.
MONTHLY_PRICE_USD = {
    "command-code": 10.0,
    "opencode-go": 10.0,
    "deepseek": 10.0,  # topped-up credit, not a recurring charge
    "openkodo": 10.0,
}

# What each subscription nominally buys per month, in USD. OpenKodo is absent:
# it meters plan credits, not dollars, and reports its own included total.
MONTHLY_ALLOWANCE_USD = {
    "command-code": 100.0,
    "opencode-go": 100.0,
    "deepseek": 10.0,
}

_ssl_ctx = ssl.create_default_context()


def _http(url: str, headers: dict[str, str] | None = None, data: bytes | None = None) -> tuple[int, str, Any]:
    """Return (status, body_text, value). value is json when the body is json."""
    req = urllib.request.Request(url, data=data, headers=headers or {})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT, context=_ssl_ctx) as resp:
        raw = resp.read().decode("utf-8", "replace")
        status = resp.status
    try:
        return status, raw, json.loads(raw)
    except json.JSONDecodeError:
        return status, raw, None


class Registry:
    """Collects samples in the text exposition format."""

    def __init__(self) -> None:
        self.lines: list[str] = []
        self._help: set[str] = set()

    def _meta(self, name: str, kind: str, help_text: str) -> None:
        if name not in self._help:
            self._help.add(name)
            self.lines.append(f"# HELP {name} {help_text}")
            self.lines.append(f"# TYPE {name} {kind}")

    def gauge(self, name: str, help_text: str, value: float | None, **labels: str) -> None:
        if value is None:
            return
        self._meta(name, "gauge", help_text)
        label_str = ""
        if labels:
            inner = ",".join(f'{k}="{str(v).replace(chr(92), "")}"' for k, v in sorted(labels.items()))
            label_str = "{" + inner + "}"
        self.lines.append(f"{name}{label_str} {value}")

    def text(self) -> str:
        return "\n".join(self.lines) + "\n"


def _omni_login() -> str | None:
    """Log in to OmniRoute and return its session cookie, or None."""
    if not OMNIROUTE_PASSWORD:
        LOG.warning("OMNIROUTE_PASSWORD is empty; skipping OmniRoute")
        return None
    try:
        req = urllib.request.Request(
            f"{OMNIROUTE_URL}/api/auth/login",
            data=json.dumps({"password": OMNIROUTE_PASSWORD}).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
            cookie = (resp.headers.get("Set-Cookie") or "").split(";")[0]
        if not cookie:
            LOG.warning("OmniRoute login returned no cookie")
            return None
        return cookie
    except (urllib.error.URLError, urllib.error.HTTPError, OSError) as exc:
        LOG.warning("OmniRoute login failed: %s", exc)
        return None


def collect_omniroute(reg: Registry) -> None:
    """Poll each OmniRoute connection's own usage endpoint.

    /api/usage/{connectionId} is the authoritative view: OmniRoute decrypts the
    provider key and asks the provider what the quota actually is. It reports
    used/total/remaining in the provider's currency, the reset time, the plan
    name, and whether the answer is stale (provider unreachable or key absent),
    which matters because a stale quota must never be shown as a healthy zero.
    """
    cookie = _omni_login()
    if not cookie:
        reg.gauge("ai_subscription_scrape_success", "1 when the provider scrape worked", 0, source="omniroute")
        return

    ok_any = False
    try:
        _, _, listing = _http(f"{OMNIROUTE_URL}/api/providers", headers={"Cookie": cookie})
        if isinstance(listing, list):
            connections = listing
        else:
            connections = (listing or {}).get("connections") or (listing or {}).get("providers") or []
    except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError) as exc:
        LOG.warning("OmniRoute provider listing failed: %s", exc)
        reg.gauge("ai_subscription_scrape_success", "1 when the provider scrape worked", 0, source="omniroute")
        return

    now = time.time()
    for conn in connections:
        if not isinstance(conn, dict) or not conn.get("id"):
            continue
        provider = _norm_provider(str(conn.get("provider") or "unknown"))
        reg.gauge(
            "ai_subscription_configured",
            "1 when a credential for this subscription is present",
            1 if conn.get("isActive") else 0,
            provider=provider,
        )
        try:
            _, _, payload = _http(f"{OMNIROUTE_URL}/api/usage/{conn['id']}", headers={"Cookie": cookie})
            payload = payload or {}
        except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError) as exc:
            LOG.warning("OmniRoute usage for %s failed: %s", provider, exc)
            continue

        ok_any = True
        plan = payload.get("plan")
        if plan:
            reg.gauge(
                "ai_subscription_plan_info",
                "Subscription plan name, value is always 1",
                1,
                provider=provider,
                plan=str(plan),
            )
        # A stale answer is still worth exporting, but it must be labelled so the
        # dashboard can grey it out instead of implying the quota is fine.
        reg.gauge(
            "ai_subscription_source_stale",
            "1 when the provider's quota answer is stale or unavailable",
            1 if payload.get("_stale") else 0,
            provider=provider,
        )
        reg.gauge(
            "ai_subscription_limit_reached",
            "1 when the provider reports the plan limit reached",
            1 if payload.get("limitReached") else 0,
            provider=provider,
        )

        for window, q in (payload.get("quotas") or {}).items():
            if not isinstance(q, dict):
                continue
            unlimited = 1 if q.get("unlimited") else 0
            remaining_pct = _num(q.get("remainingPercentage"))
            used = _num(q.get("used"))
            total = _num(q.get("total"))
            remaining = _num(q.get("remaining"))
            reg.gauge(
                "ai_subscription_quota_remaining_percent",
                "Remaining allowance in the metering window, as the provider reports it",
                remaining_pct,
                provider=provider,
                window=str(window),
            )
            reg.gauge(
                "ai_subscription_window_used",
                "Allowance consumed in the metering window",
                used,
                provider=provider,
                window=str(window),
            )
            reg.gauge(
                "ai_subscription_window_limit",
                "Allowance cap of the metering window",
                total,
                provider=provider,
                window=str(window),
            )
            reg.gauge(
                "ai_subscription_window_remaining",
                "Allowance left in the metering window",
                remaining,
                provider=provider,
                window=str(window),
            )
            reg.gauge(
                "ai_subscription_window_unlimited",
                "1 when the window has no enforced cap",
                unlimited,
                provider=provider,
                window=str(window),
            )
            reset = q.get("resetAt")
            if isinstance(reset, str) and reset:
                try:
                    when = datetime.fromisoformat(reset.replace("Z", "+00:00")).timestamp()
                    reg.gauge(
                        "ai_subscription_window_reset_timestamp_seconds",
                        "When the metering window frees up again",
                        round(when),
                        provider=provider,
                        window=str(window),
                    )
                    reg.gauge(
                        "ai_subscription_window_reset_in_seconds",
                        "Seconds until the metering window frees up",
                        round(max(0.0, when - now)),
                        provider=provider,
                        window=str(window),
                    )
                except ValueError:
                    pass
            # DeepSeek is pay-as-you-go: its "credits" window is the wallet, not
            # a cap, so the cash left is the number that matters.
            if q.get("remaining") is not None and q.get("currency") == "USD" and q.get("unlimited"):
                reg.gauge(
                    "ai_subscription_wallet_balance_usd",
                    "Prepaid cash left on a pay-as-you-go account, in USD",
                    _num(q.get("remaining")),
                    provider=provider,
                )
            if q.get("toppedUpBalance") is not None:
                reg.gauge(
                    "ai_subscription_wallet_topped_up_usd",
                    "Portion of the wallet that came from top-ups, in USD",
                    _num(q.get("toppedUpBalance")),
                    provider=provider,
                )

        speed = payload.get("speed") or {}
        if _num(speed.get("avgTps")) is not None:
            reg.gauge(
                "ai_subscription_tokens_per_second",
                "Provider's recent average output speed",
                _num(speed.get("avgTps")),
                provider=provider,
            )
        if _num(speed.get("avgTtftMs")) is not None:
            reg.gauge(
                "ai_subscription_time_to_first_token_seconds",
                "Provider's recent average time to first token",
                round((_num(speed.get("avgTtftMs")) or 0) / 1000.0, 3),
                provider=provider,
            )
        if _num(speed.get("samples")) is not None:
            reg.gauge(
                "ai_subscription_speed_samples",
                "How many requests the provider's speed average is based on",
                _num(speed.get("samples")),
                provider=provider,
            )

    # Request/token counters, keyed by the same normalised provider ids.
    try:
        _, _, stats = _http(f"{OMNIROUTE_URL}/api/provider-stats", headers={"Cookie": cookie})
        for row in (stats or {}).get("providers") or []:
            provider = _norm_provider(str(row.get("provider") or "unknown"))
            reg.gauge(
                "ai_subscription_requests_total",
                "Requests routed through OmniRoute since its counters were reset",
                _num(row.get("totalRequests")),
                provider=provider,
            )
            reg.gauge(
                "ai_subscription_tokens_input_total",
                "Input tokens routed through OmniRoute",
                _num(row.get("totalTokensIn")),
                provider=provider,
            )
            reg.gauge(
                "ai_subscription_tokens_output_total",
                "Output tokens routed through OmniRoute",
                _num(row.get("totalTokensOut")),
                provider=provider,
            )
            if _num(row.get("avgLatencyMs")) is not None:
                reg.gauge(
                    "ai_subscription_router_latency_seconds",
                    "Average latency OmniRoute measured for this provider",
                    round((_num(row.get("avgLatencyMs")) or 0) / 1000.0, 3),
                    provider=provider,
                )
        ok_any = True
    except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError) as exc:
        LOG.warning("OmniRoute provider-stats failed: %s", exc)

    reg.gauge("ai_subscription_scrape_success", "1 when the provider scrape worked", 1 if ok_any else 0, source="omniroute")


def _norm_provider(name: str) -> str:
    """Map OmniRoute display names onto the same ids used everywhere else."""
    mapping = {
        "command code": "command-code",
        "command-code": "command-code",
        "opencode go": "opencode-go",
        "opencode-go": "opencode-go",
        "deepseek": "deepseek",
        "openkodo": "openkodo",
    }
    return mapping.get(name.strip().lower(), name.strip().lower().replace(" ", "-"))


def _num(value: Any) -> float | None:
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def collect_openkodo(reg: Registry) -> None:
    if not OPENKODO_KEY:
        reg.gauge("ai_subscription_scrape_success", "1 when the provider scrape worked", 0, source="openkodo")
        reg.gauge(
            "ai_subscription_configured",
            "1 when a credential for this subscription is present",
            0,
            provider="openkodo",
        )
        return

    reg.gauge(
        "ai_subscription_configured",
        "1 when a credential for this subscription is present",
        1,
        provider="openkodo",
    )

    ok = False
    try:
        _, _, payload = _http(
            f"{OPENKODO_URL}/api/plugin/usage",
            headers={"Authorization": f"Bearer {OPENKODO_KEY}"},
        )
        d = payload or {}

        # Every money field arrives in micros. OpenKodo meters in *plan credits*,
        # not dollars: one credit is whatever the plan's shared pool costs to
        # burn, so the numbers are directly comparable across its models but are
        # not USD. Labels therefore say credits.
        def credits(key: str) -> float | None:
            micros = _num(d.get(key))
            return None if micros is None else round(micros / 10_000) / 100

        remaining = credits("credits_remaining_micros")
        included = credits("credits_included_micros")
        spent = None
        if remaining is not None and included is not None:
            spent = max(0.0, round((included - remaining) * 100) / 100)

        # The three rolling windows: (label, used key, cap key)
        windows = (
            ("5h", "cost_5h_micros", "credits_per_5h_micros"),
            ("7d", "cost_7d_micros", "credits_per_week_micros"),
        )
        for label, used_key, cap_key in windows:
            used = credits(used_key)
            cap = credits(cap_key)
            if used is None or cap is None or cap <= 0:
                continue
            reg.gauge(
                "ai_subscription_window_used_credits",
                "Plan credits spent inside the rolling window",
                used,
                provider="openkodo",
                window=label,
            )
            reg.gauge(
                "ai_subscription_window_limit_credits",
                "Plan credit cap of the rolling window",
                cap,
                provider="openkodo",
                window=label,
            )
            reg.gauge(
                "ai_subscription_quota_remaining_percent",
                "Remaining allowance in the metering window, as the provider reports it",
                round(max(0.0, min(100.0, 100.0 * (1 - used / cap))), 2),
                provider="openkodo",
                window=label,
            )

        # Monthly pool: the plan's included credits against what is left.
        if included and included > 0 and spent is not None:
            reg.gauge(
                "ai_subscription_window_used_credits",
                "Plan credits spent inside the rolling window",
                spent,
                provider="openkodo",
                window="monthly",
            )
            reg.gauge(
                "ai_subscription_window_limit_credits",
                "Plan credit cap of the rolling window",
                included,
                provider="openkodo",
                window="monthly",
            )
            reg.gauge(
                "ai_subscription_quota_remaining_percent",
                "Remaining allowance in the metering window, as the provider reports it",
                round(max(0.0, min(100.0, 100.0 * remaining / included)), 2),
                provider="openkodo",
                window="monthly",
            )

        # Per-model request guardrail for the short window.
        req_used = _num(d.get("requests_5h"))
        req_limit = _num(d.get("requests_limit_5h"))
        if req_used is not None:
            reg.gauge(
                "ai_subscription_requests_window_used",
                "Requests used in the provider's short request window",
                req_used,
                provider="openkodo",
            )
        if req_limit is not None:
            reg.gauge(
                "ai_subscription_requests_window_limit",
                "Request cap of the provider's short request window",
                req_limit,
                provider="openkodo",
            )

        if d.get("plan"):
            reg.gauge(
                "ai_subscription_plan_info",
                "Subscription plan name, value is always 1",
                1,
                provider="openkodo",
                plan=str(d.get("plan")),
            )

        # Renewal date drives the "credits left per day until reset" view.
        if d.get("period_end"):
            try:
                end = datetime.fromisoformat(str(d["period_end"]).replace("Z", "+00:00")).timestamp()
                reg.gauge(
                    "ai_subscription_period_end_timestamp_seconds",
                    "When the current billing period ends",
                    round(end),
                    provider="openkodo",
                )
            except ValueError:
                pass
        ok = True
    except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError) as exc:
        LOG.warning("OpenKodo usage failed: %s", exc)

    reg.gauge("ai_subscription_scrape_success", "1 when the provider scrape worked", 1 if ok else 0, source="openkodo")


def _emit_cost_facts(reg: Registry) -> None:
    """Price and nominal allowance, so the dashboard can divide by real money."""
    for provider, price in sorted(MONTHLY_PRICE_USD.items()):
        reg.gauge(
            "ai_subscription_monthly_price_usd",
            "What the subscription costs per month, in USD",
            price,
            provider=provider,
        )
    for provider, allowance in sorted(MONTHLY_ALLOWANCE_USD.items()):
        reg.gauge(
            "ai_subscription_monthly_allowance_usd",
            "Included spend per month, in USD, as quoted by the provider",
            allowance,
            provider=provider,
        )


def build_metrics() -> str:
    reg = Registry()
    collect_omniroute(reg)
    collect_openkodo(reg)
    _emit_cost_facts(reg)
    reg.gauge("ai_subscription_exporter_uptime_seconds", "Exporter process uptime", time.time() - START_TIME)
    return reg.text()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802 (http.server API)
        if self.path.startswith("/metrics"):
            try:
                body = build_metrics().encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except Exception:  # noqa: BLE001 - never kill the listener
                LOG.exception("metrics build failed")
                self.send_error(500, "metrics build failed")
        elif self.path.startswith("/healthz"):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
        else:
            self.send_error(404)

    def log_message(self, fmt: str, *args: Any) -> None:
        LOG.debug("%s - %s", self.address_string(), fmt % args)


START_TIME = time.time()


def main() -> None:
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    LOG.info("listening on :%d (omniroute=%s openkodo=%s)", LISTEN_PORT, OMNIROUTE_URL, OPENKODO_URL)
    ThreadingHTTPServer(("0.0.0.0", LISTEN_PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
