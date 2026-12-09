# 0003. Cilium as the CNI

- **Status**: Accepted
- **Date**: Phase 0 (accepted 2026-12-01)
- **Current state**: [`docs/architecture.md`, "Decisions made"](../architecture.md#decisions-made)

## Context

Agents will run in pods whose network access must be limited by domain (only GitHub, the LLM gateway, the registry…).

## Options considered

- Canal/Calico (RKE2 default)
- **Cilium**
- Calico Enterprise

## Decision

Cilium locally (`rke2-cilium`) and on EKS: per-domain (FQDN) network policies natively, plus Hubble for visibility.

## Consequences

Agent isolation (phases 2 and 4) has what it needs. On a single node the operator runs 1 replica (see lesson 0013).
