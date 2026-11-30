# openbot

Self-hosted OpenBot (`ghcr.io/nightly-labs/openbot`) on Kubernetes. One StatefulSet with one
writer per volume, no Service, and no inbound ports. The container only connects out.

## Shape

- `statefulset.yaml` runs the pinned `v0.81.3` image as UID/GID 1000 with the custom
  `openbot.json` seccomp profile, a 1 GiB memory-backed `/dev/shm`, and a 60 second stop grace
  period.
- `pvc.yaml` is a 100 GiB Longhorn volume mounted at `/data`. The database, keyring, and keyring
  password live there and must be backed up as one unit.
- `networkpolicy.yaml` denies all ingress and all egress except cluster DNS and public IPv4.
  Private, cluster, link-local, and Tailscale CGNAT ranges are denied.
- The `workloads` ApplicationSet creates the Argo CD Application from this directory. No separate
  Application manifest is needed.

## Node prerequisite

OpenBot's entrypoint checks that it can create a user namespace. Talos reports
`user.max_user_namespaces=0` by default, so the container exits until the limit is raised.

The node change is in `talos/patches/openbot-seccomp.yaml` and is applied to every node with:

```sh
talosctl patch machineconfig -n <node-ip> -m no-reboot \
  -p @talos/patches/openbot-seccomp.yaml
```

It does two things:

1. Installs the pinned `docker/seccomp.json` profile as `openbot.json`. Pods reference it as
   `profiles/openbot.json`.
2. Sets `user.max_user_namespaces` to `11255`.

`talos/talconfig.yaml` carries the same patch for a future `talhelper genconfig`.

The `talos/clusterconfig/*.sops.yaml` files were already stale before this app was added. They
lack the live `GOMEMLIMIT`, etcd subnets, node IP settings, and the Tailscale extension. Do not
apply them as-is. Reconcile them from the live machine configs in a separate change.

## Deploy and verify

```sh
kubectl -n openbot get pod,svc,pvc
kubectl -n openbot logs -f openbot-0
kubectl -n openbot exec openbot-0 -- openbot status
```

The first start creates the keyring and database. `openbot status` is the upstream check.

Then sign in interactively. It needs the email code:

```sh
kubectl -n openbot exec -it openbot-0 -- openbot login
```

After login, name the server and connect providers from the OpenBot app. The container has no
published port. Clients reach it through the account server and TURN.

## Upgrades

Never start an older tag against migrated data. For each upgrade:

1. Read the release notes and confirm the new tag is newer than the running one.
2. Diff `docker/compose.yaml` and `docker/seccomp.json` at the new tag against the deployed copies.
3. Pull the new tag, check its version and architecture, and mirror it into Harbor.
4. Back up the whole `/data` volume while the pod is stopped.
5. Replace the image tag and digest.

## Backups

Longhorn has no backup target and no recurring jobs. Until that is configured, a backup is a
manual VolumeSnapshot or Longhorn backup taken while the StatefulSet is scaled to zero. Do not run
a second container against the same volume.

## Vaultwarden

The vault is exposed only on the tailnet as `vaultwarden.tail6c5083.ts.net`. `vaultwarden-egress.yaml`
creates a Tailscale egress proxy for that name and a ClusterIP Service in the `tailscale` namespace.
The pod's `hostAliases` maps the tailnet name to that ClusterIP, so TLS still validates against the
tailnet certificate. No cluster DNS change is needed.

In the OpenBot Vaultwarden connector, use `https://vaultwarden.tail6c5083.ts.net` with the API key
and master password. This is the joined-server flow, not the desktop CLI session-key flow.

The ClusterIP `10.111.255.250` is fixed. If it ever collides with another Service, change it in both
`vaultwarden-egress.yaml` and the `hostAliases` entry. The supported alternative is a Tailscale
`DNSConfig` nameserver plus a `.ts.net` stub in CoreDNS. That touches the Talos-managed CoreDNS
ConfigMap, so this app uses the fixed ClusterIP instead.

## Open risks

- Kubernetes is untested upstream. Only the Docker path is documented.
- `openbot login` inside a container is untested upstream.
- Codex bubblewrap is expected to fail. Use Ask first or Full access for Codex agents.
- Agents share UID 1000 inside the container and can read each other's files and every
  environment variable.
- The Longhorn `longhorn` class keeps the PV after the PVC is deleted. Confirm that is wanted
  before removing the app.
