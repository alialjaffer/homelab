# OmniRoute

Router in front of every AI provider the homelab uses. Reachable in-cluster at
`http://omniroute.omniroute.svc.cluster.local:20128`.

## zen-bridge sidecar

The free OpenCode models (`opencode/big-pickle`, `*-free`) are **CLI-gated**:
raw HTTP to `opencode.ai/inference/openai/v1` returns `429 FreeUsageLimitError`
with or without a key, while the CLI succeeds at cost 0. The only way to use
them from OmniRoute is to drive the CLI.

The `zen-bridge` sidecar does exactly that: it owns one `opencode serve` child
and exposes `/v1/models` and `/v1/chat/completions` on port 4097. OmniRoute
reaches it on loopback (`http://127.0.0.1:4097`), which also satisfies the
outbound URL guard, since a keyed `http://` endpoint is only allowed on a
loopback host.

The account key (`OPENCODE_API_KEY`, sealed secret `opencode-credentials`) is
sent on every call even though the free tier does not require it, so usage is
attributed to the account.

Generation is serialised (2 concurrent CLI runs by default) because the free
tier allows very little concurrency. One CLI process per request via
`run --standalone --format json`: `opencode serve` cannot be used, since in
serve mode session generation demands a signed-in OpenCode Console account
and fails with 503 "Reconnect OpenCode Console to continue".

Measured through OmniRoute, all 10 models at cost 0, wall-clock for a
one-word answer: nemotron-3.5-lightning 2.7 s, nemotron-3.5-super-vl 3.0 s,
flint-40b 3.0 s, iceman 3.3 s, hy4 3.5 s, mimo 4.0 s, big-pickle 4.2 s,
deepseek-v4.1-flash-free 4.5 s, seaglass 11.5 s.
`tidepool-alpha-free` is **dead upstream** ("Model is unavailable"); it is
registered so the list is complete, but it will always 502.

## Harbor caveat

`harbor.alialjaffer.com/mirror/omniroute` is a proxy-cache project and
retention purged this artifact: the tag and digest stopped resolving. The
image now survives only in `wrk0`'s containerd cache, hence the temporary
`nodeSelector` pin on `kubernetes.io/hostname: wrk0`. Remove the pin once the
image is back in a registry that keeps it.

### Notes

* The CLI binary is a 255 MB self-contained executable. There is no image
  builder in this cluster, so the `fetch-cli` init container downloads the
  npm tarball. It installs to `/pvc/bridge-bin` **on the data PVC**, so the
  download happens once, not on every restart; the init container exits
  immediately when the pinned version is already there (a restart takes ~11 s).
* The binary must be glibc-linked: it will not run on an Alpine (musl) image.
* It must not be named `opencode`: the CLI uses `/tmp/opencode` as its own
  temp directory and fails with `EEXIST`.
* Do not pipe `oc-cli --version` into `grep`: the early pipe close SIGPIPEs
  the CLI, so the version check silently always fails. Use a `case` match.

* Hindsight used to reach the bridge through OmniRoute rather than directly, so memory
  maintenance kept working while the GPU was paused for gaming. Hindsight was retired on
  2026-12-05; the bridge stays because OpenCode-lane combos still route through it.

## Why this namespace is not under kubernetes/apps

The ApplicationSet `workloads` generates one Application per directory under
`kubernetes/apps/*`. OmniRoute's namespace was created by hand and its PVC,
ConfigMap and Secrets never existed in git, so an Application there adopted
the directory, found the namespace nearly empty, and pruned the running
resources. Keep these manifests under `kubernetes/gitops/` and apply them
with `kubectl apply -k` until the whole namespace is described in git.

Everything the pod needs is now in this directory, including the data PVC and
both Secrets (sealed), so a re-apply reproduces the full state.

## If the secret is ever lost again

`STORAGE_ENCRYPTION_KEY` is only in the Secret. The SQLite database stores
provider API keys as `enc:v1:…`, so a new key makes them undecryptable and
every connection reports "Missing API key". Recovering means re-entering each
provider key with

    PATCH /api/providers/<connectionId> {"apiKey": "…"}

The admin login is a bcrypt hash inside `key_value`, so it survives a new
`INITIAL_PASSWORD` as long as the password value itself matches; the exporter
Secret in `ai-subscriptions` also carries the current one.
