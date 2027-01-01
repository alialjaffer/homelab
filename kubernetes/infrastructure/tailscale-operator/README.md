# tailscale-operator

Tailscale Kubernetes operator. No subnet router: the LAN is not advertised, so
tailnet devices reach the cluster through the operator proxies and Ingresses
only.

- `operator-oauth.externalsecret.yaml`: precreated OAuth credentials Secret,
  from the 1Password item `tailscale-operator-oauth`. The chart
  mounts a fixed-name Secret `operator-oauth` with keys `client_id` and
  `client_secret` whenever the `oauth` value block is empty, so the credentials
  never enter `values.yaml`. The client is scoped to `tag:k8s-operator`.
- `policy.hujson`: tailnet policy, applied through the API and not by ArgoCD.
  Validate before posting:

  ```bash
  source /tmp/TS_MCP
  curl -X POST -H "Authorization: Bearer $API_KEY" --data-binary @policy.hujson \
    "https://api.tailscale.com/api/v2/tailnet/$TAILNET/acl/validate"
  curl -X POST -H "Authorization: Bearer $API_KEY" --data-binary @policy.hujson \
    "https://api.tailscale.com/api/v2/tailnet/$TAILNET/acl"
  ```

  The Kubernetes capability grant maps `autogroup:member` to `system:masters`,
  which is fine for one user. Narrow `src` before adding a second.
- Chart version equals the operator and proxy image version. Do not set
  `proxyConfig.image.tag`; bumping `targetRevision` moves them together.
- API server proxy runs in auth mode. It needs HTTPS certificates enabled for
  the tailnet (admin console, DNS page), which is on.
- `dnsconfig.yaml` deploys the in-cluster `ts.net` nameserver. CoreDNS needs a
  `ts.net:53` stub forwarding to `dnsconfig.status.nameserver.ip`. Talos owns
  the CoreDNS ConfigMap, so the stub is a manual cluster step. It resolves the
  in-cluster egress and annotated Ingress proxy names; arbitrary tailnet devices
  still need an egress Service or a DNS proxy.
