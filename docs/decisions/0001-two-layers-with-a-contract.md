# 0001. Two layers with a contract: RKE2 locally, EKS later

- **Status**: Accepted
- **Date**: Phase 0 (accepted 2026-12-01)
- **Current state**: [`docs/architecture.md`, "Architecture decisions taken in phase 0"](../architecture.md#architecture-decisions-taken-in-phase-0)

## Context

The platform runs locally first (a VM on a Mac) and on AWS later. Whatever is built locally must move to EKS without rewriting the platform.

## Options considered

- One layer that knows each cluster type
- **Infra layer + platform layer with a file contract**
- A managed local Kubernetes (kind, k3d, Docker Desktop)

## Decision

**RKE2** in a Multipass VM locally (close to production: containerd, real CNI, ingress via hostPort), **EKS** as the production target. The **infra** layer creates the cluster and writes `~/.kruzer/<env>/kubeconfig` and `cluster.yaml` (domain, ingress IP); the **platform** layer (bootstrap + Argo CD) only reads that contract. Kubernetes version aligned with EKS (1.36), arm64 everywhere.

## Update (2026-12-15, ADR 0022)

"arm64 everywhere" no longer holds: `staging` runs on amd64 GKE nodes (E2, the cheapest that fits). `local` stays arm64, and our images stay multi-arch.

## Consequences

Adding EKS means a new infra layer plus `clusters/eks/`. A portability lint fails if anything RKE2- or Multipass-specific appears outside `infra/`. Local and EKS are still never identical (storage, identity, DNS).
