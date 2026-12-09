# 0008. The kruzer-platform-app GitHub App

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Architecture decisions taken in phase 1"](../architecture.md#architecture-decisions-taken-in-phase-1)

## Context

The portal reads the catalog and creates service repos; Argo CD reads service repos. Personal tokens tie the platform to a person.

## Options considered

- Personal access tokens
- **A GitHub App owned by the org**

## Decision

`kruzer-platform-app`, installed on the org: Backstage (catalog, TechDocs, scaffolder, repo creation) and Argo CD (credentials for the service repos). Its private key lives in OpenBao. Argo CD keeps a read-only deploy key for `kruzer-platform`, because it must read it before ESO and OpenBao exist.

## Consequences

No personal token creates repos. The App cannot pull GHCR packages (lesson 0018, ADR 0009).
