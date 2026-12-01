# assets

The `r2-assets` Worker and the source copies of the files it serves on
`assets.alialjaffer.com`.

The Worker answers `/images/*` and `/documents/*` from the `portfolio-assets` R2
bucket and redirects anything else to `alialjaffer.com`. Cached responses are
kept for a day at the edge.

The bucket, not `public/`, is what the site reads, so a file added here is not
live until it is uploaded:

```bash
cd cloudflare/assets/public
npx wrangler r2 object put "portfolio-assets/images/path/file.png" \
  --file images/path/file.png --content-type image/png --remote
```

Deploy the Worker:

```bash
cd cloudflare/assets
npx wrangler deploy
```

After a bulk upload, purge the cached objects or wait for the one-day
`Cache-Control`, otherwise the old copy keeps being served.
