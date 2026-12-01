# stt

OpenAI-compatible speech-to-text on Workers AI, replacing the in-cluster
`speaches` deployment. `fai` posts a Telegram voice note and gets `{"text": ...}` back.

```bash
cd cloudflare/stt
npx wrangler deploy
printf '%s' "$STT_TOKEN" | npx wrangler secret put STT_TOKEN
curl -H "Authorization: Bearer $STT_TOKEN" \
  -F "file=@note.oga;type=audio/ogg" \
  https://homelab-stt.ahjfr-881.workers.dev/v1/audio/transcriptions
```

Telegram sends OGG/Opus, which Whisper accepts directly, so no transcoding is
needed. Pass the file as a stream with its content type; base64 also works but
costs more CPU and wall time.
