const MODEL = "@cf/openai/whisper-large-v3-turbo";
const MAX_BYTES = 25 * 1024 * 1024;

const json = (body, status = 200) =>
  Response.json(body, { status, headers: { "cache-control": "no-store" } });

function authorized(request, expected) {
  const header = request.headers.get("authorization");
  const token = header?.startsWith("Bearer ")
    ? header.slice(7)
    : (request.headers.get("x-api-key") ?? "");
  const a = new TextEncoder().encode(token);
  const b = new TextEncoder().encode(expected ?? "");
  if (b.length === 0 || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== "/v1/audio/transcriptions") {
      return new Response("not found", { status: 404 });
    }
    if (request.method !== "POST") {
      return new Response("method not allowed", { status: 405 });
    }
    if (!authorized(request, env.STT_TOKEN)) {
      return json({ error: "unauthorized" }, 401);
    }

    const form = await request.formData();
    const file = form.get("file");
    if (!(file instanceof File)) {
      return json({ error: "multipart field 'file' is required" }, 400);
    }
    if (file.size > MAX_BYTES) {
      return json({ error: "file too large" }, 413);
    }

    let result;
    try {
      result = await env.AI.run(MODEL, {
        audio: { body: file.stream(), contentType: file.type || "audio/ogg" },
        task: "transcribe",
      });
    } catch (error) {
      return json({ error: `transcription failed: ${error.message}` }, 502);
    }
    return json({ text: result.text ?? "" });
  },
};
