# 0001. Two layers with a contract: RKE2 locally, EKS later

- **Status**: Accepted (extended by [0031](0031-dev-environment-on-gke.md): `local` is no longer the only host)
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

## Update (2026-12-22, GKE migration T3)

A second provider exists: `gke` (`infra/gke/`, Terraform plus our own Cilium), next to `rke2-local`. The contract is the same two files, with one new key in `cluster.yaml`: **`tls`**. `true` means the platform serves HTTPS with real certificates, so scripts build `https://` URLs; a missing key means `false` (`local`). On `gke` the kubeconfig points at GKE's DNS-based endpoint and holds no static credential: an exec plugin (`gke-gcloud-auth-plugin`) gets a short-lived token from `gcloud`.

**Update (2026-12-24, GKE T4)**: a second new key, **`publicIP`**: the reserved static IP of the environment's only public entrypoint (the webhooks host, GKE plan §6), written by `infra/gke/up.sh` from Terraform's `ingress_ip` output. A missing key means no public entrypoint (`local`). Bootstrap injects `tls` and `publicIP` into the root app as `cluster.tls` and `cluster.publicIP`; Traefik's public Service binds to `publicIP`, and the portal's links take their scheme from `tls`.

**Update (2026-12-28, GKE T9)**: **`backup`** (`destination`, the bucket's URL, and `clusterId`, the first 12 digits of the ID the provider gives the cluster, new each time it is created). A provider with object storage writes both; where the backup plugin is on, the root app fails to render without them ([ADR 0030](0030-postgres-backups.md)).

Provider-specific steps stay in `infra/<provider>/`, and the Makefile only dispatches: `up`, `down`, `destroy` (`gke` only, `CONFIRM=<env>`), `sleep`, `wake`, an optional `verify.sh` that `make verify` runs last, and a `tools` file that `make check-tools` adds to the common list.

## Update (2026-12-28, ADR 0031)

[ADR 0031](0031-dev-environment-on-gke.md): the dev environment runs on GKE (`staging`), and RKE2 on the Mac is no longer the only host. Every infra layer of a cloud provider uses Terraform. The rule for a new provider is the one of this ADR, now in `CLAUDE.md` too: it is only an infra layer that fulfils the contract.

## Consequences

Adding EKS means a new infra layer plus `clusters/eks/`. A portability lint fails if anything RKE2- or Multipass-specific appears outside `infra/`. Local and EKS are still never identical (storage, identity, DNS).
