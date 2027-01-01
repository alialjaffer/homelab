# grooszy

Private expense analysis application on Kubernetes.

## Required Secrets

The secrets live in the 1Password vault `eso-vault`. ExternalSecrets in this
directory copy them into the `grooszy` namespace. Create each item before you
deploy. See `kubernetes/infrastructure/external-secrets/README.md` for the item
format.

| 1Password item | Kubernetes Secret | Fields |
| --- | --- | --- |
| `grooszy-grooszy-postgres` | `grooszy-postgres` | `username`, `password` (CNPG bootstrap) |
| `grooszy-grooszy-api` | `grooszy-api` | `DATABASE_URL`, `GROOSZY_EXPLAIN_API_KEY`, `GROOSZY_EXPLAIN_BASE_URL`, `GROOSZY_EXPLAIN_MODEL`, `GROOSZY_EXPLAIN_PROVIDER`, `GROOSZY_EXPLAIN_TIMEOUT`, `OIDC_AUDIENCE`, `OIDC_CLIENT_ID`, `OIDC_ISSUER`, `OIDC_OWNER_SUBJECT`, `REMINDER_TZ`, `SMTP_ADDR`, `SMTP_FROM` |
| `grooszy-grooszy-web` | `grooszy-web` | see the item |
| `grooszy-grooszy-chat` | `grooszy-chat` | see the item |
| `grooszy-grooszy-db-archive` | `grooszy-db-archive` | R2 credentials for CNPG `barman-cloud` |

## Images

- API: `ghcr.io/alialjaffer/grooszy-api@sha256:CHANGEME`
- Web: `ghcr.io/alialjaffer/grooszy-web@sha256:CHANGEME`

## Deployment

Add this folder to ArgoCD or deploy manually:

```
kubectl kustomize kubernetes/apps/grooszy | kubectl apply -f -
```

## Backups

CNPG is configured with scheduled volume snapshots at 00:02 UTC daily.

## Network Policy

Cilium network policies restrict:
- Web ingress: homelab-gateway only
- Web egress: API, Keycloak, DNS
- API ingress: Web, Prometheus scraping
- API egress: CNPG, Valkey, Keycloak, DNS
- Database ingress: API, Prometheus (CNPG exporter), CNPG operator
