# 0010. Backstage as the portal, with Postgres through CloudNativePG

- **Status**: Accepted
- **Date**: Architecture; implemented in phase 1
- **Current state**: [`docs/architecture.md`, "Decisions made"](../architecture.md#decisions-made)

## Context

People need a UI for the catalog, templates, docs and deploys; agents need the same capabilities as tools.

## Options considered

- **Backstage**
- Port / Cortex (SaaS)
- Our own UI

## Decision

Backstage (new backend and frontend systems) as portal, catalog, scaffolder and TechDocs, deployed with the official chart by Argo CD. GitHub sign-in until Keycloak (phase 4). Its database: Postgres managed by CloudNativePG in the cluster. Portal images reach the cluster through a bump PR in `kruzer-platform`.

## Consequences

Plugins for Kubernetes, Argo CD and Grafana instead of our own code. Upgrades follow Backstage's releases. Image bumps must point to images that exist (lesson 0010).
