# Getting started

## Which environment

| Environment | Use it for | How |
|---|---|---|
| **`staging`** (GKE) | The day-to-day environment since 2026-12-28 | Every `make` command with `ENV=staging` |
| `local` (a VM on the Mac) | Frozen ([ADR 0026](decisions/0026-local-frozen-staging-first.md)), and its VM was deleted on 2026-12-28: read "Local debt" in the [GKE tasks](../specs/gke-migration/tasks.md) before creating it again | `make` without `ENV`: **`local` is still the default** |

To use `staging` from a Mac that already has `~/.kruzer/` (a new one restores it first, [Operations](operations.md#backup-of-kruzer)):

```sh
gcloud auth login && gcloud auth application-default login
make check-tools ENV=staging     # lists the tools that are missing
make up ENV=staging              # idempotent; writes the kubeconfig and the contract
make verify ENV=staging
make urls ENV=staging            # the UIs answer only on the tailnet: Tailscale must be connected
make mcp-setup ENV=staging       # Claude Code uses this environment's portal
```

`make sleep ENV=staging` stops its nodes when nobody uses it, and `make wake ENV=staging` brings them back in about 6 minutes.

**The rest of this page is about `local`.**

## Requirements

- A Mac with Apple Silicon and **16 GB of RAM or more**. The VM uses 10 GB (configurable in [`clusters/local/infra.yaml`](../clusters/local/infra.yaml)).
- SSH access to GitHub with your user, and this repo cloned over SSH.
- Tools:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck age
gh auth login          # to register the repo's deploy key
```

`make check-tools` confirms they are all there.

## Bring up the environment

```sh
make hooks
make up
```

The first time takes about 10 minutes. `make up`:

1. Creates the VM with RKE2 (infra layer).
2. Generates the read-only deploy key and registers it on GitHub.
3. Installs Argo CD and applies the root app. From there, Argo CD deploys the rest from Git.
4. Initializes and unseals OpenBao, and loads the initial secrets.
5. Waits until every app is `Synced` and `Healthy`, and shows the URLs.

Running it again changes nothing. If the VM was stopped, it starts it and unseals OpenBao.

## One-time GitHub setup (from phase 1)

The portal and Argo CD need three things in the GitHub organization (`github.owner` in [`clusters/local/values.yaml`](../clusters/local/values.yaml)). They are created once, by hand: GitHub has no API for them. Identifiers (IDs) are not secret and go in `values.yaml`; the three secret values go into OpenBao with `make secret-load`, which never prints them.

### 1. GitHub App (`kruzer-platform-app`)

Kruzer's own identity on GitHub: Backstage reads the catalog and docs and creates the service repos with it, and Argo CD reads the service repos.

1. `https://github.com/organizations/<owner>/settings/apps/new`:
   - Homepage URL: `https://github.com/<owner>`. Callback URL: empty. "Request user authorization (OAuth) during installation" and "Device Flow": off.
   - Webhook → Active: **off**.
   - Repository permissions: **Administration** read and write, **Contents** read and write, **Workflows** read and write, **Metadata** read-only (automatic), **Packages** read-only, **Commit statuses** read-only (TechDocs of private repos, lesson [0032](lessons/0032-private-repos-reveal-app-permissions.md)). Everything else, including organization and account permissions: no access.
   - Where can this GitHub App be installed: **Only on this account**.
2. On the App's page: note the **App ID**. Do not generate a client secret.
3. **Private keys → Generate a private key.** Load it with `make secret-load` (below) as soon as the environment is up, then delete the download: the loaded copy in `~/.kruzer/shared/secrets/github-app-key` is the one every environment uses.
4. **Install App** → the organization → **All repositories** (it must see the repos created later). The installation URL ends in the **installation ID**.
5. Put the App name, App ID and installation ID in `github.app` in `clusters/local/values.yaml`.

### 2. OAuth App (portal sign-in)

`https://github.com/organizations/<owner>/settings/applications/new`:
- Application name: `Kruzer Portal (local)`. Homepage URL: `https://github.com/<owner>`.
- Authorization callback URL: `http://portal.<VM-IP>.nip.io/api/auth/github/handler/frame` (`make urls` prints it). It contains the VM IP: when the VM is recreated with a new IP, `make up` says so and prints the new URL to paste ([Operations](operations.md#github-sign-in-callback-after-an-ip-change)).
- Device Flow: off.

Note the **Client ID** and put it in `github.oauthClientId` in `values.yaml`. Then **Generate a new client secret** and load it right away (next section): GitHub shows it only once.

### 3. Token to pull images (`read:packages`)

GHCR creates every image of the organization as private, so the cluster pulls with a token. `https://github.com/settings/tokens/new` (classic token): note `kruzer ghcr pull`, an expiration date, and **only** the `read:packages` scope.

### Load the secret values

With the environment up (`make up`):

```sh
make secret-load NAME=github-app-key FILE=~/Downloads/<app-name>.<date>.private-key.pem
rm ~/Downloads/<app-name>.*.private-key.pem
make secret-load NAME=github-oauth-client-secret    # paste it at the hidden prompt
make secret-load NAME=ghcr-pull-token               # paste it at the hidden prompt
```

Each value is saved on the Mac first (`~/.kruzer/shared/secrets/<name>` or `~/.kruzer/local/secrets/<name>`, mode `600`, outside the repo) and then written to the keys the [catalog](secrets.md#provided-values) lists. `make up` loads them again after `make down`, so this is done once per value. Until a value is loaded, `make up` lists the keys still missing. Then back up `~/.kruzer/` ([Operations](operations.md#backup-of-kruzer)).

## Check that everything works

```sh
make verify
```

It runs about 55 checks against the environment and ends with `verify OK`. If something shows ✘, see [Troubleshooting](troubleshooting.md).

Then:

- `make urls` shows the URLs of Argo CD, Grafana, Prometheus, Alertmanager and OpenBao.
- `make argocd-password` and `make grafana-password` copy the password to the clipboard.

More in [Operations](operations.md).

## Use kubectl

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
kubectl -n argocd get applications
```

To change something in the cluster you do not use `kubectl apply`: you change the repo. See [Configuration](configuration.md).

## Destroy the environment

```sh
make down
```

It deletes the VM and the local material of that cluster. The deploy key is kept for the next `make up`.

## Actions policy for the risk-tier gate (one time)

The `risk-tier` workflow (ADR 0017) runs on `pull_request_target`, which GitHub blocks on public repositories unless an Actions policy allows it. Without the policy its runs end in `startup_failure` ("GitHub restricts `pull_request_target` on public repositories by default").

1. https://github.com/organizations/kruzer-platform/settings → **Actions → Policies → New policy**.
2. Name `allow-risk-tier-pull-request-target`, enforcement **Active**.
3. Targets: the repositories `kruzer-platform`, `kruzer-portal` and `kruzer-agent-runtime`, workflow path `.github/workflows/risk-tier.yml`.
4. Event rules: allow `pull_request_target`. Nothing else.

No other workflow may use `pull_request_target` (`CLAUDE.md`, security rule 6).
