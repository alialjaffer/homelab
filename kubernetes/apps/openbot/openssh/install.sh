#!/bin/sh
# Installs the current Alpine edge OpenSSH client into the shared volume.
# Always exits 0: without .ready the wrapper uses the image's own client.
root=/opt/openssh
if timeout 120 apk add --root "$root" --initdb --usermode --no-cache --no-scripts \
    --keys-dir /etc/apk/keys \
    --repository https://dl-cdn.alpinelinux.org/alpine/edge/main \
    openssh-client-default &&
  lib="$root/lib:$root/usr/lib" &&
  "$root/lib/ld-musl-x86_64.so.1" --library-path "$lib" "$root/usr/bin/ssh" -Q key-sig | grep -qx ssh-mldsa44-ed25519; then
  "$root/lib/ld-musl-x86_64.so.1" --library-path "$lib" "$root/usr/bin/ssh" -V
  touch "$root/.ready"
else
  echo "OpenSSH install failed. The pod will use the client in its image." >&2
fi
exit 0
