#!/bin/sh
# Installs the current Alpine edge OpenSSH client into the shared volume.
# Always exits 0: without .ready the wrapper uses the image's own client.
root=/opt/openssh
if timeout 120 apk add --root "$root" --initdb --usermode --no-cache --no-scripts \
    --keys-dir /etc/apk/keys \
    --repository https://dl-cdn.alpinelinux.org/alpine/edge/main \
    openssh-client-default &&
  # ssh itself does not start here: this image has no account for the pod's UID.
  "$root/lib/ld-musl-x86_64.so.1" --library-path "$root/lib:$root/usr/lib" --list "$root/usr/bin/ssh" &&
  grep -q ssh-mldsa44-ed25519 "$root/usr/bin/ssh"; then
  touch "$root/.ready"
else
  echo "OpenSSH install failed. The pod will use the client in its image." >&2
fi
exit 0
