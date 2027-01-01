# paperless

Self-hosted [Paperless-ngx](https://docs.paperless-ngx.com/) (v3.6.3) document
archive with native AI powered by OpenCode Go (`deepseek-v4.1-flash`), Apache
Tika + Gotenberg for Office document conversion (`.doc`, `.docx`, `.xls`,
`.xlsx`, `.ppt`, `.pptx`, `.odt`, `.rtf`), and English + Arabic OCR.

## Access

Private only (never exposed on the public Cloudflare tunnel):

| Surface | URL | Path |
|---|---|---|
| LAN | `https://paperless.alialjaffer.com` | `homelab-gateway` (Cilium Gateway API) |
| Tailnet | `https://paperless.tail6c5083.ts.net` | Standalone Tailscale `Ingress` |

## Architecture

- **Paperless-ngx** (`paperless` Deployment, `Recreate` strategy) with Longhorn
  PVCs for `data` (5Gi, search index + HuggingFace embedding cache) and `media`
  (30Gi, originals + archived PDFs + thumbnails), both labelled into Longhorn's
  `offsite` R2 backup group.
- **OpenCode Go proxy sidecar** (`opencode-go-proxy`, unprivileged nginx on
  `127.0.0.1:8081`): injects the required `x-opencode-session: ses_paperless_ngx`
  header and proxies Paperless-ngx's `openai-like` AI requests to
  `https://opencode.ai/inference/go/openai/v1/`. Local RAG embeddings use
  HuggingFace `sentence-transformers/all-MiniLM-L6-v2` cached in `paperless-data`.
- **Database**: CloudNativePG cluster `paperless-db` (PostgreSQL 17, 5Gi
  Longhorn PVC) with continuous WAL archiving and nightly base backups to R2
  (`s3://homelab-cnpg/paperless-db`).
- **Authentication (Keycloak OIDC)**: Integrated with Keycloak `homelab` realm
  (`https://kc.alialjaffer.com/realms/homelab`, client `paperless`, PKCE S256)
  via `django-allauth` (`allauth.socialaccount.providers.openid_connect`).
  Members of the `paperless-admins` Keycloak group receive superuser/staff
  access (`PAPERLESS_SOCIAL_ACCOUNT_SYNC_SUPERUSER_GROUP=paperless-admins`).
  Keycloak is the sole web login method (`PAPERLESS_DISABLE_REGULAR_LOGIN=true`,
  `PAPERLESS_REDIRECT_LOGIN_TO_SSO=true`), while DRF REST API token auth remains
  enabled for automation. The OIDC client, `groups` client scope/mapper, and
  `paperless-admins` group are provisioned by `paperless-client-setup.yaml` in
  `kubernetes/infrastructure/keycloak`.
- **Broker**: Shared `valkey` instance in `redis-operator` (DB 5).
- **Office conversion**: `gotenberg` (`:3000`) + `tika` (`:9998`) isolated with
  zero internet egress via CiliumNetworkPolicy.

## Rotating secrets

All secrets come from 1Password through ExternalSecrets. To rotate one, change
its 1Password item. See `kubernetes/infrastructure/external-secrets/README.md`.

- `paperless-postgres.externalsecret.yaml` (item `paperless-paperless-postgres`): CNPG database owner credentials (`username`, `password`)
- `paperless-secret.externalsecret.yaml` (item `paperless-paperless-secret`): `PAPERLESS_SECRET_KEY`, `PAPERLESS_DBPASS`,
  `PAPERLESS_ADMIN_USER`, `PAPERLESS_ADMIN_PASSWORD`, `PAPERLESS_ADMIN_MAIL`,
  `PAPERLESS_AI_LLM_API_KEY` (OpenCode Go key), and `PAPERLESS_SOCIALACCOUNT_PROVIDERS`
- `objectstore-secret.externalsecret.yaml` (item `paperless-paperless-db-archive`): R2 credentials for CNPG `barman-cloud`
