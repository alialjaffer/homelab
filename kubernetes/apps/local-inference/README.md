# Local inference on the desktop GPU (native Windows)

Hindsight and OmniRoute's `local/` lane run on a local model served by
llama.cpp on the Windows desktop (RTX 4070 Ti SUPER, 16 GB). No paid API, no
quota, no cost per token. The GPU returns to Windows automatically the moment
a game starts.

Ollama is deliberately **not** used. The Qwen4-35B-A3B reference config needs
`--n-cpu-moe`, `--cache-type-k/v`, mmap/lazy loading and `-ot` expert
overrides, none of which Ollama exposes. `llama-server.exe` from the same GPU
runs the model faster with no CPU offload at all.

## Layout

| Piece | Where | Purpose |
|---|---|---|
| `LlamaServe` scheduled task | Windows `SYSTEM`, at startup | `llama-server.exe`, `0.0.0.0:20128` |
| `GpuGuard` scheduled task | Windows `SYSTEM`, startup + logon | Stops inference during games, resumes after |
| Firewall rule `Llama 20128 (lan)` | Windows | Allows the LAN only (`192.168.8.0/24`) |
| Service `gpu-llama` | ns `local-inference` | Stable in-cluster name for the GPU box |
| OmniRoute provider node `win-gpu` | ns `omniroute` | Routes `local/qwen4-35b-a3b` to the GPU |

Scripts live in this directory and are deployed to `C:\gpu-guard\`:

- `llama-serve.cmd` — the serve wrapper; sets every flag and restarts on exit
- `qwen4-chat-template.jinja` — the model's chat template, tolerant of any `reasoning_effort` value
- `gpu-guard-install.ps1` — registers both tasks and the firewall rule (idempotent, run as admin)
- `gpu-guard.ps1` — the handover guard (`-Status`, `-Pause`, `-Resume`)

## Reasoning effort is accepted, never fatal

The model's own chat template only knew `low`, `high`, `xhigh`, `off` and
raised a Jinja exception for anything else — HTTP 500 for `default`/`off`
combinations, HTTP 400 for `minimal`, `medium`, `max`. Any agent client that
always sends `reasoning_effort` (OpenBot, Codex-style harnesses, OpenAI SDK
wrappers) lost whole turns to that.

`qwen4-chat-template.jinja` is the model template with one block replaced: all
synonyms map onto the four real levels (`none`/`off` → off, `minimal` → low,
`medium`/`default` → high, `max`/`ultra` → xhigh), an unknown value falls back
to `off`, and an omitted value means `off`. Kept in sync with `--reasoning off`,
which still outranks any client-sent effort.

## Port 20128, not 11434

`tailscaled` binds the tailnet address at 11434 (`tailscale serve` forwards it
to `127.0.0.1:11434`), so a `0.0.0.0:11434` bind collides and the server
refuses to start. 20128 is free and is what the Service and OmniRoute use.

## Model

`Qwen4-35B-A3B-Uncensored-AD-IQ2_XXS` — 21.6 GB on disk, 12.4 GB VRAM loaded.

Measured on this host (32K context, `-ngl 99`, f16 KV cache, no CPU offload):

| Metric | Value |
|---|---|
| decode | 117 tok/s |
| prefill | 4,516 tok/s |
| cold load | 12.3 s |
| VRAM loaded | 12.4 GB |
| RAM (mmap) | ~9.9 GB |
| idle baseline | ~800 MiB |

`--n-cpu-moe 8` (the reference card's trick) drops decode to 73 tok/s and
prefill to 1,074 tok/s — it is slower here because the whole model already
fits in VRAM. Do not add it.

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
kubectl run curlchk --rm -i --restart=Never --image=curlimages/curl:latest -- \
  curl -s http://gpu-llama.local-inference.svc.cluster.local:20128/v1/models
```

## Consumers

| Consumer | Config |
|---|---|
| OmniRoute combos | `memory-maintenance`, `fast-coding`, `ali-subscriptions` reference `local/qwen4-35b-a3b` |

Hindsight was retired on 2026-12-05 (see `kubernetes/gitops/hindsight/README.md`), so the
`memory-maintenance` combo now runs on free models only. It is kept because OmniRoute
still references it, not because Hindsight consumes it.

While Hindsight was a consumer it ran `STRICT_SCHEMA_RETAIN=true`; the model satisfies a
`strict: true` JSON schema on this server and also emits `reasoning_content` alongside the
JSON body, which Hindsight ignored — the `content` field stayed valid JSON.
