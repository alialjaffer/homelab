#!/bin/bash
# Install Homebrew on the persistent volume if it is missing, then update every package.
set -euo pipefail

prefix=/home/linuxbrew/.linuxbrew
export HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTO_UPDATE=1

if [ ! -x "$prefix/bin/brew" ]; then
  rm -rf "$prefix/Homebrew"
  git clone -q https://github.com/Homebrew/brew "$prefix/Homebrew"
  mkdir -p "$prefix/bin"
  ln -sfn ../Homebrew/bin/brew "$prefix/bin/brew"
fi

"$prefix/bin/brew" update --quiet
"$prefix/bin/brew" upgrade --quiet
"$prefix/bin/brew" bundle install --quiet --file=/etc/rex-dev/Brewfile
"$prefix/bin/brew" cleanup --quiet --prune=all -s
