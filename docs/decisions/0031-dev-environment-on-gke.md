# 0031. The dev environment runs on GKE, created with Terraform

- **Status**: Accepted
- **Date**: 2026-12-28 (decided between 2026-12-15 and 2026-12-22, GKE plan D1–D4, D11 and D13; built in T2–T7)
- **Extends**: [0001](0001-two-layers-with-a-contract.md): the RKE2 VM on the Mac is no longer the only host. The environment itself is in [0022](0022-environments-local-staging-prod.md)
- **Current state**: [architecture](../architecture.md), "Decisions made" and "Environments"; [GKE migration plan](../../specs/gke-migration/plan.md)

## Context

The platform ran on RKE2 in a VM on the Mac (6 vCPUs, 9.7 GiB). Measured on 2026-12-11:

- At rest it used 5.6–6.3 GiB, and the rest of phase 2 needs about 9.6.
- The guest asked for ~1.1 cores, but qemu burned ~3 of the host's, and CPU pressure stayed at 15%.
- etcd's slow requests took 230–280 ms (100 expected). The control plane lost its leases and restarted in a loop: in 35 h, 103 restarts of the snapshot controller, 78 of CloudNativePG, 63 of Cilium's operator and 57 of the controller manager. None was for lack of memory.

More memory for the VM does not fix the CPU, and less load does not leave room for phase 2.

## Options considered

For the host:

- Stay on the Mac with a lighter profile: only a mitigation.
- **GKE Standard, one zonal cluster on Spot nodes**: Google runs the control plane, and its free tier covers the fee of one zonal cluster.

For the infra layer's tool:

- OpenTofu: open source (MPL 2.0), the plan's first choice.
- **Terraform.**

For the CNI: GKE's Dataplane V2, or **our own Cilium** ([0003](0003-cilium-cni.md), update of 2026-12-28).

## Decision

- **`staging` is a zonal GKE Standard cluster** in `us-west4`, the cheapest region for E2 Spot, with one `e2-standard-4` and one `e2-standard-2`, both Spot and amd64. Two nodes, so a reclaim does not take everything.
- **Its API answers only on GKE's DNS-based endpoint**, where IAM decides who enters. The kubeconfig holds no credential.
- **The infra layer is Terraform** (`infra/gke/`), for this provider and the next ones, with the state in our own bucket and an exact `required_version`.
  - **Why**: it is the industry standard, with the most documentation, examples and modules, and it is free for our own infrastructure.
  - **The exception it needs**: since 1.6 its licence (BSL 1.1) is not open source. It only restricts products that compete with HashiCorp's. Accepted while Kruzer is not commercial: if that changes, this is reviewed. HCP Terraform is not used.
  - **The way back** is OpenTofu, which reads the same HCL and providers, as long as no Terraform-only feature is used.
- **Two modules**: the *foundation* (backup bucket, budget, Secret Manager's secrets) outlives the *cluster*. `make down` destroys only the second.
- **Portability**: a provider is only an infra layer that fulfils the contract. State lives only in CloudNativePG Postgres or S3-compatible object storage. Secrets are not state that has to move, because their source is the Mac ([0024](0024-secrets-source-on-the-mac-backend-per-environment.md)).

## Consequences

- Measured on `staging` with the whole platform and two idle sandboxes: 76% of the CPU and 46% of the memory requested. `make up` from an empty cluster takes about 20 min.
- **It costs money**: an estimated ~$43 a month asleep at night and on weekends, ~$60 always on. A budget of $70 only alerts; `make sleep` is part of using it.
- **Spot nodes go away without notice.** Seen once: every app was healthy again about 4 min later, with nobody doing anything.
- We install and upgrade Cilium ourselves, and minor versions of Kubernetes are held until a PR raises them.
- The cluster's label and its Terraform name are `kruzer-staging`, not the `kruzer-gke` of [0022](0022-environments-local-staging-prod.md).
- `local` stays in the repo, frozen; its VM was deleted on 2026-12-28 ([0026](0026-local-frozen-staging-first.md)).
- Moving to another cloud has a [runbook](../operations/cloud-migration.md) and a [data inventory](../operations/data-inventory.md). The runbook has not been used yet, and it names what is not solved for two clusters under one environment name.
