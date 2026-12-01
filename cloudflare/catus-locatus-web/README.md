# catus-locatus-web

Static build of the catus-locatus frontend on Workers Static Assets, served on
`team4.tuwaiqtracker.com`. The build is not in Git; it is extracted from the
pinned image that the old in-cluster `cl-fe` deployment used to run (that
deployment is gone, the image is the only copy).

```bash
docker create --platform linux/amd64 \
  docker.io/alialjaffer/c8s-loc8s-k8s-web@sha256:6537c63123dc1401c9562f37dbf0a0f159c5f14fef313cc002bcb972faffbb74
docker cp <id>:/usr/share/nginx/html ./dist
cd cloudflare/catus-locatus-web && npx wrangler deploy
```

`/api/*` is proxied to the existing tunnel. Static paths are answered by the
asset server without running the Worker, so they do not count against the
100,000 requests/day limit. Once the app has its own CI, that pipeline should
build `dist/` and run `wrangler deploy` instead.
