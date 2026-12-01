const BUCKET_NAME = "catus-locatus-images";

export default {
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("method not allowed", { status: 405 });
    }
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter(Boolean);
    if (parts[0] !== BUCKET_NAME || parts.length < 2) {
      return new Response("not found", { status: 404 });
    }
    const object = await env.BUCKET.get(parts.slice(1).join("/"));
    if (!object) return new Response("not found", { status: 404 });

    const headers = new Headers();
    object.writeHttpMetadata(headers);
    headers.set("etag", object.httpEtag);
    headers.set("cache-control", "public, max-age=3600");
    return new Response(request.method === "HEAD" ? null : object.body, { headers });
  },
};
