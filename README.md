# kruzer-platform

Declarative definition of the **Kruzer** platform (AI software factory). This repo creates the cluster, installs Argo CD and, from there, **Argo CD deploys everything else from Git** (GitOps).

[![The planned cycle of Kruzer in seven stages: Intake, Triage, Plan, Build, Review, Deploy and Observe, which opens new tasks in Intake. Review can send a change back to Build. A person can step in at Triage, Plan, Review and Deploy, depending on risk.](docs/assets/loop.gif)](https://kruzer.app)

*Where Kruzer is going: the vision of the full cycle, explained at [kruzer.app](https://kruzer.app). Not all of it exists yet: [`docs/architecture.md`](docs/architecture.md#phase-status) says what does today.*

## Environments

- **`staging`** (GKE): the environment in use. Every command takes `ENV=staging`.
- **`local`** (RKE2 in a VM on the Mac): frozen, and its VM was deleted on 2026-12-28 ([ADR 0026](docs/decisions/0026-local-frozen-staging-first.md)). **It is still the default of `make`**, so do not leave out `ENV`: `make up` alone would create that VM again.

## Requirements

```sh
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck age
gh auth login
```

For `staging`, also `brew install --cask gcloud-cli`, `gcloud components install gke-gcloud-auth-plugin` (if `make` says it is missing, its folder is not in your `PATH`: add `export PATH="$(gcloud info --format='value(installation.sdk_root)')/bin:$PATH"` to `~/.zshrc`) and `brew install hashicorp/tap/terraform` (the version in `infra/gke/*/versions.tf`). For `local`, a Mac with Apple Silicon and 16 GB of RAM or more, and `brew install --cask multipass`. `make check-tools ENV=<env>` lists what an environment needs (`infra/<provider>/tools`).

Details in [Getting started](docs/getting-started.md).

## Quick start

```sh
make hooks                  # once per clone: gitleaks as a pre-commit hook
make up ENV=staging         # creates or updates everything (idempotent)
make verify ENV=staging     # acceptance checks (✔/✘)
make urls ENV=staging       # URLs of the UIs (they answer only on the tailnet)
make sleep ENV=staging      # no nodes; the data stays. make wake brings them back
make down ENV=staging       # destroys the cluster and its volumes
```

`make help` lists every command.

## Documentation

| Document | What for |
|---|---|
| [Getting started](docs/getting-started.md) | Which environment to use, requirements and how to check that everything works |
| [Operations](docs/operations.md) | Commands, URLs and credentials, sleep and wake, local sensitive material |
| [Configuration](docs/configuration.md) | How it is built (two layers), where to change each thing, how to add an environment |
| [Secrets](docs/secrets.md) | From the Mac to the backend to a Kubernetes Secret, naming convention |
| [Troubleshooting](docs/troubleshooting.md) | Known problems and their fix |
| [Architecture](docs/architecture.md) | Kruzer's vision and decision record |
| [Phases](specs/) | `spec.md`, `plan.md` and `tasks.md` of each phase |

## Rules

The working and security rules are in [`CLAUDE.md`](CLAUDE.md) and apply to people and agents. The essentials: every change to the cluster goes through Git, and no secret value is written in files, commits or messages.

## License

No license is granted yet: all rights reserved. The code is public for reference.
