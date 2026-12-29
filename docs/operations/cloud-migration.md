# Cloud migration

How to move an environment's platform and data to another cluster or provider. The design does not change: a new infra layer fulfils the contract ([ADR 0001](../decisions/0001-two-layers-with-a-contract.md)), Argo CD deploys the same Git, and only the state in the [data inventory](data-inventory.md) has to be carried.

**One migration has been run**: Mac (`local`) → GKE (`staging`), on 2026-12-28 (GKE migration T11). **It moved no data**: LiteLLM started empty on `staging` (Juank, 2026-12-28), so steps 2 and 3 are still drafts for a later move. Each step says what is known:

| Mark | Meaning |
|---|---|
| ✅ **run** | Run on `staging`; the result is in the [GKE plan](../../specs/gke-migration/plan.md) §17 |
| ⬜ **not run** | A draft from the plan. **Do not copy it without checking it** |

Names used below: `OLD` is the environment that is left and `NEW` the one that replaces it (T11: `OLD=local`, `NEW=staging`).

## Before starting

1. Read the [data inventory](data-inventory.md): what moves, what is rebuilt, what starts empty.
2. Back up the Mac: `make home-backup FILE=<path>` and `make home-restore-test FILE=<path>` ([Operations](../operations.md#backup-of-kruzer)).
3. `make check-tools ENV=$NEW`, and the provider's login (GKE: `gcloud auth login` and `gcloud auth application-default login`).
4. If data moves, `OLD` must be running and healthy. **`local` no longer exists** (deleted on 2026-12-28, after T11), and T11 did not need it. Before creating it again, read "Local debt" in [`tasks.md`](../../specs/gke-migration/tasks.md), then `make up ENV=local` and `make verify ENV=local` ([ADR 0026](../decisions/0026-local-frozen-staging-first.md)).
5. If data moves, write down the totals to compare at the end (step 4).

A new provider also needs its infra layer (`infra/<provider>/`) and its overlay (`clusters/<env>/`) merged first. That is its own project, with its own spec.

## The sequence

The new platform comes up **before** the freeze, so writes stop only while the data is copied.

### 1. The new platform, empty

✅ **run** on GKE, though never from nothing to the end in one run (see [Times](#times-measured-on-staging)).

```sh
caffeinate -i make up ENV=$NEW      # infra layer, bootstrap, secrets from the Mac, every app
make verify ENV=$NEW
```

To start from an empty cluster when one already exists, use [Rebuild an environment](#rebuild-an-environment).

### 2. Freeze the writes on the old one

⬜ **not run.** Nothing may write to the data that moves: stop the agent runtime, if it runs there, and LiteLLM. Argo CD reverts a manual scale (`selfHeal`), so its Application is paused first.

```sh
export KUBECONFIG=~/.kruzer/$OLD/kubeconfig
kubectl -n argocd annotate application litellm argocd.argoproj.io/skip-reconcile=true
kubectl -n litellm scale deployment litellm --replicas=0
```

To go back: scale it to 1 and remove the annotation.

### 3. Copy the data

⬜ **not run.** There are two ways:

- **A small database** (for example LiteLLM's): `pg_dump` on `OLD`, restored on `NEW` with LiteLLM stopped there too. Sent from one cluster to the other through a pipe, no copy stays on the Mac.
- **A large one, or an `OLD` that no longer answers**: from its last backup in the bucket ([Postgres backups](postgres-backups.md)). The restore into a scratch namespace is ✅ tested; replacing a database in place is ⬜.

```sh
# Draft: which tables, and how they meet the rows NEW already has, is not decided (below).
kubectl --kubeconfig ~/.kruzer/$OLD/kubeconfig -n litellm exec litellm-db-1 -c postgres -- pg_dump -Fc -d litellm <tables> \
  | kubectl --kubeconfig ~/.kruzer/$NEW/kubeconfig -n litellm exec -i litellm-db-1 -c postgres -- pg_restore -d litellm <options>
```

**Open, for the first move of LiteLLM's data: the keys are not the same.** Each environment has its own values for the agents' keys ([ADR 0024](../decisions/0024-secrets-source-on-the-mac-backend-per-environment.md)), and LiteLLM identifies a key by the hash of its value. The key sync (`platform/litellm/files/key_sync.py`) deletes a key with a known alias and another value. So a full restore brings keys that the next sync removes, and "the same total per key" has to be compared by alias, not by hash.

Object storage, when there is any (phase 3): copied bucket to bucket with `rclone`. ⬜

### 4. Compare

⬜ **Comparing totals: not run.** If data moved, the totals per key on `NEW` equal the ones of `OLD`. Then:

```sh
make verify ENV=$NEW
make verify-e2e ENV=$NEW       # waits for Juank's approval of the bump PR
```

✅ Both have passed on `staging`, without migrated data (`verify-e2e` in T8, before the switch).

### 5. Switch

✅ **run** in T11, with no data to move and two different domains. What points at the old environment:

| What | How |
|---|---|
| DNS | external-dns publishes the records of `NEW` when its platform comes up. Nothing to do when the two environments have different domains |
| GitHub sign-in | Each environment has its own OAuth App with its own callback. A new domain needs a new callback, by hand (GitHub has no API for it) |
| Webhook of the `kruzer-agents` App | One URL per App, set by hand. In T11 it stays on smee until phase 2's T14 |
| Claude Code | `make mcp-setup ENV=$NEW`, then `claude mcp get kruzer` shows the new URL and `✔ Connected`, and in a new session `find_service` answers (lesson [0055](../lessons/0055-headers-helper-has-no-env.md)) |

### 6. Keep the old one stopped, then destroy it

Stopped, not deleted, for a week: it is the way back. ✅ In T11 `local` was already stopped (2026-12-24); `multipass list` showed `kruzer` `Stopped`. Going back is ⬜ **not run**. ✅ Juank destroyed `local` the same day, without waiting the week (`make down ENV=local`, after a backup of `~/.kruzer/`): `staging` was healthy and no data was wanted from it.

```sh
make sleep ENV=$OLD
```

- **Going back** within that week: `make wake ENV=$OLD`, undo step 5 and, if data moved, step 2. For `local`, first follow point 4 of [Before starting](#before-starting). What was written on `NEW` meanwhile stays there.
- **Destroying it** is Juank's step, and there is no way back: `make down ENV=$OLD` deletes its volumes for good (on `local`, the whole VM, which has no backups). Only after the week and, if data moved, with the totals compared (step 4) and a backup of `NEW`, taken after the copy, restored once into a scratch namespace. In T11 no data moves: LiteLLM's old spend history is lost with the VM.
- On a cloud provider, `make infra-destroy ENV=$OLD CONFIRM=$OLD` also deletes the backups and the budget, under the same conditions.

## Rebuild an environment

✅ **run** twice on `staging` (GKE plan §17, T7). It deletes the cluster and **every volume with its data**, and creates it again under the same name.

1. If the data matters, take a backup by hand ([Postgres backups](postgres-backups.md)) and wait until it is `completed`. Write down the old path's ID, which `make down` deletes from the Mac: `yq '.backup.clusterId' ~/.kruzer/staging/cluster.yaml`. The new cluster's databases start **empty**, and it archives to another path: **the old backups are deleted 30 days after they were written**, so restore before that if the data is wanted.
2. `make down ENV=staging`. A sleeping cluster needs `make wake ENV=staging` first.
3. **By hand**: in Tailscale's admin console (Machines), remove the operator's device, `<cluster>-operator`. `make down` does not remove it.
4. `caffeinate -i make up ENV=staging`. No secret is loaded by hand: Secret Manager and the Mac keep them.
5. `make verify ENV=staging`.

If `make up` stops, read the message and run it again: it is idempotent.

### Times, measured on `staging`

2026-12-27, two Spot nodes; the rows marked T11, 2026-12-28.

| Step | Time | Notes |
|---|---|---|
| `make down` | 16 min 40 s; 16 min 51 s | Nothing of the cluster left in the project |
| `make up`, first rebuild | 14 min 22 s, then 4 min 37 s | Failed at the portal's Argo CD token: the first certificate did not exist yet (lesson [0051](../lessons/0051-first-certificate-after-bootstrap.md), fixed) |
| `make up`, second rebuild | 6 min, then 11 min 40 s | Stopped after Terraform: GKE gave no node count yet (lesson [0052](../lessons/0052-gke-node-count-lags.md), fixed) |
| `make up` with nothing to change | 4 min 18 s | |
| `make sleep` | 6 min 50 s; T11: 18 min | 0 nodes, the volumes stay. In T11 the databases' pods held the drain for 14 min, after Postgres had closed cleanly (GKE plan §17, T11). Each database's pod may take up to 30 min to stop (`stopDelay`; `runtime-db`'s, 60 s): let it finish |
| `make wake` | 3 min 44 s to the nodes, 5 min 43 s to every app healthy; T11: 3 min 59 s and 5 min 31 s | |
| A lost node (T11, `gcloud compute instances delete`) | 4 min 30 s to every app and pod healthy | No manual step. The Postgres row written before was still there |
| `make verify` (T11) | 13 min 36 s; 13 min 58 s | 160 checks |

So plan about 40 min for a rebuild. **One single `make up` from nothing to the end has not been seen yet.**

## Not solved: two clusters with the same environment name

T11 moves between two **different** environments. Moving `staging` from one provider to another under the same name ([ADR 0022](../decisions/0022-environments-local-staging-prod.md)) has both clusters alive for a while, and today they would collide:

- `~/.kruzer/<env>/` holds one kubeconfig and one contract: the new cluster's would overwrite the old one's.
- `clusters/<env>/infra.yaml` names one provider, and both Argo CDs would follow the same `clusters/<env>/values.yaml`.
- Both external-dns would manage the same names. With the same owner ID (the cluster's name) each would undo the other's records; with another one, the new cluster cannot take them while the old one's exist.
- The backups are in the old provider's bucket, which the new cluster's identity cannot read.

It needs a decision, and an ADR, before the first move of that kind.
