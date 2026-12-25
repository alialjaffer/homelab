#!/usr/bin/env python3
"""Prometheus exporter for AI coding subscriptions.

Sources
-------
OpenKodo   (https://api.openkodo.dev)
    Polled directly. Its plugin usage endpoint reports the three rolling spend
    windows as used/cap pairs.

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
    LOG.info("listening on :%d (openkodo=%s)", LISTEN_PORT, OPENKODO_URL)
    ThreadingHTTPServer(("0.0.0.0", LISTEN_PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
