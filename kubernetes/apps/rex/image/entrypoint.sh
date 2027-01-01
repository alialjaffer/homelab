#!/bin/bash
set -euo pipefail

. /etc/profile.d/rex-dev.sh

state=$HOME/.local/state/sshd
mkdir -p "$state" "$HOME/.ssh" "$HOME/.local/share"
chmod 700 "$state" "$HOME/.ssh"
[ -e "$HOME/.bashrc" ] || cp -rn /etc/skel/. "$HOME/"
for type in mldsa44-ed25519 ed25519; do
  key=$state/ssh_host_${type//-/_}_key
  [ -e "$key" ] || ssh-keygen -q -t "$type" -N '' -C rex -f "$key"
done

# Retries until the public key is on GitHub.
clone() {
  [ -d "$2/.git" ] || git clone -q "git@github.com:alialjaffer/$1.git" "$2" 2>/dev/null
}
(until clone agents "$HOME/agents" && clone dotfiles "$HOME/.local/share/chezmoi"; do sleep 60; done
 echo "The agents and dotfiles repos are in place.") &

/usr/sbin/sshd -D -e -f /etc/rex-dev/sshd_config &
sshd=$!
rex server run &
rex=$!

# Rex saves its sessions on SIGTERM.
trap 'kill -TERM "$rex" "$sshd" 2>/dev/null; wait "$rex"; exit 0' TERM INT
wait -n "$sshd" "$rex"
echo "sshd or rex stopped." >&2
exit 1
