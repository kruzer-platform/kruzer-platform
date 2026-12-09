# 0005. One Argo CD per cluster (pull-based)

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "One Argo CD per cluster (pull-based)"](../architecture.md#one-argo-cd-per-cluster-pull-based)

## Context

There will be a local cluster and EKS clusters; the local one is not reachable from the cloud.

## Options considered

- **One Argo CD per cluster, pulling from Git**
- Hub-and-spoke: one Argo CD managing every cluster

## Decision

Each cluster runs its own Argo CD and follows `clusters/<env>/`. The platform is promoted per cluster through the Git ref its root app tracks (`repo.revision`).

## Consequences

No inbound access to the local cluster is needed. Hub-and-spoke is reconsidered only when `staging` and `prod` both exist on EKS.
