# 0014. Observability: OpenTelemetry, a full stack locally, a central stack on AWS, Loki for logs

- **Status**: Accepted (location open since [0022](0022-environments-local-staging-prod.md): where the central stack runs is decided when `prod` exists)
- **Date**: Architecture; topology on 2026-12-01
- **Current state**: [`docs/architecture.md`, "Observability topology"](../architecture.md#observability-topology)

## Context

Metrics, logs and traces of the platform, services and agents must be correlated and survive a cluster failure.

## Options considered

- A full stack per cluster
- **A central stack on AWS fed by light collectors**
- A SaaS backend

## Decision

OpenTelemetry as the instrumentation standard. `local` keeps a full stack (Prometheus, Grafana; Loki and Tempo from phase 3). On AWS, one central stack (Grafana with Mimir, Loki, Tempo) shared by `staging` and `prod`. Logs in Loki.

## Update (2026-12-15, ADR 0022): open

The location of the central stack ("on AWS", shared by `staging` and `prod`) is open again: `staging` runs on GKE ([ADR 0022](0022-environments-local-staging-prod.md)). It is decided when `prod` exists; until then `staging` keeps its own full stack, like `local`.

## Consequences

One place to look and alert; cheaper than a stack per environment. Access per environment through Grafana permissions (phase 4).
