# Postgres: backups and restore

Why it is like this: [ADR 0030](../decisions/0030-postgres-backups.md). Only where `components.cnpgBarmanPlugin` is on (`staging`).

## What there is

| | |
|---|---|
| Databases | `litellm/litellm-db`, `backstage/portal-db` |
| Where | `<destination>/<namespace>/<database>-<cluster ID>/` (`base/` and `wals/`); the destination and the ID are `backup` in `~/.kruzer/<env>/cluster.yaml` |
| When | a base backup every day at 06:00 UTC, one when the schedule is created, and the WAL as it is written (at most 5 min late when there are writes) |
| Kept | 7 days (the plugin). A path no cluster uses any more: 30 days (the bucket's rule), also if the environment sleeps that long |
| After `make sleep` | the operator runs the backup it missed when the cluster wakes |
| Checked by | `make verify`: the last backup in the bucket is less than 26 h old, both databases archive, who may use the bucket |

**A backup by hand**, for example before a risky change. A failed one is not tried again until the next day, so this is also the fix for that:

```sh
kubectl create -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata: { generateName: litellm-db-manual-, namespace: litellm }
spec: { cluster: { name: litellm-db }, method: plugin, pluginConfiguration: { name: barman-cloud.cloudnative-pg.io } }
EOF
```

**If archiving fails**, the WAL stays on the volume (1-2 GiB) and Postgres stops when it is full. Look at `kubectl -n <namespace> logs <database>-1 -c plugin-barman-cloud`. `Expected empty archive` means that the database is new and its path is not: give it a new `backupGeneration` (below).

## Restore into a scratch namespace

It changes nothing of the source: the scratch database gets a **read-only** grant on one prefix, which **expires in 2 h**, and it archives nothing. The grant (with `gcloud`) and the namespace (with `kubectl`) are the two exceptions to "everything through Git" that Juank approved on 2026-12-28; both are removed at the end. Run the steps in one `bash` shell, from the repo's root.

### 1. What to restore

```sh
export ENV=staging KUBECONFIG=~/.kruzer/staging/kubeconfig
SRC_NS=litellm DB=litellm-db DBNAME=litellm          # or: backstage portal-db backstage
NS=kruzer-verify-restore
DEST="$(yq '.backup.destination' ~/.kruzer/$ENV/cluster.yaml)"; BUCKET="${DEST#gs://}"
gcloud storage ls "$DEST/$SRC_NS/"                   # one folder per cluster there has been
SERVER="$DB-$(yq '.backup.clusterId' ~/.kruzer/$ENV/cluster.yaml)"   # or an older one
IMAGE="$(yq '.components.backstage.postgresImage' clusters/$ENV/values.yaml)"
```

To compare afterwards, count in the source and then send its last WAL to the bucket: `select pg_switch_wal()`.

### 2. The grant

```sh
PROJECT="$(yq '.gcp.project' clusters/$ENV/infra.yaml)"
NUMBER="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
MEMBER="principal://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/$PROJECT.svc.id.goog/subject/ns/$NS/sa/$DB"
UNTIL="request.time < timestamp('$(jq -nr 'now + 7200 | floor | todate')')"
OBJECTS="resource.name.startsWith('projects/_/buckets/$BUCKET/objects/$SRC_NS/')"
gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" --member="$MEMBER" --role=roles/storage.bucketViewer \
  --condition="title=restore-test-bucket,expression=$UNTIL" --format=none
gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" --member="$MEMBER" --role=roles/storage.objectViewer \
  --condition="title=restore-test-objects,expression=$UNTIL && (resource.type == 'storage.googleapis.com/Bucket' || $OBJECTS)" --format=none
```

A new grant can take a few minutes to work: the restore retries.

### 3. The database

The policy closes the namespace: it holds a copy of real data.

```sh
kubectl create -f - <<EOF
apiVersion: v1
kind: Namespace
metadata: { name: $NS, labels: { pod-security.kubernetes.io/enforce: restricted } }
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: { name: restore, namespace: $NS }
spec:
  endpointSelector: {}
  enableDefaultDeny: { egress: true, ingress: true }
  ingress:
    - fromEndpoints: [{ matchLabels: { k8s:io.kubernetes.pod.namespace: cnpg-system, k8s:app.kubernetes.io/name: cloudnative-pg } }]
      toPorts: [{ ports: [{ port: "8000", protocol: TCP }] }]
  egress:
    - toEndpoints: [{ matchLabels: { k8s:io.kubernetes.pod.namespace: kube-system, k8s:k8s-app: kube-dns } }]
      toPorts:
        - ports: [{ port: "53", protocol: ANY }]
          rules: { dns: [{ matchPattern: "**.cluster.local" }, { matchPattern: "**.internal" }, { matchName: storage.googleapis.com }] }
    - toEntities: [kube-apiserver]
      toPorts: [{ ports: [{ port: "443", protocol: TCP }, { port: "6443", protocol: TCP }] }]
    - toFQDNs: [{ matchName: storage.googleapis.com }]
      toPorts: [{ ports: [{ port: "443", protocol: TCP }] }]
    - toCIDR: [169.254.169.254/32]
      toPorts: [{ ports: [{ port: "80", protocol: TCP }] }]
---
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata: { name: origin, namespace: $NS }
spec:
  configuration:
    destinationPath: $DEST/$SRC_NS/
    googleCredentials: { gkeEnvironment: true }
    wal: { compression: gzip }
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata: { name: $DB, namespace: $NS }
spec:
  instances: 1
  enablePDB: false
  imageName: $IMAGE
  storage: { size: 2Gi }
  resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { memory: 512Mi } }
  bootstrap:
    recovery: { source: origin, database: $DBNAME, owner: $DBNAME }
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters: { barmanObjectName: origin, serverName: $SERVER }
EOF
kubectl -n $NS wait --for=condition=Ready cluster.postgresql.cnpg.io/$DB --timeout=10m
```

It recovers up to the last WAL in the bucket. For an earlier moment, add `recoveryTarget: { targetTime: "2026-12-28 05:30:00+00" }` to `recovery`.

### 4. Compare

Counts only, never the rows. The same query on the source (`-n $SRC_NS`) and on the copy (`-n $NS`):

```sh
kubectl -n $NS exec $DB-1 -c postgres -- psql -d litellm -tAc 'select count(*), sum(spend) from "LiteLLM_SpendLogs"'
kubectl -n $NS exec $DB-1 -c postgres -- psql -d backstage_plugin_catalog -tAc 'select count(*) from final_entities'
```

### 5. Clean up

```sh
kubectl delete namespace $NS
gcloud storage buckets get-iam-policy "gs://$BUCKET" --format=json \
  | jq -c --arg m "$MEMBER" '.bindings[] | select(.members | index($m)) | [.role, .condition.title, .condition.expression]' \
  | while IFS= read -r b; do
      gcloud storage buckets remove-iam-policy-binding "gs://$BUCKET" --member="$MEMBER" --role="$(jq -r '.[0]' <<<"$b")" \
        --condition="title=$(jq -r '.[1]' <<<"$b"),expression=$(jq -r '.[2]' <<<"$b")" --format=none </dev/null
    done
make verify ENV=$ENV     # "only the databases may use the backup bucket" fails while a grant is left
```

## Replace a database with its backup

For a database that is lost or damaged, in its own namespace. No grant is needed: its ServiceAccount already reads every path under its prefix, those of earlier clusters too. **Not tried yet**: the test above proves the recovery, not these steps. Steps 3 to 5 change the cluster outside Git: ask Juank before each use (the two exceptions above do not cover them).

The order matters: the old database must be stopped before its path changes. Otherwise it writes into the new path, and the new database finds it in use (`Expected empty archive`).

1. Do the scratch restore first: it says whether the backup is good.
2. Prepare a PR, without merging it:
   - `backupGeneration` (2, then 3…) in `components.litellm` or `components.backstage` of `clusters/<env>/values.yaml`: the new database archives into a new path;
   - in the database's `postgres.yaml`, `bootstrap.recovery` and `externalClusters` as above instead of `bootstrap.initdb`, behind a value that only this environment sets (`local` uses the same chart). `barmanObjectName` is the database's own `ObjectStore`, and `serverName` the path to read. Keep `secret`, so the password stays the one in the secrets backend.
3. Stop the old database, if it still runs: `kubectl -n <namespace> annotate cluster.postgresql.cnpg.io <database> cnpg.io/hibernation=on`. Wait until its pod is gone; its last WAL goes to the old path.
4. Merge, wait until the `Cluster` shows the new `serverName`, and delete the `Cluster`. **Its volume goes with it.** Argo CD creates it again from the backup. If it does not, Argo CD may still be retrying the sync of an older commit (seen with a planted database that never got ready): terminate that sync, in its UI or with `argocd app terminate-op`.
5. Take a backup by hand (above): the schedule already exists, so it does not take its first one again.
6. Once it is `Ready`, a second PR takes the recovery out and leaves `backupGeneration`. `bootstrap` is only read when a database is created, and the next rebuild must not look for that old path.

A database created again **empty** in the same cluster follows steps 2 (only `backupGeneration`), 3, 4 and 5. A new cluster (`make down`, `make up`) needs nothing.
