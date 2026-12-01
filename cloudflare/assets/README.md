# assets

Source copies of the files served on `assets.alialjaffer.com`.

Serving path: the `r2-assets` Worker reads the `portfolio-assets` R2 bucket and
answers `/images/*` and `/documents/*`. Anything else redirects to
`alialjaffer.com`. The bucket, not this directory, is what the site reads, so a
file added here is not live until it is uploaded:

```bash
cd cloudflare/assets/public
npx wrangler r2 object put "portfolio-assets/images/path/file.png" \
  --file images/path/file.png --content-type image/png --remote
```
