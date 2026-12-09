# 0006. Secrets: External Secrets with neutral stores; platform and service stores split

- **Status**: Accepted
- **Date**: Phase 0; split on 2026-12-01
- **Current state**: [`docs/architecture.md`, "Architecture decisions taken in phase 1"](../architecture.md#architecture-decisions-taken-in-phase-1)

## Context

Services must read secrets the same way locally (OpenBao) and on AWS (Secrets Manager), values must never pass through Git, and a service must never read a platform secret.

## Options considered

- Sealed Secrets in Git
- Services calling the backend directly
- **External Secrets Operator with neutral `ClusterSecretStore`s**

## Decision

ESO reads the backend and keeps normal Kubernetes Secrets up to date. Backend: OpenBao locally, AWS Secrets Manager in production, same paths in both. Two stores on the same backend with separate roles and policies: `platform-secrets` (`platform/*`, platform namespaces) and `service-secrets` (`services/*`, namespaces labelled `kruzer.io/service`). No `ExternalSecret` names the backend.

## Consequences

Migrating to AWS changes the stores, not the services. ESO's backoff after a seal needs a forced resync (lesson 0005). `make verify` tests the isolation for real (lesson 0006).
