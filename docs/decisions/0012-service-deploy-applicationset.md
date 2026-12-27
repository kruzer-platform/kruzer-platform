# 0012. Service deployment: an ApplicationSet by topic, manifests in the service repo

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Services across environments"](../architecture.md#services-across-environments)

## Context

Services created from templates must be deployed without editing `kruzer-platform` for each one.

## Options considered

- One Application per service in `kruzer-platform`
- **An ApplicationSet with the SCM Provider generator**

## Decision

Each cluster has an ApplicationSet over the org's repos with the `kruzer-service` topic. Manifests live in the service repo (`deploy/base` + `deploy/overlays/<env>`); a cluster deploys a service only if its overlay exists. The service's CI builds `:<sha>` and bumps the tag in the `local` overlay. Promotion to `prod` is a PR that sets an already-running SHA.

## Consequences

Creating a service needs no platform PR. The same image is promoted, never rebuilt.

Since 2026-12-24 a second ApplicationSet over the same repos creates one AppProject per service (GKE plan §10, D21): still no platform PR per service, at the cost of twice the GitHub API calls and up to one more pass (300 s since 2026-12-27, 120 s before) before a new service is deployed.
