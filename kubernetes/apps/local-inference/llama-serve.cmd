@echo off
rem Qwen4-35B-A3B on the desktop GPU, served by llama.cpp -- not Ollama.
rem Runs as the SYSTEM scheduled task "LlamaServe" at boot, bound 0.0.0.0:20128.
rem Restart loop: the task's own restart settings do not catch a clean exit, so
rem the server is relaunched here if it ever returns.
rem
rem --reasoning off/--reasoning-budget 0: this model reasons by default and
rem will spend an entire max_tokens budget on reasoning_content, returning an
rem empty `content`. Callers that cap max_tokens (Hindsight, coding lanes) then
rem get nothing. Verified: with these flags a 300-token request returns code in
rem `content` and a strict JSON schema still passes.
rem
rem --chat-template-file qwen4-chat-template.jinja: the model's own template
rem raised a Jinja exception for any reasoning_effort outside low/high/xhigh/off,
rem which reached callers as HTTP 500 or a bare 400 and killed whole turns. Any
rem client that always sends reasoning_effort (OpenBot, Codex-style agents,
rem OpenAI SDK wrappers) therefore failed against this server. The local copy
rem maps every known synonym to the four real levels and defaults to 'off', so
rem an effort value can never break a request and omission never turns thinking
rem on. Verified: 12 effort values, and no effort at all, all HTTP 200 with a
rem non-empty `content`. The GPU box keeps its copy at
rem C:\gpu-guard\qwen4-chat-template.jinja; update it together with this file.
rem
rem Port 20128, not 11434: tailscaled already listens on the tailnet address at
rem 11434 (tailscale serve -> 127.0.0.1:11434) and a 0.0.0.0 bind collides.
rem
rem Why these flags (measured, RTX 4070 Ti SUPER 16 GB / 32 GB RAM / Ryzen 7800X3D):
rem  -c 131072 : 128K. Measured free vs 64K: decode 99.3 vs 99.6, prefill 4447 vs
rem               4417 tok/s, at 15.1 GB VRAM instead of 13.3. KV costs 64 MiB per
rem               1K tokens and lands in VRAM (all layers are on the GPU), so free
rem               system RAM cannot hold it. 192K is the cliff: the model spills out
rem               of VRAM and prefill drops to 156 tok/s, decode to 42.8.
rem               Verified: a 127360-token prompt with a needle at 60% returned it
rem               exactly at 4946 tok/s prefill, 15.2 GB VRAM.
rem  -ub 1024   : +10% prefill (5223 vs 4749 tok/s), decode unchanged (118.8).
rem               -ub 2048 is worse (3276); -ub 256 is worse (3432).
rem  no mlock   : mmap+mlock gives +4% decode but leaves 0.1 GB RAM free and
rem               kills gaming headroom. Not worth it.
rem  cache-ram  : stays 2048. 4096 with a large context exceeds 32 GB RAM and the
rem               server dies silently right after 'model loaded'.
rem
rem The big win is NOT a flag: llama-server already reuses the prompt prefix
rem across turns. A 26K-token agent turn drops from 5.49 s cold to 1.32 s on
rem repeat (25290/26316 tokens cached). Clients must keep stable prefixes and
rem must not pass cache_prompt=false. --cache-reuse adds nothing on top.

set LLAMA=D:\llcpp\llama-server.exe
set MODEL=D:\q4dl\model.gguf
set LOG=D:\llcpp\serve.log

:loop
"%LLAMA%" -m "%MODEL%" ^
  --alias qwen4-35b-a3b ^
  --host 0.0.0.0 --port 20128 ^
  -ngl 99 -c 131072 -fa on -np 1 -t 16 -b 2048 -ub 1024 ^
  --cache-type-k f16 --cache-type-v f16 ^
  --load-mode mmap --lazy-mode on --cache-ram 2048 ^
  --jinja --no-warmup --reasoning off --reasoning-budget 0 ^
  --chat-template-file C:\gpu-guard\qwen4-chat-template.jinja ^
  --temp 1.0 --top-p 0.95 --top-k 20 ^
  >> "%LOG%" 2>&1
timeout /t 5 /nobreak >nul
goto loop
