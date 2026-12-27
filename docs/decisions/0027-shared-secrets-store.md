# 0027. A separate store for shared secrets, read by a dedicated identity

- **Status**: Accepted
- **Date**: 2026-12-23
- **Amends**: [0024](0024-secrets-source-on-the-mac-backend-per-environment.md) (D17: `services_shared_*` readable by every ServiceAccount of the cluster); closes [0025](0025-sandbox-service-account.md)'s open point on `staging`.
- **Current state**: [`docs/secrets.md`](../secrets.md); built in GKE task T5d (2026-12-24, [plan](../../specs/gke-migration/plan.md) §7 D18 and §17)

**Amended by [0029](0029-operators-identities.md)** (2026-12-27): `platform_*` has a dedicated reader too, and ESO's own account is bound to nothing.

## Context

On `staging`, D17 binds each `services_shared_*` secret (today only the GHCR pull token) to the cluster's `principalSet`. Every ServiceAccount of the cluster can read it through the metadata server, the sandboxes' `agent-sandbox` included. Only the egress policy and the metadata-server block (GKE T7) stand in the way.

## Options considered

- **Keep the `principalSet`** and rely on the metadata-server block.
- **Bind each service namespace's `default` account.** Namespaces are created at run time, so Terraform cannot list them, and every service pod's identity would still read the shared keys.
- **A third store that reads as a dedicated ServiceAccount no pod runs as.**

## Decision

The third option, proposed by Claude and approved by Juank's merge of the GKE plan's amendment of 2026-12-23 (D18).

- A `ClusterSecretStore`, **`shared-secrets`**, used for `services_shared_*` and nothing else. On `staging` it authenticates as **`external-secrets/shared-secrets-reader`**: token not mounted, no pod runs as it, ESO requests its tokens through the store's `serviceAccountRef`.
- Each `services_shared_*` secret is bound to that reader, and to nothing else. Nothing is bound to the `principalSet`.
- Lint: `services_shared_*` is read only through `shared-secrets`, and `shared-secrets` reads only `services_shared_*`.
- `make verify` on `staging` checks the bindings (secret and project level), that no pod runs as the reader, and that the store refuses a `platform_*` key and another namespace's key.
- On `local` (frozen, [ADR 0026](0026-local-frozen-staging-first.md)), `shared-secrets` reuses `service-secrets`' OpenBao role. A dedicated role is on the "Local debt" list.

## Consequences

- On `staging`, no pod identity reads a shared secret. ESO, impersonating the reader, is the only path.
- The `principalSet` binding and the one-cluster-per-project note about it go away for shared secrets. The note still holds for the per-namespace bindings.
- The ESO service account's power is unchanged: it can already request tokens for any ServiceAccount (`serviceaccounts/token`), which `service-secrets` relies on.

Platform operators whose job is creating pods or Secrets in every namespace could act as the reader too: Argo CD, cert-manager, the Prometheus operator and, since 2026-12-26, CloudNativePG. They are trusted at that level; `make verify` names any other (`reader_extra_grants`).
