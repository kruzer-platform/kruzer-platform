# GKE migration — move the dev environment off the Mac

> **Amended on 2026-12-15** (Juank): the environment is named `staging`, not `gke` ([plan](plan.md) D7, [ADR 0022](../../docs/decisions/0022-environments-local-staging-prod.md)). Read `ENV=gke` and `clusters/gke/` below as `ENV=staging` and `clusters/staging/`, and `~/.kruzer/gke/` as `~/.kruzer/staging/`. `infra/gke/` is unchanged.
>
> **Amended on 2026-12-21** (Juank): the infra layer uses Terraform, not OpenTofu ([plan](plan.md) D13).
>
> **Amended on 2026-12-22** (Juank, after T1): **secrets** ([plan](plan.md) D14–D17, [ADR 0024](../../docs/decisions/0024-secrets-source-on-the-mac-backend-per-environment.md)). The Mac (`~/.kruzer/`) is the source of truth for every secret of every environment, and clusters only hold copies. `staging` uses **GCP Secret Manager**, read by ESO through Workload Identity, instead of OpenBao: no OpenBao, no Cloud KMS key and no auto-unseal on `staging`. `local` keeps OpenBao. Every mention below of OpenBao on GKE, the KMS key or auto-unseal is replaced by the plan's §7. The rows and criteria changed by this amendment are marked *(amended 2026-12-22)*.

> **Amended on 2026-12-23** (Juank): **`local` is frozen, staging-first** ([ADR 0026](../../docs/decisions/0026-local-frozen-staging-first.md)). What works on `local` at `main` 9c8afe4 stays working, and `local` is stopped (2026-12-24). New work is designed and checked on `staging` only, and what `local` misses goes on the "Local debt" list in [`tasks.md`](tasks.md). Criterion 6's "`local` keeps working on OpenBao" now means "is not broken". The open question on keeping `local` working is answered by this amendment.

> **Amended on 2026-12-28** (Juank): **LiteLLM starts empty on `staging`**. The Mac's spend history is not migrated, and criterion 9 is withdrawn. No data moves in this migration, so the runbook's freeze and copy steps stay as drafts for a later move. The changed lines are marked *(amended 2026-12-28)* or *(withdrawn 2026-12-28)*.

## Goal

Move Kruzer's development environment from RKE2 on a Multipass VM (the Mac) to **GKE Standard, zonal**, with no change to the platform's design. Leave behind a **data inventory** and a **cloud-to-cloud migration runbook**, so the next move (e.g. GCP → DigitalOcean → AWS) is the same recipe.

**Verifiable result**: `make up` against GKE brings up the whole platform from Git; `make verify` and `make verify-e2e` pass; ~~LiteLLM's spend history from the Mac is restored~~ *(amended 2026-12-28: it starts empty)*; the Mac runs no cluster.

## Why

The decision doc "Kruzer local cluster capacity: decision" (2026-12-11) measured that the Mac VM cannot hold the platform: the VM's vCPUs are not scheduled on time (etcd slow requests at 230–280 ms vs ~100 ms expected), the control plane loses its leases and restarts in a loop (lessons 0029, 0033), and the rest of phase 2 needs ~9.6 GiB of a 9.7 GiB VM. A managed control plane removes the etcd problem from our side, and dedicated cloud nodes remove the memory limit.

Why GKE: the GKE free tier credit covers the management fee of one zonal (or Autopilot) cluster per billing account, so only nodes are paid; new accounts get USD 300 in credits. The cluster stays **cloud-agnostic**: OpenBao and CloudNativePG stay inside it; only the infra layer is provider-specific. *(Amended 2026-12-22: CloudNativePG stays inside; `staging`'s secrets backend is GCP Secret Manager, holding copies of values whose source of truth is the Mac.)*

**When**: after phase 2's T8 and T9 are closed with the Mac mitigation (option A of the decision doc), and **before T10**.

## What already exists (do not rebuild)

- The two-layer contract (ADR 0001): the infra layer leaves `~/.kruzer/<env>/kubeconfig` and `cluster.yaml`; the platform layer only reads that. Portability lint (`make lint`).
- Everything else of phases 0–2 so far: Argo CD app-of-apps, OpenBao + ESO (`platform-secrets`, `service-secrets`), CloudNativePG, monitoring, Backstage + MCP, the `services` ApplicationSet, LiteLLM, the knowledge base.
- Read ADRs 0001, 0005, 0006, 0012, 0013, 0015, 0016, 0018 and the lessons for every area you touch before planning.

## Scope

### 1. Infra layer `infra/gke/` (Terraform)
- A VPC, one **zonal GKE Standard** cluster (not regional: the free tier credit applies only to zonal/Autopilot), one node pool of **Spot** VMs, ~8 vCPU / 32 GiB in total (sizing proposed in the plan, from the decision doc's numbers).
- Fulfils the contract: `~/.kruzer/gke/kubeconfig` and `cluster.yaml`. `make infra-up ENV=gke` / `make infra-down ENV=gke`.
- ~~A **Cloud KMS** key for OpenBao's auto-unseal~~ *(amended 2026-12-22: Secret Manager instead, see the note at the top)*, and a **GCS bucket** for backups, both created here. Workload Identity for both Secret Manager and the bucket (no static cloud keys in the cluster).
- A billing **budget alert**. A way to scale the node pool to zero when not in use (the control plane is free, so a stopped environment costs almost nothing).
- Cluster API access restricted (authorized networks or private endpoint); proposed in the plan.

### 2. Platform overlay `clusters/gke/`
- Storage class on GCP persistent disks; Traefik behind a `LoadBalancer` Service; the domain and TLS (below); ~~OpenBao with GCP KMS auto-unseal~~ the `platform-secrets` and `service-secrets` stores on GCP Secret Manager *(amended 2026-12-22)*; everything else the same as `clusters/local/`.
- **CNI decision (verify first)**: GKE Dataplane V2 (Cilium-based) vs our own Cilium. Phase 2's sandboxes depend on **Cilium FQDN egress policies**; the plan must confirm which option supports them on GKE (and at what cost) before anything else is built.
- The portability lint keeps passing: nothing GKE-specific outside `infra/gke/` and `clusters/gke/`.

### 3. Domain, DNS and TLS
- Juank buys a domain on **Cloudflare** (DNS stays outside any cloud, so a move is a DNS change). DNS records managed from the repo or documented, the plan decides.
- **cert-manager** with Let's Encrypt (DNS-01 through Cloudflare) for real TLS. nip.io stays for `local` only.
- **Exposure**: the plan proposes what is public and what is not. Default proposal: only what must be reachable from the internet is public (e.g. the GitHub webhook endpoint for review-pr, the OAuth callback); the UIs (portal, Grafana, Argo CD, OpenBao) are protected (login at least; private network such as Tailscale if cheap enough). Nothing is exposed over plain HTTP.

### 4. Data inventory and migration runbook (the reusable part)
- **`docs/operations/data-inventory.md`**: every component that holds state, what it holds, how important it is, and how it is backed up and restored. At least:

  | Component | State | Backup / restore |
  |---|---|---|
  | Argo CD, Grafana dashboards, configs, catalog, TechDocs | none (rebuilt from Git) | nothing |
  | Images | GHCR, outside any cloud | nothing |
  | Secrets *(amended 2026-12-22)* | **source of truth on the Mac**: `~/.kruzer/shared/secrets/` and `~/.kruzer/<env>/secrets/`, provided and generated alike; the clusters' backends (OpenBao on `local`, Secret Manager on `staging`) hold copies | re-seeded from the Mac by `make up`; **encrypted backup of `~/.kruzer/`** with a tested restore |
  | LiteLLM Postgres | spend logs, keys (keys re-synced from the secrets backend; amended 2026-12-22) | CNPG backups to the bucket; `pg_dump`/`pg_restore` for small moves |
  | Runtime Postgres (phase 2) | run records | CNPG backups |
  | Backstage Postgres | scaffolder history | optional |
  | Prometheus | metrics | not migrated |
  | Future: Loki, Tempo, Langfuse (+ ClickHouse), agent conversations | object storage | rclone bucket-to-bucket; logs/traces may stay read-only until retention ends |

- **`docs/operations/cloud-migration.md`** (runbook): new infra layer → freeze writes on the old cluster (runtime, LiteLLM) → final backups / bucket copy → `make up` on the new one with restore → `make verify` + `verify-e2e` → switch DNS, the OAuth callback, webhook URLs and `make mcp-setup` → keep the old one stopped N days → destroy.
- **CloudNativePG backups to the GCS bucket from day one** (S3-compatible object storage, so the same mechanism works on DigitalOcean Spaces and S3), with a tested restore.
- **Portability rules** in `CLAUDE.md`: all state lives in CNPG Postgres or S3-compatible object storage (no cloud-managed databases); every new stateful component adds its row to the data inventory in the same PR; each provider is only an infra layer fulfilling the contract.

### 5. This migration (Mac → GKE)
- ~~LiteLLM's spend history **is migrated** (`pg_dump` on the Mac, restore on GKE), as the first real run of the runbook.~~ *(amended 2026-12-28)* LiteLLM starts empty: the Mac's spend history is not migrated.
- Backstage's and other databases start empty (rebuilt from GitHub). Secret Manager is loaded from the Mac: the shared secrets, and `staging`'s own, generated fresh for `staging` (not copied from `local`) *(amended 2026-12-22)*. Prometheus starts empty.
- After the cutover: update the GitHub OAuth App callback and `make mcp-setup`; keep the Multipass VM stopped for one week as a fallback, then delete it (an admin task).

### 6. Spot nodes: recovery must be automatic
- *(amended 2026-12-22)* ESO reads Secret Manager, which has no seal: after ESO's pod or node is lost, it reads again on its own. (`local` keeps OpenBao and its forced resync after an unseal, lesson 0005.)
- Agent runs interrupted by a reclaimed node fail and are retried by the runtime (as the MVP already plans).
- `make verify` keeps passing after a node is deleted by hand (simulated reclaim).

## Out of scope

- Moving to EKS, DigitalOcean or any other provider (only the runbook is written).
- Cloud-managed databases or caches (they break portability). *(Amended 2026-12-22: a cloud secret manager is allowed as an environment's backend, because the source of truth stays on the Mac and a move is a reload; ADR 0024.)*
- A regional cluster, staging or production.
- Changing any platform component (Backstage, LiteLLM, monitoring) beyond what GKE needs.

## Assumptions (confirm before approving the plan)

| Assumption | Proposed value |
|---|---|
| Cluster | GKE Standard, **zonal**, one cluster |
| Nodes | **Spot**, ~8 vCPU / 32 GiB total; machine type and architecture (arm64 or amd64; images are multi-arch) proposed in the plan with prices |
| Region | Proposed in the plan (cost vs latency from Buenos Aires) |
| Domain | Bought by Juank on Cloudflare |
| Data | *(amended 2026-12-28)* Nothing is migrated: LiteLLM starts empty too, everything else is rebuilt |
| Secrets | *(amended 2026-12-22)* Source of truth on the Mac; `local` on OpenBao, `staging` on GCP Secret Manager (no KMS, no auto-unseal) |
| Budget | A monthly budget alert, value set by Juank |

## Acceptance criteria

1. `make infra-up ENV=gke` creates the cluster, ~~KMS key~~ *(amended 2026-12-22: the Secret Manager secrets and their access)*, bucket and budget alert from code; `make infra-down ENV=gke` destroys them.
2. `make up` against GKE syncs every app from Git; `make verify` and `make verify-e2e` pass.
3. The portability lint passes; nothing GKE-specific outside `infra/gke/` and `clusters/gke/`.
4. Phase 2's CNI requirement holds: a test pod with a Cilium FQDN policy reaches only the allowed hosts.
5. The UIs are reachable only as decided (TLS everywhere, no plain HTTP); the GitHub OAuth sign-in works on the real domain.
6. *(amended 2026-12-22)* Every `ExternalSecret` on `staging` reads Secret Manager through Workload Identity, and picks up a new value without manual steps after ESO's pod or node was down (a version written while ESO is stopped reaches the Kubernetes Secret). A service namespace cannot read a platform secret or another service's secret. `local` keeps working on OpenBao *(amended 2026-12-23: is not broken; new work is not added to it, ADR 0026)*.
7. Deleting a node by hand (simulated Spot reclaim) recovers without manual steps; data in Postgres survives.
8. CloudNativePG backups land in the bucket; a restore into a new Postgres cluster is tested.
9. ~~LiteLLM's spend history from the Mac appears in GKE (same totals per key).~~ *(withdrawn 2026-12-28: LiteLLM starts empty)*
10. `docs/operations/data-inventory.md` and `docs/operations/cloud-migration.md` exist; `CLAUDE.md` has the portability rules; an ADR records "dev environment on GKE" (superseding the local host for dev) with the decision doc's numbers.
11. The cluster can be scaled to zero nodes and back with one command.
12. The acceptance table is produced by the `qa` subagent; Juank checks only the 👤 items.

## Open questions for the plan

- Dataplane V2 vs our own Cilium on GKE Standard: FQDN policy support, and its cost.
- Machine type, architecture and region, with monthly prices (Spot) and the expected burn of the USD 300 credit.
- How the UIs are protected (login only, IAP, or a private network such as Tailscale) and what is public.
- How the GitHub webhook for review-pr reaches the cluster now (ingress on the domain instead of the relay).
- Terraform state: where it lives (a GCS bucket created by a bootstrap step).
- How `make up` selects the environment and keeps `local` working (the Mac stays a valid, optional target). *(Answered 2026-12-23: `local` is frozen, ADR 0026.)*
- Workload Identity setup for ~~OpenBao (KMS)~~ ESO (Secret Manager) *(amended 2026-12-22)* and CloudNativePG (GCS).
