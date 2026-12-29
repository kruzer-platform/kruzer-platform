# kruzer-platform

Declarative definition of the **Kruzer** platform (AI software factory). This repo creates the cluster, installs Argo CD and, from there, **Argo CD deploys everything else from Git** (GitOps).

## How it is built

- **Two layers with a contract**: the infra layer creates the cluster (GKE for `staging`, the environment in use; RKE2 in a VM on the Mac for `local`, frozen; EKS later for `prod`) and hands over a kubeconfig and the cluster's data; the platform layer only reads that contract and bootstraps Argo CD.
- **App of apps**: one Argo CD Application per component, each with its common values (`platform/<component>/`) and its per-environment overrides (`clusters/<env>/`).
- **Secrets** never go through Git: the Mac holds the source of truth, each environment's backend a copy (GCP Secret Manager on `staging`, OpenBao on `local`), and External Secrets brings them into Kubernetes.

## Documentation

| Page | What for |
|---|---|
| [Getting started](getting-started.md) | Which environment to use, requirements, the one-time GitHub setup |
| [Operations](operations.md) | Commands, URLs and credentials, sleep and wake, local sensitive material |
| [Configuration](configuration.md) | How it is built, where to change each thing, how to add an environment |
| [Secrets](secrets.md) | The three secret stores, path convention, values loaded by hand |
| [Troubleshooting](troubleshooting.md) | Known problems and their fix |
| [Architecture](architecture.md) | Kruzer's vision and decision record |

Phase specs, plans and tasks live in the repo, under `specs/`.
