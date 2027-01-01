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

keys=/run/secrets/rex-ssh
ln -sfn "$keys/id_ecdsa" "$HOME/.ssh/github_personal"
ln -sfn "$keys/id_ecdsa.pub" "$HOME/.ssh/github_personal.pub"
ln -sfn "$keys/github_work" "$HOME/.ssh/github_work"
ln -sfn "$keys/github_work.pub" "$HOME/.ssh/github_work.pub"

# Retries until the public key is on GitHub.
clone() {
  [ -d "$2/.git" ] || git clone -q "git@github.com:alialjaffer/$1.git" "$2" 2>/dev/null
}
(until clone agents "$HOME/agents" && clone dotfiles "$HOME/.local/share/chezmoi"; do sleep 60; done
 echo "The agents and dotfiles repos are in place.") &

(until rex-dev-brew-sync; do echo "Homebrew sync failed. The next try is in 5 minutes." >&2; sleep 300; done
 echo "The Homebrew packages are up to date.") &

/usr/sbin/sshd -D -e -f /etc/rex-dev/sshd_config &
sshd=$!
rex server run &
rex=$!

# Rex saves its sessions on SIGTERM.
trap 'kill -TERM "$rex" "$sshd" 2>/dev/null; wait "$rex"; exit 0' TERM INT
wait -n "$sshd" "$rex"
echo "sshd or rex stopped." >&2
exit 1
