# 0009. GHCR with a pull secret in every namespace

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Architecture decisions taken in phase 1"](../architecture.md#architecture-decisions-taken-in-phase-1)

## Context

Tested in phase 1 (T1): GHCR creates every org package as private, and the App's token cannot pull it.

## Options considered

- Make each package public by hand
- **A `read:packages` token as `ghcr-pull` in every namespace**
- Another registry (Harbor) in the cluster

## Decision

A read-only `read:packages` token, stored twice (`platform/registry/ghcr-pull` and `services/shared/ghcr-pull`) and distributed by two `ClusterExternalSecret`s to namespaces labelled `kruzer.io/registry-pull=true`, split by platform/service.

## Consequences

One credential to rotate. Services gain no access beyond pulling. `make verify` checks the credential from both kinds of namespace.
