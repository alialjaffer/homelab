# yopass

Public zero-knowledge secret delivery at `yopass.alialjaffer.com`.

The browser encrypts the secret before upload. The decryption key lives only in
the URL fragment, so the server stores ciphertext and never sees the key. Links
are one-time by default and expire after the selected duration.

Text only: file uploads are disabled with `--disable-upload`. The app uses the
shared Valkey in `redis-operator`, database 1. Vaultwarden remains tailnet-only.
