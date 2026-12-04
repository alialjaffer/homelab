# Local inference on the desktop GPU (native Windows)

Hindsight runs on a local model served by Ollama on the Windows desktop
(RTX 4070 Ti SUPER, 16 GB). No paid API, no quota, no cost per token.
The GPU returns to Windows automatically the moment a game starts.

## Layout

| Piece | Where | Purpose |
|---|---|---|
| `OllamaServe` scheduled task | Windows `SYSTEM`, at startup | Native Ollama server, `0.0.0.0:11434` |
| `GpuGuard` scheduled task | Windows `SYSTEM`, at startup | Stops inference during games, resumes after |
| Firewall rule `Ollama 11434 (lan)` | Windows | Allows the LAN only (`192.168.8.0/24`) |
| Service `gpu-ollama` | ns `local-inference` | Stable in-cluster name for the GPU box |
| OmniRoute provider node `wsl-gpu-ollama` | ns `omniroute` | Routes `local/qwen2.5-coder:14b` to the GPU |

Scripts live in this directory and are deployed to `C:\gpu-guard\`:

- `gpu-guard-install.ps1` — registers both scheduled tasks and the firewall rule (idempotent, run as admin)
- `gpu-guard.ps1` — the handover guard (`-Status`, `-Pause`, `-Resume`)

## Model

`qwen2.5-coder:14b` — 9.0 GB, fits entirely in VRAM.

Measured on the native server: **66 tok/s** decode, ~2,175 tok/s prefill,
10.5 GB VRAM while loaded, 1,248 MiB idle baseline.

## Operating

```powershell
# Windows, as admin
powershell -File C:\gpu-guard\gpu-guard.ps1 -Status     # paused? game? VRAM? API?
powershell -File C:\gpu-guard\gpu-guard.ps1 -Pause      # give the GPU to Windows now
powershell -File C:\gpu-guard\gpu-guard.ps1 -Resume     # bring inference back now
Get-Content C:\ProgramData\gpu-guard\gpu-guard.log -Tail 20
```

```bash
# from the cluster
kubectl -n hindsight exec deploy/hindsight-api -- \
  curl -s http://gpu-ollama.local-inference.svc.cluster.local:11434/api/version
```

## Why these choices

**Native Windows, not WSL.** The WSL setup worked, but inference competed with
gaming through an extra layer and needed a container recreated on every start.
Native is simpler, faster (66 tok/s vs 67 tok/s over the same GPU) and the
server survives logoff because it is a `SYSTEM` task, not a user login item.

**The port is reached over the LAN, not the tailnet.** The tailnet policy in
`kubernetes/infrastructure/tailscale-operator/policy.hujson` grants
`tag:k8s -> autogroup:member` only `tcp:22`. Pod traffic to port 11434 on a user
device is silently dropped, which looks exactly like a firewall block: TCP
connect times out while SSH on 22 works. Either the LAN path (used here) or a
policy grant for the port is required; do not chase Windows Firewall for this.

**The guard keys on game processes, never on VRAM.** Windows `nvidia-smi`
cannot attribute VRAM to a process, and this driver exposes no per-process GPU
counters. A VRAM rule reads inference's own ~10 GB as foreign use and pauses
inference in a loop — that bug was hit and removed. Known gaming processes
(`steam`, `epicgameslauncher`, `battle.net`, …), an explicit manual switch, and a
6 h watchdog drive it instead.

**One address, one place.** Pods cannot resolve the Windows hostname (the
cluster resolver only knows `cluster.local`), so `gpu-service.yaml` pins the LAN
address. If the router re-leases the desktop, change it there and let ArgoCD
apply.

## Gotchas

- A `SYSTEM` task gets no user environment: `OLLAMA_HOST`, `OLLAMA_MODELS` and
  friends must be set in `C:\gpu-guard\ollama-serve.cmd`, not in the user profile.
- The model store is `C:\ollama\models`, shared by the task and the CLI. A
  model pulled as the user into `%USERPROFILE%\.ollama` is invisible to the
  service.
- OmniRoute keeps a circuit breaker per provider. After the backend is down for
  a while it returns `503 provider_circuit_open` with `retry_after`; reset it
  with `POST /api/resilience/reset` instead of waiting.
- The guard's quiet window is 300 s by default, so inference returns about five
  minutes after the last game exits, not instantly.
