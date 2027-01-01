#!/bin/sh
# Mounted in /usr/local/bin under each OpenSSH client name.
name=${0##*/}
root=/opt/openssh
[ -e "$root/.ready" ] || exec "/usr/bin/$name" "$@"
# scp and sftp have /usr/bin/ssh compiled in.
case "$name" in scp | sftp) set -- -S /usr/local/bin/ssh "$@" ;; esac
exec "$root/lib/ld-musl-x86_64.so.1" --library-path "$root/lib:$root/usr/lib" \
  --argv0 "$name" "$root/usr/bin/$name" "$@"
