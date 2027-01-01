# Rex development server

A [Rex](https://www.superlogical.com/rex/docs/linux/installation) server with development tools. Connect to it over SSH on the tailnet.

## Connect

```sh
ssh rex
rex hosts add rex ssh://dev@rex-homelab
```

Only `ssh-mldsa44-ed25519` keys work. To add a machine, put its public key in `authorized_keys`, push, and restart the pod.

## First start

1. Add the public key to GitHub: `ssh rex cat /run/secrets/rex-ssh/id_ecdsa.pub`. The pod then clones `~/agents` and the dotfiles within a minute.
2. Unlock Vaultwarden, because the dotfiles read secrets from it.
   ```sh
   bw config server https://vaultwarden.tail6c5083.ts.net
   bw login
   export BW_SESSION=$(bw unlock --raw)
   chezmoi init --apply
   ```

## Image

`build-rex-image.yml` rebuilds `image/` every night at 02:09 Riyadh time. To move to the newest image, restart the pod. This ends running programs.

```sh
kubectl -n rex delete pod rex-0
```

Only `/home/dev` survives a restart. Add system packages to `image/Dockerfile` and Homebrew packages to `image/Brewfile`.

## Security

- The Docker sidecar is privileged. Anyone who can log in can get root on the node.
- The network policy allows only DNS, the internet, and Vaultwarden. Cilium does not enforce it while `policyAuditMode` is `true` in `kubernetes/bootstrap/cilium/values.yaml`, so the pod can also reach the LAN.
