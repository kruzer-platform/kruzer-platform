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

## Update (2026-12-28, GKE migration D1): our own Cilium on GKE

On `staging` we install upstream Cilium (`infra/gke/`) on a cluster **without Dataplane V2**, GKE's managed CNI, which is based on Cilium but does not take our policies:

- It supports only `CiliumClusterwideNetworkPolicy`, without `toFQDNs`. The sandboxes' policies are namespaced and limit egress by domain.
- Its own `FQDNNetworkPolicy` is an alpha API that exists only on GKE: a second set of rules to keep equal to `local`'s, in the platform layer.

With our own Cilium the same policy files work in every environment (checked in T1 on a throwaway cluster, and in T7 on `staging`). The cost: we pin and upgrade it, and the nodes start with a taint until its agent runs. It belongs to the infra layer because no pod has a network before it, so Argo CD cannot install it.

## Consequences

Agent isolation (phases 2 and 4) has what it needs. On a single node the operator runs 1 replica (see lesson 0013).
