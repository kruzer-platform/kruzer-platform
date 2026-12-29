# Configuration

## How it is built: two layers

```
infra (changes per environment)         platform (the same in every environment)
make infra-up ENV=local                 make platform-up ENV=local
  infra/rke2-local/  → VM + RKE2           bootstrap/  → deploy key, Argo CD, root app
  infra/gke/         → Terraform + GKE     Argo CD     → apps/ + platform/* from Git
  infra/eks/ (future, Terraform)
            │                                         ▲
            └── contract: ~/.kruzer/<env>/kubeconfig ─┘
                          ~/.kruzer/<env>/cluster.yaml   (domain, ingressIP; on gke also tls, publicIP, gcp, backup)
```

- **Infra** creates the cluster and writes the contract. What is specific to a provider lives in its folder: RKE2 and Multipass in `infra/rke2-local/`, Google Cloud in `infra/gke/` and the overlay of the environment that uses it (`make lint` enforces it).
- **Platform** only reads the contract. It installs Argo CD once and applies the **root app** (`apps/`, app of apps). From there Argo CD deploys each component from Git, including itself.

Full design and decisions: [`specs/phase-0/plan.md`](../specs/phase-0/plan.md), and the [GKE migration plan](../specs/gke-migration/plan.md) for `staging`.

### Repo structure

```
Makefile                 entry point: make help
infra/rke2-local/        infra layer of local (cloud-init, up.sh, down.sh)
infra/gke/               infra layer of staging (Terraform, up.sh, down.sh, sleep.sh, wake.sh)
bootstrap/               platform layer: bootstrap.sh and the root app
apps/                    app of apps chart: one Argo CD Application per component
platform/<component>/    common values and own manifests of each component
clusters/<env>/          the only thing that changes per environment:
  infra.yaml             the provider and its settings (VM or node pools, versions)
  values.yaml            repo, chart versions, enabled components
  overrides/             environment values per component
scripts/                 lint, render, verify, wait-apps, openbao-init
docs/                    this documentation
specs/                   spec, plan and tasks of each phase
```

### Components

| Component | What for | Version |
|---|---|---|
| RKE2 + Cilium | Single-node Kubernetes in a local VM (Multipass) | RKE2 `v1.36.6+rke2r2` |
| Argo CD | GitOps: applies this repo and manages itself | chart `10.20.2` (v3.6.3) |
| Traefik | Ingress (the same in every environment) | chart `42.4.3` |
| local-path-provisioner | Volumes on the node's disk (local only) | `v0.0.37` |
| OpenBao | Secrets backend (`local` only; `staging` uses GCP Secret Manager, `prod` will use AWS Secrets Manager) | chart `0.30.8` (v2.7.3) |
| External Secrets Operator | Brings the backend's secrets into Kubernetes Secrets | chart `2.15.0` |
| kube-prometheus-stack | Prometheus, Grafana and Alertmanager | chart `94.3.0` |

This table is a summary of `local`. The source of truth, with every component, is each environment's `values.yaml`: [`clusters/local/`](../clusters/local/), [`clusters/staging/`](../clusters/staging/). `staging` also runs cert-manager, external-dns, Tailscale's operator and the backup plugin, and has no OpenBao or local-path-provisioner.

### Sync order (sync waves)

| Wave | Apps |
|---|---|
| -3 | `argocd`, `traefik`, `local-path` |
| -2 | `openbao` (stays `Progressing` until the unseal, which `make up` does) |
| -1 | `external-secrets` |
| 0 | `secret-stores` (`ClusterSecretStore` `platform-secrets`) |
| 1 | `monitoring`, `secrets-demo` |

## Changing something

The paths below are `local`'s; for `staging`, the same files are under `clusters/staging/`.

Every change to the cluster goes through Git: **commit and push to `main`**, and Argo CD applies it on its own in 2-3 minutes. No `kubectl apply` by hand: self-heal reverts it.

| I want to change | Where |
|---|---|
| VM resources, RKE2 version, CNI | `clusters/local/infra.yaml` (requires `make down && make up`) |
| A chart version, enabling or disabling a component | `clusters/local/values.yaml` |
| A component's values (every environment) | `platform/<component>/values.yaml` |
| A component's values only locally | `clusters/local/overrides/<component>.yaml` |
| GitHub organization (repo owner) | `clusters/local/values.yaml` → `github.owner` (the only place it is written; repo URLs and image names are derived from it) |
| Name or branch of the repo Argo CD follows | `clusters/local/values.yaml` → `repo` |
| Image registry | `clusters/local/values.yaml` → `registry` |

For a one-off test, the infra variables can be overridden when creating the VM (for example, `make up VM_MEMORY=8G`).

### Validate before committing

- `make lint`:
  - validates the YAML and the scripts (shellcheck);
  - requires pinned versions, including the images the charts bring;
  - renders what Argo CD would apply and validates it with kubeconform;
  - checks that the platform layer has nothing RKE2-specific;
  - checks that code and config never write the GitHub owner (it comes from `github.owner`).
- `make scan`: gitleaks over the whole history and the working tree.
- The pre-commit hook (`make hooks`) runs gitleaks on what is about to be committed.

## Adding an environment (for example, EKS)

`staging` was added this way (`infra/gke/`, `clusters/staging/`). `apps/`, `bootstrap/` and `platform/` change only if the environment brings a new component or a new key in the contract, as `staging` did:

1. `infra/eks/`: a provider (Terraform) that creates the cluster and writes the same contract (`~/.kruzer/prod/kubeconfig` and `cluster.yaml`).
2. `clusters/prod/infra.yaml` with `provider: eks`.
3. `clusters/prod/values.yaml`: `secretStores.backend: aws-secrets-manager`, `openbao` and `localPath` disabled.
4. `clusters/prod/overrides/`: Traefik behind an NLB, EBS StorageClass, persistence, replicas.

What changes and what does not when moving to EKS: [`specs/phase-0/plan.md`](../specs/phase-0/plan.md) §10.
