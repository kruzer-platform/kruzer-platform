# Data inventory

What holds state, how much it matters, and how it comes back. The rule behind it is in `CLAUDE.md` ("Technical principles", Portability): state lives only in CloudNativePG Postgres or S3-compatible object storage, and **a new stateful component adds its row here in the same PR**.

Moving all of this to another cluster: [Cloud migration](cloud-migration.md).

## What has to survive

One row per volume of `staging` (`kubectl get pvc -A`), and one for the Mac.

| State | What it holds | Importance | Backup | Restore | How much can be lost |
|---|---|---|---|---|---|
| `litellm/litellm-db-1` (Postgres, 2 Gi) | LiteLLM's spend history, budgets used, and the agents' virtual keys | **High** for the spend history: nothing else has it. The keys are created again from the secrets backend by the key sync | Daily base backup and continuous WAL to the backup bucket, kept 7 days ([Postgres backups](postgres-backups.md)) | Into a scratch namespace: tested (2026-12-28). In place of a lost database: written, **not tried yet** | About 5 min of writes (the WAL not sent yet) |
| `backstage/portal-db-1` (Postgres, 1 Gi) | The portal's databases: the catalog, and the scaffolder's history | **Low**: the catalog is read again from GitHub. Only the scaffolder's history would be lost | The same | The same | The same. In a migration it starts empty |
| `kruzer-agent-runtime/runtime-db-1` (Postgres, 1 Gi) | The agents' runs: the queue and the history (who asked, for which repo, the text of the request, how it ended) | **Medium**: the queue is short, but nothing else has the history. The cost of each run is also in LiteLLM | None in phase 2 ([ADR 0030](../decisions/0030-postgres-backups.md)) | None: it starts empty, and the runtime creates its tables | All of it |
| `monitoring/prometheus-monitoring-kube-prometheus-prometheus-db-prometheus-monitoring-kube-prometheus-prometheus-0` (10 Gi) | Metrics of the last 7 days (or 8 GB) | **Low**: useful to investigate, rebuilt with time | None, on purpose | None: it starts empty | All of it |
| `~/.kruzer/` on the Mac | The **source of truth of every secret** of every environment (`shared/secrets/`, `<env>/secrets/`), the deploy key, the billing account ID, each cluster's kubeconfig and contract, and `local`'s OpenBao keys | **Critical**: the clusters only hold copies (OpenBao on `local`, Secret Manager on `staging`) | By hand: `make home-backup FILE=<path>`, encrypted with `age`, kept outside the Mac ([Operations](../operations.md#backup-of-kruzer)) | `make home-restore FILE=<path>` on a new Mac. `make home-restore-test FILE=<path>` checks a backup against the current files | Everything saved since the last backup. `make up` and `make secret-load` warn when a secret is newer than it |

Prometheus is the accepted exception to the rule: its volume is neither Postgres nor object storage, because its metrics may be lost.

What the volumes survive on `staging`:

- **A lost node, `make sleep` and `make wake`**: the disk stays and attaches to the new node. Checked in T11 with a row written before a node was deleted.
- **`make down`: they do not survive it.** It deletes the volumes with their data. Only what is in the bucket stays, for 30 days at most.

## What lives outside the cluster

Not lost with a cluster, but part of a move to another provider.

| State | What it holds | If it is lost |
|---|---|---|
| Backup bucket (`staging`) | The Postgres backups. `make down` keeps it; `make infra-destroy` deletes it | The databases have no way back until the next backup |
| Terraform state bucket | What Terraform created. No make target deletes it | The resources have to be imported or deleted by hand |
| Secret Manager (`staging`) | Copies of the secrets | `make up` loads them again from the Mac |
| GitHub | Every repo (this one deploys the platform), the Apps, the rulesets | Outside this inventory |
| GHCR | Every image of ours. Outside any cloud, so a move does not touch it | CI builds the images again from the repos |

## What holds nothing worth keeping

- **Argo CD, the portal's docs, dashboards, alerts and every configuration**: rebuilt from Git.
- **Grafana**: no volume. A dashboard made in its UI is lost when its pod restarts; to keep it, it goes in Git.
- **Alertmanager**: no volume. Its silences are lost when its pod restarts.
- **The TLS certificate**: issued again by cert-manager on a new cluster.
- **Tailscale's devices**: their identity is in Secrets of the cluster; a new cluster registers new ones.
- **The services**: none has a volume today.

## Not here yet

They add their row in the PR that brings them: the agents' transcripts (phase 2), Loki, Tempo and Langfuse (phase 3), and the agents' conversations.

`local` was deleted on 2026-12-28 ([ADR 0026](../decisions/0026-local-frozen-staging-first.md)) and had no backups. Nothing was taken from it: LiteLLM's spend history there is not migrated (Juank, 2026-12-28) and was lost with the VM.

## Check it

The first column has to name every claim of the cluster:

```sh
KUBECONFIG=~/.kruzer/staging/kubeconfig kubectl get pvc -A --no-headers \
  -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name | while read -r ns name; do
    grep -qF "\`$ns/$name\`" docs/operations/data-inventory.md && echo "ok      $ns/$name" || echo "MISSING $ns/$name"
  done
```
