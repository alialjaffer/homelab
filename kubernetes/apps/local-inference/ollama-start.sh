#!/bin/bash
# Create/start the GPU Ollama container. Idempotent; safe to call any time.
#
# Always recreates the container instead of `docker start`-ing an existing one:
# on this Docker setup a restarted container comes back with an empty
# NetworkSettings.Ports, so the published port silently disappears while the
# container reports "Up" and inference looks alive. `--network host` is not an
# option either: it binds Docker's own VM namespace, not the WSL one.
set -u

if docker ps --format '{{.Names}}' | grep -qx ollama; then
  if curl -s -m 3 -o /dev/null http://127.0.0.1:11434/api/version; then
    echo "already running and serving"
    exit 0
  fi
  echo "container up but API dead - recreating"
fi

docker rm -f ollama >/dev/null 2>&1 || true

docker run -d \
  --name ollama \
  --gpus all \
  --restart unless-stopped \
  -p 11434:11434 \
  -e OLLAMA_KEEP_ALIVE=120s \
  -e OLLAMA_MAX_LOADED_MODELS=1 \
  -e OLLAMA_NUM_PARALLEL=1 \
  -e OLLAMA_FLASH_ATTENTION=1 \
  -v /root/.ollama:/root/.ollama \
  ollama/ollama:latest >/dev/null

for i in $(seq 1 20); do
  if curl -s -m 2 -o /dev/null http://127.0.0.1:11434/api/version; then
    echo "serving after ${i}s"
    exit 0
  fi
  sleep 1
done
echo "FAILED: API not reachable after 20s"
docker logs --tail 5 ollama 2>&1
exit 1
