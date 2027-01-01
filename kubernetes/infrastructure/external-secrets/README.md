# External Secrets Operator (1Password)

ESO reads secrets from the 1Password vault `eso-vault` through the
`onepassword` ClusterSecretStore. It uses the 1Password SDK provider with a
read-only service account.

## 1Password item convention

- Title: `<namespace>-<secret-name>`, for example `harbor-harbor-admin`.
  Do not put `/` in a title. `op://` references split on `/`, so the item
  cannot be found by name.
- Category: Secure Note.
- One concealed field for each Secret key. The field label is the key name.
  Field labels in one item must be unique.
- Tags: `homelab` and the namespace.
- Notes: the source file, the Secret type, and any labels the Secret needs.
  ESO does not copy the notes into the Secret.

## Write an ExternalSecret

Name the file `*.externalsecret.yaml`. `.gitignore` drops every other
`*secret*.yaml` file.

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: harbor-admin
  namespace: harbor
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: onepassword
  target:
    name: harbor-admin
    creationPolicy: Owner
  dataFrom:
    - extract:
        key: harbor-harbor-admin
```

Use `data[].remoteRef.key: <item>/<field>` to read one field. Put the Secret
type and labels in `spec.target.template`.

ESO only reads from 1Password. It never writes back unless you add a
PushSecret.

## Change a secret value

1. Edit the field in the 1Password item.
2. Make ESO read it now, instead of at the next hourly refresh:

   ```bash
   kubectl -n <namespace> annotate externalsecret <name> force-sync=$(date +%s) --overwrite
   ```

3. Restart the pods that read the Secret as environment variables.

## Service account token

The token is in `onepassword-service-account.sealed.yaml`. It stays a
SealedSecret because ESO needs it before it can read 1Password.

To rotate the token:

1. Create a new service account with read access to `eso-vault`, and seal its token:

   ```bash
   op service-account create homelab-eso --vault eso-vault:read_items --raw \
     | kubectl create secret generic onepassword-service-account -n external-secrets \
         --from-file=token=/dev/stdin --dry-run=client -o yaml \
     | kubeseal -o yaml > onepassword-service-account.sealed.yaml
   ```

2. Commit the file, and let ArgoCD sync it.
3. Check that the store is `Valid`: `kubectl get clustersecretstore onepassword`.
4. Revoke the old service account in 1Password.
