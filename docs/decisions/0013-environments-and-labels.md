# 0013. Environments local → prod, and env/cluster labels

- **Status**: Superseded by [0022](0022-environments-local-staging-prod.md)
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Environments"](../architecture.md#environments)

## Context

The platform needs a path from the local VM to production without designing everything now.

## Options considered

- local, dev, staging, prod from the start
- **local now, prod next, staging only if needed**

## Decision

`local` (RKE2 VM) and `prod` (EKS); `staging` only if Kruzer becomes a product. Every signal carries `env` and `cluster`, from `clusters/<env>/values.yaml`, never hardcoded.

## Consequences

Each environment is its own cluster with its own cost; created only when needed.
