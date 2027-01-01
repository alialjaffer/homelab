# Backup and Restore

Honestly, if there's one thing you do for this cluster, make it these backups. Most app secrets now live in the 1Password vault `eso-vault` and reach the cluster through External Secrets Operator. The Sealed Secrets key still protects the few `.sealed.yaml` files that are left, including the 1Password service account token that ESO needs to start. Same with the SOPS age key - no key, no Talos machine configs.

> [!WARNING]
> Loss of the Sealed Secrets key makes all `.sealed.yaml` files in this repository unreadable. This includes `onepassword-service-account.sealed.yaml`. Without it, ESO cannot read 1Password until you create and seal a new service account token (see `kubernetes/infrastructure/external-secrets/README.md`).

> [!WARNING]
> Loss of the SOPS age key makes all encrypted Talos machine configs unreadable. You cannot rebuild the cluster without it.

---

## Quick reference

| Term               | Meaning                                                                    |
| ------------------ | -------------------------------------------------------------------------- |
| Sealed Secrets key | The cluster private key that decrypts SealedSecret resources               |
| SOPS age key       | The age private key that decrypts `*.sops` files in `talos/clusterconfig/` |
| ArgoCD             | The GitOps controller that applies all manifests to the cluster            |
| Longhorn           | The distributed storage system that holds all persistent volumes           |

---

## Backups

### Sealed Secrets key

Do this right after you first install the cluster, and again after every rebuild. You need `kubectl` access and somewhere secure to store the key - 1Password works great here.

1. Set the kubeconfig.

   ```bash
   export KUBECONFIG=~/.kube/homelab-talos
   ```

2. Export the active Sealed Secrets private key.

   ```bash
   kubectl get secret \
     -n kube-system \
     -l sealedsecrets.bitnami.com/sealed-secrets-key=active \
     -o yaml > sealed-secrets-master-key.yaml
   ```

3. Open `sealed-secrets-master-key.yaml` and confirm it is not empty.

4. Copy `sealed-secrets-master-key.yaml` to your secure storage.

5. Delete the local copy.

   ```bash
   rm sealed-secrets-master-key.yaml
   ```

Done. The key is safely stored and gone from disk.

---

### SOPS age key

One-time thing unless you rotate the key. The file you're looking for is `~/homelab.age`. If it doesn't exist, run `age-keygen -o ~/homelab.age` first and update `.sops.yaml` with the public key.

1. Open `~/homelab.age` and confirm it has a line starting with `AGE-SECRET-KEY-`.

2. Copy `~/homelab.age` to the same secure place as the Sealed Secrets key.

3. Don't delete `~/homelab.age` from your local machine - you still need it for SOPS operations.

That's it!

---

### Application data (Longhorn)

The `offsite-backup` RecurringJob runs at 04:00 UTC and keeps 14 backups per
volume. Only volumes labelled into the `offsite` group are backed up:
couchdb, ntfy, pihole, grafana, stremio and nexotv. The target is
the `homelab-longhorn` R2 bucket, set in `kubernetes/infrastructure/longhorn/values.yaml`.

```bash
export KUBECONFIG=~/.kube/homelab-talos
kubectl -n longhorn-system get backuptarget default   # AVAILABLE must be true
kubectl -n longhorn-system get backups -o custom-columns=NAME:.metadata.name,VOLUME:.status.volumeName,SIZE:.status.size,STATE:.status.state
```

For an on-demand backup, create a backup from the volume in the Longhorn UI at
`https://lh.alialjaffer.com`, or label the PVC into the group and let the job
run.

Backups land in `s3://homelab-longhorn@auto/`.

---

### Application data (Postgres)

Every CNPG cluster streams WAL to the `homelab-cnpg` R2 bucket through the
`barman-cloud` plugin, and each one runs a nightly base backup:

```bash
kubectl -n umami get cluster umami-db \
  -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].message}'
kubectl -n umami get backups.postgresql.cnpg.io
```

The ObjectStore and the plugin entry live next to each cluster
(`objectstore.yaml`, `cnpg-cluster.yaml`). Retention is 7 days.

---

### Longhorn snapshots

Do this before Longhorn or node upgrades. It takes 2 minutes.

1. Open the Longhorn UI at `https://lh.alialjaffer.com`.
2. Go to **Volume**.
3. For each volume, click **Create Snapshot**.

Snapshots live on the same disks as the data. They are not backups.

---

## Restore

### A CNPG database from R2

Point a scratch cluster at the same ObjectStore. The plugin reads it in the
target namespace, so copy the credentials Secret and the ObjectStore first.

```bash
kubectl create namespace umami-restore
kubectl -n umami get secret umami-db-archive -o json \
  | jq '.metadata.namespace="umami-restore" | del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.ownerReferences)' \
  | kubectl apply -f -
kubectl -n umami get objectstore umami-db-archive -o json \
  | jq '.metadata.namespace="umami-restore" | del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.generation,.status)' \
  | kubectl apply -f -
```

Then create the recovery cluster. The `serverName` is the source cluster name.

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: umami-restore-db
  namespace: umami-restore
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:17.5@sha256:e6dd48683234f2b957ca2a18da4fd99e2a39a0534ac33fd2ee77e1ff7732270b
  storage:
    size: 5Gi
    storageClass: longhorn
  bootstrap:
    recovery:
      source: origin
      database: umami
      owner: umami
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: umami-db-archive
          serverName: umami-db
```

Recovery replays the base backup and every archived WAL segment, so it lands on
the latest committed transaction. Verify, then delete the namespace.

```bash
kubectl -n umami-restore get cluster umami-restore-db
kubectl -n umami-restore exec umami-restore-db-1 -c postgres -- \
  psql -U postgres -d umami -c "select count(*) from website_event"
kubectl delete namespace umami-restore
```

---

### A Longhorn volume from R2

Create a volume from the backup, bind a static PV to it, and mount it in a pod
with the fenced frontend off. Take the backup name and volume name from the
backup list above.

```yaml
apiVersion: longhorn.io/v1beta2
kind: Volume
metadata:
  name: restore-test
  namespace: longhorn-system
spec:
  size: "2147483648"
  numberOfReplicas: 2
  fromBackup: "s3://homelab-longhorn@auto/?backup=<backup-name>&volume=<volume-name>"
  accessMode: rwo
  disableFrontend: true
```

Wait for `restoreRequired: false` and `robustness: healthy`, then create a PV
with `csi.volumeHandle: restore-test`, a PVC bound to it, and a pod that
mounts the PVC. Check the data, then delete the pod, PVC, PV and volume.

---

### Sealed Secrets key on a new cluster

> [!WARNING]
> Do this before ArgoCD syncs anything. If ArgoCD syncs first, all SealedSecrets will fail to unseal and you will have to re-sync them manually after. Not fun.

Make sure the Sealed Secrets controller is running and you have `sealed-secrets-master-key.yaml` from your secure storage.

1. Copy `sealed-secrets-master-key.yaml` from your secure storage to your local machine.

2. Apply the key.

   ```bash
   kubectl apply -f sealed-secrets-master-key.yaml
   ```

3. Restart the controller so it picks up the restored key.

   ```bash
   kubectl rollout restart deployment/sealed-secrets-controller -n kube-system
   ```

4. Wait for it to be ready.

   ```bash
   kubectl rollout status deployment/sealed-secrets-controller -n kube-system
   ```

5. Delete the local copy.

   ```bash
   rm sealed-secrets-master-key.yaml
   ```

6. Check that the remaining SealedSecrets are readable.

   ```bash
   kubectl get sealedsecret -A
   ```

   The `AGE` column must show a value. A blank means the controller did not unseal the secret.

All SealedSecrets are now readable. ArgoCD can sync. ESO reads the service account token and then creates every other Secret from 1Password.

---

### Decrypt and apply SOPS-encrypted Talos machine configs

Use this when you need to re-apply a machine config after a node rebuild or config change.

You need `homelab.age` on your local machine, and both `sops` and `talosctl` installed.

**Note:** Each node has its own file in `talos/clusterconfig/`. Only the secret values are encrypted - the cluster structure is readable without decryption.

| File                                                 | Node                 |
| ----------------------------------------------------- | -------------------- |
| `talos/clusterconfig/k8s-homelab-macbook.sops.yaml`  | cp0 - 192.168.8.99   |
| `talos/clusterconfig/k8s-homelab-wrk0.sops.yaml`     | wrk0 - 192.168.8.101 |
| `talos/clusterconfig/k8s-homelab-wrk1.sops.yaml`     | wrk1 - 192.168.8.102 |
| `talos/clusterconfig/k8s-homelab-wrk2.sops.yaml`     | wrk2 - 192.168.8.103 |
| `talos/clusterconfig/k8s-homelab-wrk3.sops.yaml`     | wrk3 - 192.168.8.100 |

> [!WARNING]
> **cp0 topology change (2026-08-08):** control plane moved from the M920q (was `cp0`, 192.168.8.99, now repurposed as `wrk3`, 192.168.8.100) to the MacBook Pro (`cp0`, 192.168.8.99, config in `k8s-homelab-macbook.sops.yaml`). The Mac requires a non-standard install (custom kernel + GRUB bootloader instead of systemd-boot) - see `docs/talos-intel-mac.md` before reinstalling it via any standard flow, or it will silently regress to the boot hang that doc describes.

1. Set the age key path.

   ```bash
   export SOPS_AGE_KEY_FILE=~/homelab.age
   ```

2. Apply the config for each node. This decrypts inline without writing plaintext to disk.

   ```bash
   sops --decrypt talos/clusterconfig/k8s-homelab-macbook.sops.yaml \
     | talosctl apply-config -n 192.168.8.99 --file /dev/stdin

   sops --decrypt talos/clusterconfig/k8s-homelab-wrk0.sops.yaml \
     | talosctl apply-config -n 192.168.8.101 --file /dev/stdin

   sops --decrypt talos/clusterconfig/k8s-homelab-wrk1.sops.yaml \
     | talosctl apply-config -n 192.168.8.102 --file /dev/stdin

   sops --decrypt talos/clusterconfig/k8s-homelab-wrk2.sops.yaml \
     | talosctl apply-config -n 192.168.8.103 --file /dev/stdin

   sops --decrypt talos/clusterconfig/k8s-homelab-wrk3.sops.yaml \
     | talosctl apply-config -n 192.168.8.100 --file /dev/stdin
   ```

3. If you need the plaintext on disk for inspection, decrypt it and delete it when done.

   ```bash
   sops --decrypt talos/clusterconfig/k8s-homelab-cp0.sops.yaml \
     > /tmp/cp0-config.yaml
   # inspect, then:
   rm /tmp/cp0-config.yaml
   ```

Machine configs applied. No plaintext written to disk.

---

### Restore application data from Longhorn

Use this when a PV loses data and you need to restore from a backup.

> [!WARNING]
> Restoring overwrites current data. Scale down the application first.

Make sure the target namespace exists and the Longhorn storage class is available.

1. Scale down all deployments in the affected namespace.

   ```bash
   kubectl scale deploy --all -n <namespace> --replicas=0
   kubectl scale statefulset --all -n <namespace> --replicas=0
   ```

2. Open the Longhorn UI, go to **Backup**, and find the backup for the volume.

3. Click **Restore Latest Backup** (or pick an older one), set the target name and namespace.

4. Wait for the new volume to show `Detached`, then attach it as `rwx`/`rwo` matching the original workload claim. Easiest path: restore into a new PVC, then point the app's volume at it.

5. Scale deployments back up.

   ```bash
   kubectl scale deploy --all -n <namespace> --replicas=1
   kubectl scale statefulset --all -n <namespace> --replicas=1
   ```

6. Verify the app is running.

   ```bash
   kubectl get pods -n <namespace>
   ```

Data restored to the state at the time of backup.

---

### Full cluster recovery from scratch

This is the nuclear option - all nodes lost, rebuilding everything. Budget 1 to 3 hours depending on how fast everything syncs.

Before you start, you need all of these:

- `sealed-secrets-master-key.yaml` from your secure storage
- `homelab.age` on your local machine
- Access to this Git repo
- Physical access to the M920q Tiny nodes

1. Reinstall Talos Linux on all nodes (follow the official Talos docs).

2. Bootstrap the Talos cluster following `kubernetes/bootstrap/README.md`. Stop at Step 4. Do not apply the App-of-Apps yet.

3. Restore the Sealed Secrets key using the procedure above.

4. Continue from Step 7 in `kubernetes/bootstrap/README.md`.

5. Wait for all ArgoCD applications to hit `Synced / Healthy`.

   ```bash
   kubectl get applications -n argocd -w
   ```

6. Restore application data from Longhorn using the procedure above.

7. Confirm all services are accessible.

   | Service  | URL                               |
   | -------- | --------------------------------- |
   | ArgoCD   | `https://argocd.alialjaffer.com`  |
   | Grafana  | `https://grafana.alialjaffer.com` |
   | Longhorn | `https://lh.alialjaffer.com`      |
   | Pihole   | `https://pihole.alialjaffer.com`  |

Cluster is fully back up. Everything running.
