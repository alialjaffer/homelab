# ai-subscriptions

One Grafana dashboard for the AI coding subscriptions, fed by a small exporter in
this namespace. It answers "which of these plans is actually worth the money",
which none of the providers can answer alone: each one only knows its own usage.

Onboarded automatically by the `workloads` ApplicationSet, because it is a
directory under `kubernetes/apps/`. No Application file is needed.

## Subscriptions tracked

| Subscription | Price | What it meters | Source |
| --- | --- | --- | --- |
| Command Code GOAT | $10/mo | 5-hour, weekly and credit windows in USD | OmniRoute |
| OpenCode Go | $10/mo | session, weekly and monthly windows in USD | OmniRoute |
| DeepSeek | pay-as-you-go | wallet balance in USD | OmniRoute |
| OpenKodo Go | $10/mo | 5-hour, 7-day and monthly plan credits | OpenKodo API |

## Shape

- `exporter/exporter.py` is a stdlib-only Prometheus exporter on `:9101`
  (`python:3.12-alpine`, no pip). `kustomization.yaml` generates its ConfigMap
  from the file, so the running code is always the committed code.
- Data comes from **OmniRoute**, which already holds a credential for three of the
  four services and decrypts it to ask each provider for its real quota:
  `GET /api/usage/{connectionId}` returns used/total/remaining, the reset time,
  the plan name, and a `_stale` flag. The exporter logs in with the OmniRoute
  management password from the sealed secret; it never handles provider keys.
- **OpenKodo is polled directly** at `https://api.openkodo.dev/api/plugin/usage`.
  It is not registered in OmniRoute and has no provider support there. Its money
  fields are micros and its unit is **plan credits, not dollars**, so its panels
  are labelled credits.
- `grafana-dashboard.yaml` carries the dashboard JSON with the
  `grafana_dashboard: "1"` label; the Grafana sidecar in `monitoring` loads it
  from this namespace and reloads it on change.
- `dashboards/ai-subscriptions.json` is the editable source of that ConfigMap.
  Rebuild the ConfigMap after editing it (the JSON is embedded, not referenced).

## Two things the dashboard deliberately does not hide

- `ai_subscription_source_stale` is 1 when a provider's answer is stale or its key
  is unusable. A stale quota repeats its last value forever, so the "stale"
  column matters more than the percentage next to it.
- DeepSeek is pay-as-you-go and has no cap, so its `credits_usd` window always
  reports 100% remaining and is excluded from the "tightest window" gauge. Use
  `ai_subscription_wallet_balance_usd` for it instead.

## Credentials

`ai-subscriptions-exporter.sealed.yaml` holds `omniroute-password` (read from the
OmniRoute deployment's `INITIAL_PASSWORD`) and, when it exists, `openkodo-key`.
The OpenKodo key is `optional: true`, so the exporter runs and reports
`ai_subscription_configured{provider="openkodo"} 0` until a key is added.
