# Rex development server

A [Rex](https://www.superlogical.com/rex/docs/linux/installation) server with development tools. Connect to it over SSH on the tailnet.

## Connect

```sh
ssh rex
rex hosts add rex ssh://dev@rex-homelab
```

Only `ssh-mldsa44-ed25519` keys work. To add a machine, put its public key in `authorized_keys`, push, and restart the pod.

## First start

1. Add each public key to its GitHub account. The pod then clones `~/agents` and the dotfiles within a minute.

   | Account | Public key | Clone with |
   | --- | --- | --- |
   | Personal | `~/.ssh/github_personal.pub` | `git@github.com:OWNER/REPO.git` |
   | Work | `~/.ssh/github_work.pub` | `git@github-work:OWNER/REPO.git` |

2. Apply the dotfiles: `chezmoi init --apply`.

## Image

`build-rex-image.yml` rebuilds `image/` every night at 02:09 Riyadh time. To move to the newest image, restart the pod. This ends running programs.

```sh
kubectl -n rex delete pod rex-0
```

## Install tools

Tools that you install with these commands survive a restart and a new image: `brew install`, `npm install -g`, `pnpm add -g`, `bun add -g`, `pipx install`, `uv tool install`, `go install`, and `cargo install`. They are on the `rex-home` volume.

- Each pod start updates all Homebrew packages in the background. It also installs the packages in `image/Brewfile`.
- Your own copy of a tool in `~/.local/bin` replaces the one in the image. The nightly build does not update it.
- `dnf` does not work in the pod. Add system packages to `image/Dockerfile`.
- Docker images, containers, and volumes do not survive a restart.

## Security

- The Docker sidecar is privileged. Anyone who can log in can get root on the node.
- The network policy allows only DNS and the internet. Cilium does not enforce it while `policyAuditMode` is `true` in `kubernetes/bootstrap/cilium/values.yaml`, so the pod can also reach the LAN.
