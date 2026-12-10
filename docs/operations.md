# Operations

## Commands

| Command | What it does |
|---|---|
| `make up` | Creates or starts everything: `infra-up` + `platform-up`. Idempotent. From scratch it takes ~10 min: run it as `caffeinate -i make up` so the Mac does not sleep (lesson [0033](lessons/0033-mac-sleep-during-bootstrap.md)) |
| `make down` | Destroys the environment |
| `make verify` | Acceptance checks against the running environment |
| `make verify-e2e [WITH_MCP=false] [KEEP=1]` | End to end (~10 min plus your approval): creates a service through the platform MCP, checks its merge rule (ADR 0018: the agents' App can neither push to `main` nor merge with its own approval), **prints the CI's bump PR and waits for you to approve it**, follows it to production, then undeploys and **archives** it (ADR 0016; an admin deletes archived `e2e-*` repos and images by hand) |
| `make infra-up` / `make infra-down` | Only the infra layer (VM + cluster) |
| `make platform-up` | Only the platform layer (Argo CD bootstrap, OpenBao, wait) |
| `make unseal` | Unseals OpenBao after a restart |
| `make urls` | URLs of the UIs |
| `make status` | Nodes and pods |
| `make dns-check` | Checks that `*.nip.io` resolves on this machine |
| `make lint` / `make scan` | Static validation / gitleaks (see [Configuration](configuration.md#validate-before-committing)) |
| `make secret-load NAME=<name> [FILE=<path>]` | Loads a value from GitHub into OpenBao, never printing it (see [Secrets](secrets.md#values-loaded-with-make-secret-load)) |
| `make portal-bump [SHA=<full sha>]` | Points the portal to a published image (latest from `kruzer-portal`'s `main` by default), after checking it exists in GHCR; then commit it in a PR |
| `make mcp-setup` | Registers the platform MCP in Claude Code (user scope); see [below](#use-the-platform-mcp-from-claude-code) |
| `make protect-main [REPO=<name>]` | Protects `main` of a repo of the organization with a ruleset: PR and CI required, squash merge only |
| `make hooks` | Enables the git hooks: gitleaks before each commit, no direct push to `main` |

All of them accept `ENV=<environment>` (default: `local`).

## URLs and credentials

The domain is `<VM-IP>.nip.io`, so there is no need to edit `/etc/hosts`. `make urls` shows the real URLs.

| UI | URL | User | Credential |
|---|---|---|---|
| Argo CD | `http://argocd.<IP>.nip.io/` | `admin` | `make argocd-password` |
| Grafana | `http://grafana.<IP>.nip.io/` | `admin` | `make grafana-password` |
| Prometheus | `http://prometheus.<IP>.nip.io/` | — | — |
| Alertmanager | `http://alertmanager.<IP>.nip.io/` | — | — |
| OpenBao | `http://bao.<IP>.nip.io/ui/` | token | `make openbao-token` |

The credential targets **copy to the clipboard** and never print the value. Everything is HTTP: TLS is out of scope for phase 0.

## OpenBao: unseal and restarts

OpenBao starts **sealed** every time its pod restarts (for example, when the VM or the Mac restarts). While it is sealed:

- the Kubernetes `Secret`s that already exist are still there, so what is running does not go down;
- new values cannot be read, and the `openbao` app shows `Progressing`.

To fix it: `make up` (it detects it and unseals) or just `make unseal`. After the unseal, the script asks External Secrets to resync everything right away (otherwise it could take up to ~16 minutes to retry).

## GitHub sign-in callback after an IP change

The OAuth App's callback URL contains the VM IP (`http://portal.<IP>.nip.io/api/auth/github/handler/frame`), and GitHub has no API to change it. When the VM is recreated with a new IP, `make up` prints a warning with the new URL. Paste it in the OAuth App: `https://github.com/organizations/<owner>/settings/applications` → the app → **Authorization callback URL** → Update. `make urls` always shows the current URL. This is the only manual step after the one-time setup, and only when the IP changes.

## Local sensitive material

It lives in `~/.kruzer/`, **outside the repo** and with `600` permissions. It is never printed or committed.

| File | What it is | On `make down` |
|---|---|---|
| `~/.kruzer/deploy-key` | Read-only SSH key Argo CD uses to read the repo | Kept (it stays registered on GitHub) |
| `~/.kruzer/local/kubeconfig` | Admin access to the cluster | Deleted |
| `~/.kruzer/local/cluster.yaml` | Infra → platform contract (not sensitive) | Deleted |
| `~/.kruzer/local/openbao-init.json` | OpenBao unseal key and root token | Deleted (useless without the cluster) |
| `~/.kruzer/secrets/<name>` | Values loaded with `make secret-load` (GitHub App key, OAuth client secret, GHCR token) | Kept: `make up` re-seeds them into the new OpenBao |
| `~/.kruzer/local/oauth-callback` | Last sign-in callback URL shown (not sensitive) | Kept: after a recreation, `make up` compares it with the new IP |

If `openbao-init.json` is lost while the cluster is alive, OpenBao's data becomes inaccessible: recreate with `make down && make up`.

## Use the platform MCP from Claude Code

The portal exposes the platform as MCP tools at `http://portal.<domain>/api/mcp-actions/v1`: `find_service`, `get_service_docs`, `get_deploy_status`, `list_templates` and `create_service` (a **dry run** unless you pass `dryRun: false`).

```sh
make mcp-setup          # once, and again after the VM gets a new IP
claude mcp get kruzer   # ✔ Connected
```

Then, in a **new** Claude Code session (tools are loaded when a session starts), ask for example "find the kruzer-portal service" or "what is the deploy status of kruzer-portal?".

How the token is handled (plan D8):
- The server is registered at **user scope** with a `headersHelper`, `scripts/mcp-headers.sh`. Claude Code runs it on every connection; it reads the static MCP token from the portal's Secret through your kubeconfig and prints the `Authorization` header only to Claude Code.
- The token is **never stored on disk** (`~/.claude.json` only holds the URL and the helper's path) and never shown in a terminal. Rotating it in OpenBao needs no change in Claude Code.
- If the cluster is down, the helper fails and Claude Code shows the server as failed: run `make up`.
- `make verify` checks the 5 tools, `find_service`, `get_deploy_status` and the helper.
- The token's access is limited to the catalog, TechDocs, the scaffolder and the Kruzer actions. Per-user identity (OAuth) comes with Keycloak in phase 4.

## Verification and CI

- `make verify`: about 55 checks grouped by component, including the end-to-end External Secrets flow (it writes a new value to the demo path and compares hashes, never values). The map of acceptance criteria → checks is in the header of [`scripts/verify.sh`](../scripts/verify.sh).
- CI ([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)): gitleaks over the whole history and `make lint` on every PR and push to `main`, on GitHub-hosted runners, with tools pinned by checksum.
