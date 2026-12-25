const ALLOWED_PATH = /^\/(?:images|documents)\/[A-Za-z0-9._/-]+$/;
const FALLBACK_URL = "https://alialjaffer.com";

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (!ALLOWED_PATH.test(url.pathname)) {
      return Response.redirect(FALLBACK_URL, 302);
    }

    const cache = caches.default;
    const cacheKey = new Request(url.origin + url.pathname);
    const isCacheable = request.method === "GET";

    const hit = await cache.match(cacheKey);
    if (hit) {
      return isCacheable ? hit : new Response(null, { status: hit.status, headers: hit.headers });
    }

    const object =
      request.method === "HEAD"
        ? await env.BUCKET.head(url.pathname.slice(1))
        : await env.BUCKET.get(url.pathname.slice(1));

    if (!object) {
      return Response.redirect(FALLBACK_URL, 302);
    }

    const headers = new Headers();
    object.writeHttpMetadata(headers);
    headers.set("ETag", object.httpEtag);
    headers.set("Cache-Control", "public, max-age=86400");
    headers.set("Access-Control-Allow-Origin", "*");
    headers.set("X-Content-Type-Options", "nosniff");
    headers.set("Content-Security-Policy", "default-src 'none'; sandbox");
    if (headers.get("Content-Type")?.startsWith("image/")) {
      headers.set("Content-Disposition", "inline");
    }

    const response = new Response(
      request.method === "HEAD" ? null : object.body,
      { headers },
    );

    if (isCacheable) ctx.waitUntil(cache.put(cacheKey, response.clone()));
    return response;
  },
};
