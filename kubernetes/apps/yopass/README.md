# yopass

Zero-knowledge secret delivery. Public retrieval and tailnet-only creation use
the same Valkey database, so secrets created on the tailnet open at the public
host.

| Instance | URL | Mode |
| --- | --- | --- |
| Public | `https://secrets.alialjaffer.com` | `--read-only` |
| Create | `https://yopass.tail6c5083.ts.net` | normal, tailnet only |

The browser encrypts the secret before upload. The decryption key lives only in
the URL fragment, so the server stores ciphertext and never sees the key. Links
are one-time by default and expire after the selected duration.

The create instance sets `--public-url=https://secrets.alialjaffer.com`, so the
links it generates point at the public read-only instance. Text only: file
uploads are disabled on both. Both use the shared Valkey in `redis-operator`,
database 1. Vaultwarden remains tailnet-only.
