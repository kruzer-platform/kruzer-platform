# 0030. Postgres backups: the Barman Cloud plugin, one path per cluster

- **Status**: Accepted
- **Date**: 2026-12-28
- **Applies**: [0029](0029-operators-identities.md) to one more operator; adds `backup` to the contract of [0001](0001-two-layers-with-a-contract.md)
- **Current state**: [architecture](../architecture.md), "Backups of the databases"; [`docs/operations/postgres-backups.md`](../operations/postgres-backups.md)

## Context

The GKE migration wants CloudNativePG's backups in a bucket from the first day, with a tested restore (spec, criterion 8). The bucket and the databases' rights on it through Workload Identity were already there: each database writes only under its namespace's prefix. CloudNativePG deprecates its own backup code for the Barman Cloud plugin. Three things were open:

- **The bucket outlives the cluster** (`make down` keeps it). Barman refuses to archive into a path that already has another database's WAL, and WAL that is not archived stays on the volume until it is full.
- **The plugin is one more operator with its own identity.** Upstream's rights read, create and delete every Secret of the cluster. Worse, the Role it writes for each database names the Secrets of its `ObjectStore`: with Workload Identity there are none, and an empty list of names means all of them (lesson [0054](../lessons/0054-empty-resource-names-mean-all.md)). LiteLLM's database would read the Anthropic key, and the portal's the GitHub App's.
- **The databases had no way out** (GKE plan, T5h).

## Options considered

For the path:

- Delete the old backups with the cluster: it removes them when they are needed most.
- `cnpg.io/skipEmptyWalArchiveCheck`: two databases' WAL mixed in one path, and neither can be trusted.
- A name in Git changed by hand on every rebuild: easy to forget.
- **The cluster's own ID, from the infra contract.**

For the plugin's rights:

- Trust it as it comes.
- A static key in a Secret, so the list of names is not empty: what Workload Identity avoids.
- **Take the rights away, and the rule out of the Role.**

## Decision

Approved by Juank on 2026-12-28.

- **The plugin** (`platform/cnpg-barman-plugin`, on where there is object storage: `staging`) is upstream's manifest, kept here to cut its rights: none on Secrets, and of an `ObjectStore` it changes only the status and the finalizers. A `MutatingAdmissionPolicy` takes the rule on unnamed Secrets out of the Roles it writes. If the policy is missing, Kubernetes refuses the Role, because nobody grants what they do not hold.
- **Each cluster archives under its own ID**: `<destination>/<namespace>/<database>-<cluster ID>`. The infra layer writes the bucket and the ID in the contract (`backup.destination`, `backup.clusterId`). A database created again in the same cluster gets a `backupGeneration` in `clusters/<env>/values.yaml`.
- **Daily base backup and continuous WAL, kept 7 days.** The path of a cluster that is gone is cleaned by the bucket's own rule, at 30 days.
- **Only the databases' pods** reach the bucket's host and the metadata server.
- **Services have no `ObjectStore`**: refused in their AppProjects and by admission, until one needs backups.
- **Waves**: the plugin in wave 2 (after cert-manager), LiteLLM and the portal in 3, the agents and the services in 4.
- `make verify` reads the age of the last backup **in the bucket**, that each database archives a WAL segment closed at that moment, what the plugin and the databases may read, and who may use the bucket.

## Consequences

- A rebuild needs no manual step for backups. The new cluster starts empty: restoring is a decision, with its own procedure.
- **What stays open**: the plugin changes the databases' pods (it adds its container), so it is trusted as much as the CloudNativePG operator. It has no way out of the cluster but the API server.
- The bucket's host serves every bucket of Google: a compromised database, or a changed `destinationPath`, could send the data to any bucket that accepts its identity. The network policy cannot tell them apart, so all of `platform/litellm` and the `apps/` templates of LiteLLM, the portal and the plugin are high risk now, as the portal's resources already were: a change there waits for Juank.
- An environment asleep for more than 30 days loses its backups by the bucket's rule; its volumes stay.
- Another provider changes `credentials` and `egress` in `clusters/<env>/values.yaml`, and its infra layer writes `backup` in the contract. With static keys the Secret is named in the Role, and the plugin needs a right to read it.
- Upgrading the plugin means comparing upstream's new manifest with the templates.
