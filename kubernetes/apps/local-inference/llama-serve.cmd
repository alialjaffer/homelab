@echo off
rem Qwen4-35B-A3B on the desktop GPU, served by llama.cpp -- not Ollama.
rem Runs as the SYSTEM scheduled task "LlamaServe" at boot, bound 0.0.0.0:20128.
rem Restart loop: the task's own restart settings do not catch a clean exit, so
rem the server is relaunched here if it ever returns.
rem
rem Port 20128, not 11434: tailscaled already listens on the tailnet address at
rem 11434 (tailscale serve -> 127.0.0.1:11434) and a 0.0.0.0 bind collides.

set LLAMA=D:\llcpp\llama-server.exe
set MODEL=D:\q4dl\model.gguf
set LOG=D:\llcpp\serve.log

:loop
"%LLAMA%" -m "%MODEL%" ^
  --alias qwen4-35b-a3b ^
  --host 0.0.0.0 --port 20128 ^
  -ngl 99 -c 32768 -fa on -np 1 -t 16 -b 2048 -ub 512 ^
  --cache-type-k f16 --cache-type-v f16 ^
  --load-mode mmap --lazy-mode on --cache-ram 2048 ^
  --jinja --no-warmup --reasoning on ^
  --temp 1.0 --top-p 0.95 --top-k 20 ^
  >> "%LOG%" 2>&1
timeout /t 5 /nobreak >nul
goto loop
