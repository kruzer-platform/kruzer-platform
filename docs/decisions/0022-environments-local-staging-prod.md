# 0022. Environments: local, staging on GKE, prod later

- **Status**: Accepted
- **Date**: 2026-12-15
- **Supersedes**: [0013](0013-environments-and-labels.md)
- **Amended by**: [0026](0026-local-frozen-staging-first.md) (`local` frozen during the GKE migration) and [0031](0031-dev-environment-on-gke.md) (the cluster's name: `kruzer-staging`, not `kruzer-gke`)
- **Current state**: [`docs/architecture.md`, "Environments"](../architecture.md#environments)

## Context

ADR 0013 planned two environments: `local` (RKE2 on the Mac) and `prod` (EKS), with `staging` only if Kruzer became a product. In phase 2 the Mac VM ran out of room. CPU pressure was 15%, etcd requests took 230–280 ms, and every operator restarted in a loop. The rest of phase 2 needs ~9.6 of the VM's 9.7 GiB. So the platform moves to a GKE cluster ([GKE migration plan](../../specs/gke-migration/plan.md)), and that cluster needs a name.

## Options considered

- `gke`, named after the provider (the spec's first choice): the name breaks at the next cloud move.
- `dev`: survives moves, but `local` is already the dev environment, and a second one named `dev` blurs which is which.
- **`staging`**: the environment between the Mac and `prod`, as in ADR 0013's list, and it survives a cloud move.

## Decision

- **`local`**: RKE2 on the Mac (`clusters/local/`, `env=local`, `cluster=kruzer-local`). It stays the Mac's dev environment.
- **`staging`**: GKE (`clusters/staging/`, `env=staging`, `cluster=kruzer-gke`, `staging.<domain>`). The infra layer is `infra/gke/` (`provider: gke`). The environment name is independent of the provider: a move to another cloud keeps `staging` and changes the infra layer and the `cluster` label.
- **Until `local` gets a lightweight profile, `staging` is also the main dev environment.** It may run unfinished work, and it is **not a stable version**. Running there is not proof that a change is ready for `prod`.
- **`prod`**: EKS, as ADR 0013 planned, created when there is something productive to run.
- Unchanged from ADR 0013: each environment is its own cluster with its own Argo CD. Every signal carries `env` and `cluster` from `clusters/<env>/values.yaml`, never hardcoded.
- **[ADR 0014](0014-observability-otel-central.md) is open in part**: its "central stack on AWS shared by `staging` and `prod`" assumed both on AWS. It is decided when `prod` exists. Until then `staging` keeps its own full stack, like `local`.
- The nodes of `staging` are **amd64** (E2, the cheapest that fits; the migration plan's §3). "arm64 everywhere" no longer holds. Our images stay multi-arch.

## Consequences

- `staging` has two roles for a while: the dev environment and the step before `prod`. Unfinished work deployed there is expected. Using it as a release gate waits until `local` can take the dev role back.
- Services get `deploy/overlays/staging`, and the bump PR sets the same tag in `local` and `staging` (both are dev). Promotion to `prod` stays as phase 1 described it.
- A cloud move is an infra-layer change under the same environment name: `clusters/staging/` keeps its shape.
- `staging` costs money every hour it runs (~$43/month asleep at night and on weekends, in `us-west4`; GKE plan D2): sleeping it is part of using it.
