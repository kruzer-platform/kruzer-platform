# 0002. Upstream Traefik as the ingress in every environment

- **Status**: Accepted
- **Date**: Phase 0 (accepted 2026-12-01)
- **Current state**: [`docs/architecture.md`, "Decisions made"](../architecture.md#decisions-made)

## Context

RKE2 bundles an ingress controller configured with RKE2-specific resources that do not exist on EKS.

## Options considered

- RKE2's bundled ingress locally, another one on EKS
- **Upstream Traefik (official chart) everywhere**
- ingress-nginx

## Decision

RKE2's ingress is disabled (`ingress-controller: none`) and the official Traefik chart is deployed by Argo CD in every environment: hostPort locally, a LoadBalancer Service behind an NLB on EKS. Only the values change.

## Consequences

One ingress to know and test. The local environment exercises the same chart as production.
