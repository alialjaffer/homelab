# hindsight (RETIRED)

**Status: retired 2026-12-05. Nothing here is deployed by ArgoCD and nothing runs.**

Hindsight was dropped as a net negative on this cluster. Measured before removal:
recall on the 11.5K-unit `ali` bank took 125-134 s per query and returned irrelevant
hits; stale facts were served with no invalidation mechanism; and it spent 4.35M input
tokens over two days across 535 LLM calls to keep 244 mental models fresh, competing
with agentic coding for the single RTX 4070 Ti SUPER. The tokens were free; the GPU was not.

## How it was retired

- Removed from the `workloads` ApplicationSet path (moved from `kubernetes/apps/hindsight`
  to here), and the `hindsight-chart` Helm Application was deleted from
  `kubernetes/argocd/apps/workloads/`. Both Applications are gone, so nothing re-creates the namespace.
- The namespace was deleted. The CNPG volume is on the `longhorn` StorageClass, whose
  reclaim policy is `Retain`, so PV `pvc-6347eb2d-020d-48b7-8a43-2a63d97f2866` (10Gi)
  still holds the database. Delete that PV to reclaim the space.
- Data copies that survive: the retained CNPG volume below is the full database
  (56 banks, 11,507 memory units, 8,609 entities, 255 mental models, 223 MB).
  CNPG WAL/backups in R2 are stale - the nightly `ScheduledBackup` had not succeeded
  since 2026-11-30 - so do not count on them.

**Do not mistake `memory-store-sync` for a backup.** It runs one way, git -> Hindsight:
`memory-store-sync.py` reads `*.md` from `git@github.com:Azm-Tech/azm-sre-memory-store.git`,
POSTs the changed files to `/memories`, and DELETEs documents no longer in the repo. That
repo is a curated subset that was imported into Hindsight; it does not contain the 11.5K
units. Its last successful run was 2026-12-05 03:00 UTC.

## Restoring

The manifests here are the full, working set: namespace, CNPG cluster, sealed secrets,
network policy, tailnet ingress, object store and the sync CronJob. To bring it back:

1. `kubectl create namespace hindsight`
2. Recreate PVC `hindsight-db-1` (10Gi, `longhorn`) so it rebinds to the retained PV; if the
   PV is `Released`, drop its `spec.claimRef` first.
3. `kubectl apply -k kubernetes/gitops/hindsight`
4. Re-add the Helm Application from git history:
   `git show <commit>:kubernetes/argocd/apps/workloads/hindsight-chart.yaml`
5. Import the curated `azm-sre-memory-store` git repo with the `memory-store-sync` CronJob.

## What it was

[Hindsight](https://github.com/vectorize-io/hindsight) (Vectorize, MIT), a shared long-term
memory store for the agent workstations and their CLIs writing to one memory bank:
namespace, CNPG cluster, secrets, network policy and tailnet route here, plus the Helm
chart (`ghcr.io/vectorize-io/charts/hindsight`, pinned to 1.3.0) rendering API
`hindsight-api:8888` and control-plane UI `hindsight-control-plane:3000`.

`kustomization.yaml` is kept so the directory still renders as a set.
  The API runs the background worker in-process. The dedicated worker StatefulSet is off.
- `cnpg-cluster.yaml` is a single-instance `hindsight-db` on Longhorn. Hindsight connects to
  `hindsight-db-rw` as the `hindsight` owner. The `vector` extension is created at bootstrap.
- LLM: Hindsight sends every call to `http://127.0.0.1:8899/v1`, a sidecar running
  `llm-router.py`. The router replaces the fixed model name `free` with the first
  free OpenCode model that answers and fails over on errors. It is a sidecar
  because Hindsight already runs one pod and the router only sees Hindsight's
  requests.
- Free model list: `free-models-sync` runs every two days at 06:00 UTC. It reads
  the Go and OpenCode catalogs at `https://opencode.ai/inference/.../v1/models`
  and treats every zero-priced chat model as a candidate. It validates the
  response shape and each candidate's fields, then probes each with a small JSON
  request. Only candidates that pass the probe are written to the
  `hindsight-free-models` ConfigMap; the router reloads it without a restart. The
  current working models (`hungerg-free`, `beam-free`, `hy4-flash-free`) go first,
  and other valid free models follow. `deepseek-v4.1-flash` on Go is not used: it
  is included in the Go subscription but draws down the monthly allowance. The
  free `deepseek-v4.1-flash-free` is probed; today it returns
  `FreeUsageLimitError`, so it is left out until that changes.
- The router sends `x-opencode-session`, which OpenCode Go requires. Hindsight
  does not need to know about the header because its base URL is local.
- Vision support is mixed across the free set (`beam-free` is text-only), so
  `HINDSIGHT_API_LLM_VISION=false` refuses image attachments rather than risking
  a text-only model.
- Worker fan-out is capped in the chart at `HINDSIGHT_API_WORKER_MAX_SLOTS=2`
  (1 reserved for consolidation, 1 shared) and
  `HINDSIGHT_API_MENTAL_MODEL_REFRESH_LLM_MAX_CONCURRENT=1`. The default 10
  slots let a restart's recovered `refresh_mental_model` backlog run ten
  concurrent predicts and OOM-kill the `api` container at its 3Gi limit about
  36s after boot, on a loop. The limit is deliberate; the fan-out was the bug.
  Measured headroom, which is why 2 and not 4: at 4 slots the cgroup
  `memory.peak` reached 2848MiB against the 3072MiB limit, 224MiB clear, and a
  restart storm would eat that. At 2 slots it stays well below. Re-read
  `memory.peak` in the pod's cgroup before raising either value; the
  `peak_rss_mb` in the `[WORKER_STATS]` line counts only the Python process,
  not the ~700MiB of local embedding/reranker models loaded alongside it, so it
  understates the container total.
- `HINDSIGHT_API_WORKER_MAX_RETRIES=1`, not the default 3: a failed
  `refresh_mental_model` is nearly always a 502 (`all free OpenCode models
  failed`) or a 300s wall-clock timeout, both of which the retries reproduce
  rather than fix, at 3x the LLM work. `refresh_mental_model` also dominates the
  failure table in `async_operations` (~2333 failed vs 635 completed), so its
  backlog is the steady source of that work.
- The `api` container inherits `HINDSIGHT_API_PORT=tcp://…` from the
  `hindsight-api` Service, which `HindsightConfig.from_env()` cannot parse as an
  int. Set `HINDSIGHT_API_PORT=8888` explicitly when you run any Python that
  loads the config inside the pod (`kubectl exec`), or it raises `ValueError`.
- `HINDSIGHT_API_RETAIN_MAX_COMPLETION_TOKENS=32000`: the free catalog includes
  models with a 32k output cap, and a retain asks for the configured budget, so
  32k avoids a 64k request against a 32k model. It is still well above the default
  3000-token chunk.
- The sidecar uses the same `hindsight-api` image as the API container. Bump both
  image tags together when the chart version changes.
- Retain policy: `HINDSIGHT_API_RETAIN_EXTRACTION_MODE=custom`. `HINDSIGHT_API_RETAIN_CUSTOM_INSTRUCTIONS`
  in the chart values is the allow and deny list for what becomes a memory. Edit it there.
  A bank-level override in the API takes precedence over it. The `ali` bank overrides only
  `retain_strategies`.
- memory-store sync: the `memory-store-sync` CronJob runs daily at 03:00 UTC. It clones
  `Azm-Tech/azm-sre-memory-store` with the `memory-store-deploy-key` deploy key. It retains each entry
  as the document `memory-store/<path>`, tagged `source:memory-store`. It uses the `memory-store`
  retain strategy (verbatim), which it sets on the bank on every run, so the strict policy does not
  drop them. It resends only files whose sha256 changed, and deletes documents whose file is gone.
- Embeddings and reranking run locally inside the `hindsight-api` image. No embedding API is needed.

## Auth

The API requires `Authorization: Bearer <HINDSIGHT_API_TENANT_API_KEY>`. The built-in
`ApiKeyTenantExtension` enforces it. The API accepts traffic only from the `tailscale` namespace,
the control plane and the `memory-store-sync` CronJob. The tailnet name is `hindsight`.

The UI is on the tailnet as `hindsight-ui`. Log in with `HINDSIGHT_CP_ACCESS_KEY`. The UI calls the
API with `HINDSIGHT_CP_DATAPLANE_API_KEY`, which has the same value as the tenant key.

The source values for every secret are in `~/docs/hindsight/secrets.json` on the personal laptop.

## Free model list

The router reads `/models/models.json`, mounted from the `hindsight-free-models` ConfigMap. The
ConfigMap is not in Git: the `free-models-sync` CronJob owns it, so an Argo sync cannot revert the
last probe result. Inspect it with:

```
kubectl -n hindsight get configmap hindsight-free-models \
  -o jsonpath='{.data.models\.json}' | jq
```

The router reads the ConfigMap through the Kubernetes API, so it picks up a ConfigMap that did not
exist when the pod started and later CronJob updates without a restart. The `hindsight`
ServiceAccount can get only this ConfigMap. The router falls back to its built-in list when the
ConfigMap or the API is unavailable, so a fresh install works before the first CronJob run. If the
catalogs return no free chat models, or none pass the probe, the CronJob leaves the ConfigMap alone
and the router keeps the last validated list. Force a refresh with:

```
kubectl -n hindsight create job --from=cronjob/free-models-sync free-models-sync-manual
```

The CronJob reads `HINDSIGHT_API_LLM_API_KEY` from `hindsight-env`. Its ServiceAccount can create
ConfigMaps in `hindsight` and get or patch only `hindsight-free-models`.

## Required Secrets

Create and seal both secrets before you commit this directory. Use the same database password in
both secrets.

### hindsight-postgres

The CNPG bootstrap credentials:

```
kubectl create secret generic hindsight-postgres \
  --type=kubernetes.io/basic-auth \
  --from-literal=username=hindsight \
  --from-literal=password=GENERATED_PASSWORD \
  -n hindsight --dry-run=client -o yaml | \
  kubeseal -f - > hindsight-postgres.sealed.yaml
```

### hindsight-env

The chart injects every key in this secret as an environment variable. It also reads
`postgres-password` to build the database URL.

Mint a dedicated OpenCode Console API key for Hindsight. Do not reuse another application's token. The API
container, the router sidecar and the `free-models-sync` CronJob all read it from this secret.

```
kubectl create secret generic hindsight-env \
  --from-literal=postgres-password=GENERATED_PASSWORD \
  --from-literal=HINDSIGHT_API_LLM_API_KEY=OPENCODE_API_KEY \
  --from-literal=HINDSIGHT_API_TENANT_API_KEY=TENANT_KEY \
  --from-literal=HINDSIGHT_CP_DATAPLANE_API_KEY=TENANT_KEY \
  --from-literal=HINDSIGHT_CP_ACCESS_KEY=UI_ACCESS_KEY \
  -n hindsight --dry-run=client -o yaml | \
  kubeseal -f - > hindsight-env.sealed.yaml
```
