# openbot

Self-hosted OpenBot (`ghcr.io/openbot-hub/openbot`) on Kubernetes. Two independent instances,
`openbot` for personal use and `openbot-work` for work. Each has its own StatefulSet, Longhorn
volume, account, and provider sign-ins. One writer per volume.

## Shape

- `statefulset.yaml` and `statefulset-work.yaml` run the pinned `v0.98.1` image as UID/GID 1000
  with the custom `openbot.json` seccomp profile, a 1 GiB memory-backed `/dev/shm`, and a 60 second
  stop grace period. Preferred anti-affinity keeps the two pods on different nodes.
- `pvc.yaml` and `pvc-work.yaml` are separate 100 GiB Longhorn volumes mounted at `/data`. The
  database, keyring, and keyring password live there and must be backed up as one unit per instance.
- `service.yaml` and `service-work.yaml` expose only the setup page on port 3000.
  `ingress-tailnet.yaml` and `ingress-work-tailnet.yaml` publish that page on the tailnet.
- `networkpolicy.yaml` denies all ingress except the tailnet proxy on port 3000. Egress allows
  cluster DNS, public IPv4, and the shared Vaultwarden egress proxy.
- The `workloads` ApplicationSet creates the Argo CD Application from this directory. No separate
  Application manifest is needed.

## Two instances

| Instance | StatefulSet | PVC | Tailnet setup page |
| --- | --- | --- | --- |
| Personal | `openbot` | `openbot-data` | `https://openbot.tail6c5083.ts.net` |
| Work | `openbot-work` | `openbot-work-data` | `https://openbot-work.tail6c5083.ts.net` |

Each instance signs in with the account you choose. They do not share a database, keyring, or
provider sign-in. Configure the Vaultwarden account separately in each instance. Sign in to one
account for work and another for personal if that is the split you want.

The setup page can only sign a signed-out server in and show its status. It refuses a sign-in when
the server already has a session. It is tailnet-only, but any device on the tailnet can reach a
signed-out page, so sign in right after the first start. If the tailnet grows beyond your own
devices, restrict these names with a Tailscale ACL.

The setup page is not the OpenBot app. After sign-in, use `openbot.run/app`, the desktop app, or
the phone app with the same account and select the server. The server still connects out to the
account service and TURN. To sign out or switch accounts, run `openbot logout` in the pod.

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
kubectl -n openbot get pods,pvc,svc,ingress
kubectl -n openbot exec openbot-0 -- openbot status
kubectl -n openbot exec openbot-work-0 -- openbot status
```

The first start creates each keyring and database. `openbot status` is the upstream check. The
Ingress `ADDRESS` stays empty until the Tailscale proxy is up and the certificate is issued.

Sign in from a browser on the tailnet:

```text
https://openbot.tail6c5083.ts.net
https://openbot-work.tail6c5083.ts.net
```

The page asks for the email and the code. If you prefer the terminal, run
`kubectl -n openbot exec -it <pod> -- openbot login`.

## Backup runbook

The PVC holds the database, the keyring, and the keyring password. Keep them together. Longhorn
has no off-cluster backup target, so a VolumeSnapshot is local to the cluster and protects against
app mistakes, not node or site loss.

1. Stop the only writer and wait for the pod to exit:

   ```sh
   kubectl -n openbot scale statefulset openbot --replicas=0
   kubectl -n openbot wait --for=delete pod/openbot-0 --timeout=120s
   ```

2. Snapshot the whole volume:

   ```sh
   name=openbot-data-$(date -u +%Y%m%d%H%M)
   cat <<EOF | kubectl apply -f -
   apiVersion: snapshot.storage.k8s.io/v1
   kind: VolumeSnapshot
   metadata:
     name: $name
     namespace: openbot
   spec:
     volumeSnapshotClassName: longhorn-snapshot
     source:
       persistentVolumeClaimName: openbot-data
   EOF
   ```

3. Start the writer again:

   ```sh
   kubectl -n openbot scale statefulset openbot --replicas=1
   ```

4. Test the restore in a scratch namespace. Restore the snapshot into a new PVC, start a second
   OpenBot with a different name, and keep it signed out. Never run it against the live volume.

## Upgrade runbook

Never start an older tag against migrated data. An older OpenBot cannot open a database that a
newer one migrated.

`.github/workflows/update-openbot-image.yml` checks for a new `openbot-hub/openbot` release
every 12 hours (`0 */12 * * *`, plus manual `workflow_dispatch`). On the `arc-runner-homelab`
runner it diffs `docker/compose.yaml` and `docker/seccomp.json` between the pinned tag and the
new tag, mirrors the new image into Harbor with `.github/scripts/mirror-image.sh`, pins the new
tag and digest in both StatefulSets and the pinned-version line above, then commits as the
`update-manifests-homelab` bot — which also triggers the hard-refresh workflow for this app. If
`compose.yaml` or `seccomp.json` changed, the run fails before touching anything; do the manual
runbook below instead. The workflow does not take a VolumeSnapshot first, so a bad upstream
migration rolls out on the next check — pin by reverting the bot commit if that ever happens
(the old digest stays in Harbor).

1. Read the release notes and confirm the new tag is newer than the running one.
2. Diff `docker/compose.yaml` and `docker/seccomp.json` at the new tag against the deployed copies.
   If `seccomp.json` changed, update `talos/patches/openbot-seccomp.yaml` and reapply it to every
   node before the new image starts.
3. Mirror the new image into Harbor:

   ```sh
   ~/agents/skills/mirror-image/scripts/mirror-image.sh -p linux/amd64 \
     ghcr.io/openbot-hub/openbot:vX.Y.Z \
     harbor.alialjaffer.com/mirror/openbot:vX.Y.Z
   ```

4. Run the backup runbook and keep the snapshot.
5. Set the new tag and pushed digest in `statefulset.yaml`, commit, and let Argo sync.
6. Run `kubectl -n openbot exec openbot-0 -- openbot status` and check the logs.

## Monitoring

Alloy collects pod logs from every namespace except `kube-system`, so `namespace="openbot"` and
`app="openbot"` appear in Loki. The kube-prometheus stack includes `KubePodCrashLooping` and
`KubePodNotReady`, which cover this namespace without a new rule.

## Vaultwarden

The vault is exposed only on the tailnet as `vaultwarden.tail6c5083.ts.net`. `vaultwarden-egress.yaml`
creates a Tailscale egress proxy for that name and a ClusterIP Service in the `tailscale` namespace.
The pod's `hostAliases` maps the tailnet name to that ClusterIP, so TLS still validates against the
tailnet certificate. No cluster DNS change is needed.

In each instance's OpenBot Vaultwarden connector, use `https://vaultwarden.tail6c5083.ts.net` with
that instance's API key and master password. This is the joined-server flow, not the desktop CLI
session-key flow. Both instances share the egress proxy, but each stores its own vault account in
its own `/data`.

The ClusterIP `10.111.255.250` is fixed. If it ever collides with another Service, change it in both
`vaultwarden-egress.yaml` and the `hostAliases` entry. The cluster now runs the `ts-dns` DNSConfig
and a CoreDNS `.ts.net` stub, so other pods can resolve in-cluster Tailscale names. This app keeps
the fixed ClusterIP for the connector because the `hostAliases` entry is pinned and the Cilium
policy allows only the egress Service on 443.

## Tailnet SSH

The Talos nodes run the Tailscale extension, and the nodes route pod egress to the tailnet. The
`openbot` Cilium policy allows TCP 22 to `100.64.0.0/10` and keeps the rest of the tailnet denied,
except the Vaultwarden egress proxy on 443.

The pod DNS resolves in-cluster `.ts.net` proxy names through the `ts-dns` DNSConfig and the
CoreDNS stub. Tailnet SSH still uses the target's tailnet IP: the DNS records point at in-cluster
proxies, not at the device, and the `openbot` Cilium policy allows only TCP 22 to `100.64.0.0/10`.

Put the SSH private key in the OpenBot Vault as an API-key item. The agent reads the key path and
runs:

```sh
ssh -i <vault-key-path> -o IdentitiesOnly=yes user@<tailnet-ip>
```

The image has OpenSSH 9.6, which cannot use ML-DSA keys. At each pod start, the `openssh` init container
installs the current Alpine edge client, and the wrappers in `/usr/local/bin` run it. If the install
fails, the wrappers run the image client, and ML-DSA keys do not work until the next restart.

The Vault is not a hard boundary: all agents in one instance run as
UID 1000 and can read each other's key files. Use a dedicated key per instance and Tailscale ACLs
to limit which machines that key can reach.

The policy selects both instances with `app.kubernetes.io/name: openbot`. The `app` label differs
between `openbot` and `openbot-work`, and Cilium did not enforce the earlier `matchExpressions`
selector.

## Open risks

- Kubernetes is untested upstream. Only the Docker path is documented.
- `openbot login` inside a container is untested upstream.
- Codex bubblewrap is expected to fail. Use Ask first or Full access for Codex agents.
- Agents share UID 1000 inside the container and can read each other's files and every
  environment variable.
- The Longhorn `longhorn` class keeps the PV after the PVC is deleted. Confirm that is wanted
  before removing an instance.
- Each instance requests 5 GiB and limits 10 GiB. The cluster request headroom is tight, so the
  second pod is expected to land on wrk0, wrk1, or wrk2, not wrk3.
- Both instances share the `openbot` namespace and network policy. Their data is separate, but
  this is not a namespace boundary. Split them into separate namespaces if you need separate
  quotas, policies, or RBAC.
- The setup page can sign in a signed-out server. It is tailnet-only and refuses a sign-in when a
  session exists, but sign in right after the first start.
