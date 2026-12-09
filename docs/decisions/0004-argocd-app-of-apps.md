# 0004. Self-managed Argo CD, app of apps, layered values

- **Status**: Accepted
- **Date**: Phase 0 (accepted 2026-12-01)
- **Current state**: [`docs/architecture.md`, "Architecture decisions taken in phase 0"](../architecture.md#architecture-decisions-taken-in-phase-0)

## Context

Nothing may change in the cluster outside Git, and every component needs per-environment configuration.

## Options considered

- Flux
- **Argo CD with an app of apps**
- Helmfile run from CI

## Decision

The Makefile only creates the cluster and bootstraps Argo CD; from there Argo CD manages itself and one Application per component (`apps/`), each with an `enabled` toggle and sync waves. Values in layers: `platform/<component>/values.yaml` (common), `clusters/<env>/values.yaml` and `clusters/<env>/overrides/<component>.yaml`.

## Consequences

Every change goes through a PR; Argo CD polls Git (lesson 0007). Waves must follow dependencies (lesson 0011).
