# 0024. Secrets: the source of truth on the Mac, a backend per environment

- **Status**: Accepted
- **Date**: 2026-12-22
- **Extends**: [0006](0006-secrets-eso-neutral-stores.md) with a backend per environment (its stores and their isolation stay). It replaces the GKE plan's first §7 (OpenBao on `staging`), which no ADR had recorded.
- **Amended by**: [0027](0027-shared-secrets-store.md) (`services_shared_*` read by a dedicated identity, not the cluster's `principalSet`) and [0029](0029-operators-identities.md) (on `staging`, `platform_*` too: ESO's own ServiceAccount reads nothing)
- **Current state**: [`docs/architecture.md`, "Decisions made"](../architecture.md#decisions-made) (secrets), and [`docs/secrets.md`](../secrets.md); in use on `staging` since the GKE migration (T5)

## Context

ADR 0006 put OpenBao behind ESO locally and AWS Secrets Manager in production. The GKE migration first planned OpenBao on `staging` too, auto-unsealed with a Cloud KMS key. Its spike (T1 e, 2026-12-22) found that OpenBao 2.7 ships the GCP KMS seal only as an external plugin, downloaded at startup. That adds a plugin, a KMS key that GCP never deletes, and a stateful component on Spot nodes, all to hold copies of values that already live on the Mac.

Where secrets came from was also split:

- provided values were in `~/.kruzer/secrets/`;
- generated values (database passwords, MCP tokens, LiteLLM keys) existed only inside each cluster's OpenBao, so losing it lost them;
- the inventory of 2026-12-22 found 11 generated values and one issued token that were not on the Mac.

## Options considered

- OpenBao on `staging` with the GCP KMS seal plugin (the plan's first version).
- OpenBao on `staging` with Shamir unseal by hand: every Spot reclaim would need a person.
- **GCP Secret Manager on `staging`, behind ESO's neutral stores, with every value's source of truth on the Mac.**

## Decision

- **The Mac is the source of truth for every secret of every environment.** Clusters hold copies.
  - `~/.kruzer/shared/secrets/` holds values that are the same everywhere.
  - `~/.kruzer/<env>/secrets/` holds one environment's values.
  - Files are mode 600 and folders 700.
- **Generated values are generated on the Mac**, saved there, then loaded. Nothing is generated only inside a cluster. An issued value (Argo CD's token for Backstage) is saved on the Mac as soon as it is issued.
- **One catalog** (`platform/secret-stores/catalog.yaml`) lists every value: its scope, its source and the backend keys it is written to.
- **One backend per environment**, behind the same two stores (three since [ADR 0027](0027-shared-secrets-store.md)) (`platform-secrets`, `service-secrets`):
  - `local`: OpenBao;
  - `staging`: **GCP Secret Manager**, read through Workload Identity;
  - `prod`: AWS Secrets Manager, when `prod` is planned.
  - `staging` has no OpenBao, no KMS key and no auto-unseal.
- **Keys use `_` between their parts on every backend** (plan D16, proposed by Claude and approved by Juank's merge of this ADR) (`platform_litellm_postgres`), because Secret Manager IDs cannot hold `/`. The `ExternalSecret`s are the same files in every environment.
- **Isolation as in ADR 0006** (plan D17, proposed by Claude and approved by Juank's merge of this ADR):
  - On Secret Manager, each secret is bound to one principal: ESO's ServiceAccount for `platform_*` (since [ADR 0029](0029-operators-identities.md), a dedicated reader no pod runs as), and the service's own `default` ServiceAccount for `services_<ns>_*`.
  - `services_shared_*` is readable by the ServiceAccounts of this one cluster (since [ADR 0027](0027-shared-secrets-store.md), only by a dedicated reader no pod runs as), and only catalog entries marked `clusterWide` may go there.
  - No project-wide role. The bindings, not the stores, are the boundary: any pod running as a bound ServiceAccount can call Secret Manager directly, so untrusted workloads keep egress to the metadata server blocked.
  - The `staging` project hosts exactly one cluster, because a binding to a Kubernetes ServiceAccount holds in every cluster of the project.
- **An encrypted backup of `~/.kruzer/`** (`age`, with a passphrase) with a tested restore, because the Mac becomes a single point of failure for every secret.

## Consequences

- A cluster or a backend can be lost or replaced at no cost: `make up` reloads it from the Mac. Moving to another cloud's secret manager is a new loader, not a migration of values.
- **The Mac and its backup matter more.** Losing both loses every generated value. Most values can be issued again by their providers, at the cost of rotating them.
- `staging` loses one stateful component and its unseal story: no plugin, no KMS key, no `secrets-resync` CronJob. A Spot reclaim no longer touches secrets.
- The spec's out-of-scope line "cloud-managed secret managers" is amended: a cloud secret manager holds only copies, so it does not tie the platform to the cloud. Databases, object storage and caches still follow the portability rule (state only in CloudNativePG Postgres or S3-compatible storage).
- The local OpenBao changes too: flat keys, and values loaded from the Mac instead of generated in place.
- Values on `staging` are its own. The generated ones are generated fresh for `staging`, never copied from `local`.
