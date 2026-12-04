# Local GPU inference (Ollama in WSL on the desktop)

The desktop's RTX 4070 Ti SUPER serves Hindsight's LLM calls from WSL Ubuntu.
The homelab has no GPU of its own (the nodes only expose Intel i915), so this is
the one real inference device in the setup.

## Layout

| Piece | Where | Why |
| --- | --- | --- |
| Ollama container | WSL Ubuntu, Docker | Triton-level CUDA access without a native install |
| Tailscale in WSL | hostname `wsl-gpu` | WSL is NAT'd behind Windows, so the cluster cannot reach it on the LAN |
| `wsl-gpu-ollama` Service | namespace `local-inference` | Gives the cluster a name instead of a raw tailnet IP |
| `gpu-guard.ps1` | Windows, scheduled task `GpuGuard` | Releases the GPU to games on demand |
| OmniRoute provider `wsl-gpu` | namespace `omniroute` | Single ledger for every model call |
| Hindsight | namespace `hindsight` | Consumer: `local/qwen2.5-coder:14b` through OmniRoute |

## Model

`qwen2.5-coder:14b` (Q4_K_M, 9.0 GB) in a 16 GB card, 4096 context.
Measured: **67 tok/s decode**, ~2435 tok/s prefill, 10.5 GB VRAM under load.
`OLLAMA_KEEP_ALIVE=120s` unloads it two minutes after the last call, so idle VRAM
falls back to the ~1251 MiB desktop baseline and games start clean.

## Host assumptions

- WSL distro `Ubuntu`, Docker with `nvidia-container-runtime` registered, GPU
  passthrough confirmed with `docker run --gpus all ... nvidia-smi`.
- Tailscale joined from inside WSL with a `tag:k8s` auth key; the Windows host's
  own Tailscale node does **not** forward WSL ports.

## Operating it

```bash
# Is inference up, is a game running, is the GPU held?
powershell -File C:\gpu-guard\gpu-guard.ps1 -Status

# Give the GPU to Windows now / take it back now
powershell -File C:\gpu-guard\gpu-guard.ps1 -Pause
powershell -File C:\gpu-guard\gpu-guard.ps1 -Resume

# Recreate the container after a WSL restart
wsl -d Ubuntu -u root -- bash /mnt/c/gpu-guard/ollama-start.sh
```

The guard runs at boot as SYSTEM. It pauses inference while a game or launcher
is running and resumes it after 5 minutes of quiet, and a watchdog resumes
inference unconditionally after 6 hours so a stale pause cannot leave Hindsight
without a model.

## Gotchas (measured, not assumed)

- **Do not `docker start` the container.** On this Docker setup a restarted
  container comes back with an empty `NetworkSettings.Ports`: it reports `Up`,
  `docker port` prints nothing, and the API is dead. Always recreate it —
  `ollama-start.sh` does that and waits for the API.
- **`--network host` does not work here.** It binds Docker's own namespace, not
  WSL's, so nothing listens on 11434 in the distro.
- **Windows `nvidia-smi` cannot see WSL's VRAM as a process,** and this driver
  exposes no per-process GPU counters, so the guard keys on game processes, not
  on VRAM or utilisation. A VRAM-based rule read Ollama's own 10 GB as foreign
  use and stopped inference in a loop.
- **Never match driver daemons or chat apps** (`nvcontainer`, `NVDisplay.Container`,
  `Discord`) in the guard: they always run, which would pause inference forever.
- WSL interop is disabled here, so WSL cannot run Windows binaries. The guard
  therefore lives on the Windows side and drives WSL, not the reverse.
- The container carries `--restart unless-stopped`, and the guard re-checks the
  endpoint at startup, so a Windows or WSL reboot brings inference back without
  anyone logging in.
