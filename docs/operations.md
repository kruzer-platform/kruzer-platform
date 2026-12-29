# Operations

## Commands

| Command | What it does |
|---|---|
| `make up` | Creates or starts everything: `infra-up` + `platform-up`. Idempotent. From scratch it takes ~10 min on `local` and ~20 min on `staging`: run it as `caffeinate -i make up` so the Mac does not sleep (lesson [0033](lessons/0033-mac-sleep-during-bootstrap.md)) |
| `make down` | Destroys the environment. On GKE it first deletes the load balancers and the volumes, **with their data**, which Terraform does not know; if one is left it stops before Terraform destroys anything (go back with `kubectl --kubeconfig ~/.kruzer/<env>/kubeconfig uncordon -l kubernetes.io/os=linux` and `FORCE=1 make up ENV=<env>`; deleted volumes stay deleted). A sleeping cluster needs `make wake ENV=<env>` first. `SKIP_RELEASE=1` skips that step when the cluster's API no longer answers: then look for leftover disks and forwarding rules in the project |
| `make verify` | Acceptance checks against the running environment |
| `make verify-e2e [WITH_MCP=false] [KEEP=1]` | End to end (~10 min plus your approval): creates a service through the platform MCP, checks its merge rule (ADR 0018: the agents' App can neither push to `main` nor merge with its own approval), **prints the CI's bump PR and waits for you to approve it**, follows it to production, then undeploys and **archives** it (ADR 0016; an admin deletes archived `e2e-*` repos and images by hand) |
| `make infra-up` / `make infra-down` | Only the infra layer (VM + cluster) |
| `make platform-up` | Only the platform layer (Argo CD bootstrap, OpenBao, wait) |
| `make unseal` | Unseals OpenBao after a restart |
| `make urls` | URLs of the UIs |
| `make status` | Nodes and pods |
| `make dns-check` | Checks that `*.nip.io` resolves on this machine |
| `make lint` / `make scan` | Static validation / gitleaks (see [Configuration](configuration.md#validate-before-committing)) |
| `make secret-load [ENV=<env>] NAME=<name> [FILE=<path>]` | Saves a value on the Mac and loads it into the environment's backend, never printing it (see [Secrets](secrets.md#loading-or-changing-a-value)) |
| `make home-backup FILE=<path>` | Encrypted backup of `~/.kruzer/` ([below](#backup-of-kruzer)); `make home-restore-test` and `make home-restore` check and restore it |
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

## Staging: the tailnet and the public hook host

On `staging` (GKE) every UI is reachable **only from the tailnet**: Traefik's `web` and `websecure` entrypoints sit on the Service `traefik/traefik-tailnet`, which the Tailscale operator gives a `100.x` address, and external-dns points `*.staging.<domain>` at it. HTTP redirects to HTTPS, and the certificate is a Let's Encrypt wildcard from cert-manager. The only public host is `hooks.staging.<domain>`: the load balancer on the reserved IP, port 443, from GitHub's hook ranges only, and only for an Ingress that names the `webhooks` entrypoint (GKE plan §6).

The operator needs these tags in the tailnet's access controls (Tailscale admin → Access controls; S3 of the GKE plan). Its OAuth client is created with the tag `tag:k8s-operator` and the scopes `Devices Core` and `Auth Keys` (write):

```json
"tagOwners": {
  "tag:k8s-operator": ["autogroup:admin"],
  "tag:k8s": ["tag:k8s-operator"]
}
```

The default policy lets every device of the tailnet reach every other. Replace it, so only the admins reach the cluster's proxies (Prometheus and Alertmanager have no login of their own):

```json
"grants": [
  { "src": ["autogroup:admin"], "dst": ["tag:k8s"], "ip": ["tcp:80", "tcp:443"] }
]
```

Remove the default `{"src": ["*"], "dst": ["*"], "ip": ["*"]}` grant (or the old `acls` allow-all) when you add it. That also ends every other device-to-device path in the tailnet: add a grant for any you still want. Devices you add later reach the UIs only if they belong to an admin.

The operator joins the tailnet as `<cluster>-operator` and Traefik's proxy as `<cluster>-traefik`. Deleting the operator leaves its devices in the tailnet: remove them in the admin console (Machines).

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
| `~/.kruzer/shared/secrets/<name>` | Secrets with the same value in every environment ([Secrets](secrets.md#the-model-the-mac-is-the-source-of-truth)) | Kept: the Mac is the source of truth; `make up` loads them into the new backend |
| `~/.kruzer/<env>/secrets/<name>` | That environment's secrets: generated, provided and issued | Kept, like `shared/` |
| `~/.kruzer/bin/mcp-headers.sh` | The copy of the MCP helper that Claude Code runs (not sensitive; mode `700`) | Kept: `make mcp-setup` writes it again |
| `~/.kruzer/.last-backup` | When `make home-backup` last ran (empty) | Kept |
| `~/.kruzer/local/oauth-callback` | Last sign-in callback URL shown (not sensitive) | Kept: after a recreation, `make up` compares it with the new IP |

If `openbao-init.json` is lost while the cluster is alive, OpenBao's data becomes inaccessible: recreate with `make down && make up`.

### Backup of `~/.kruzer/`

The Mac holds every secret of every environment, so losing it loses all of them (GKE plan §7, D14). Back it up after loading or generating a value (`make up` and `make secret-load` warn when a secrets file is newer than the last backup):

```sh
make home-backup FILE=/Volumes/<disk>/kruzer-$(date +%F).age        # age asks for a passphrase
make home-restore-test FILE=/Volumes/<disk>/kruzer-<date>.age       # every file identical?
```

- The archive is streamed from `tar` straight into `age` with a passphrase: no plaintext copy touches the disk. Put it outside the Mac (an external disk, or a cloud drive: it is encrypted). A backup is never overwritten: give each one a new name.
- **The passphrase**: let `age` generate it (press Enter at the prompt), and keep it in your password manager, never on the Mac.
- `make home-restore-test` decrypts into a private temporary folder, compares every file's path, mode and SHA-256 with `~/.kruzer/`, prints only the names that differ, and deletes the folder.
- To restore on a new Mac: `make home-restore FILE=<path>`. It refuses when `~/.kruzer/` exists, keeps the files' modes and checks `600`/`700` afterwards.

## Force a pass of the services' generators

Argo CD lists the organization's repos every 5 min (`requeueAfterSeconds`, `platform/services/values.yaml`). To take a service in, or out after removing its `kruzer-service` topic, without waiting:

```bash
export KUBECONFIG=~/.kruzer/<env>/kubeconfig
kubectl -n argocd annotate applicationset service-projects services argocd.applicationset.argoproj.io/refresh-
kubectl -n argocd annotate applicationset service-projects services argocd.applicationset.argoproj.io/refresh=true
```

A new service needs it twice: its Application is created only once its project exists.

## Use the platform MCP from Claude Code

The portal exposes the platform as MCP tools at `http(s)://portal.<domain>/api/mcp-actions/v1`: `find_service`, `get_service_docs`, `get_deploy_status`, `list_templates`, `search_knowledge` and `create_service` (a **dry run** unless you pass `dryRun: false`). The agents' sandboxes use a second server, `/api/mcp-actions/v1/agents`, with the same tools except `create_service`, and their network lets them reach nothing else of the portal.

```sh
make mcp-setup ENV=staging   # once per Mac; again to change environment, or when local's VM gets a new IP
claude mcp get kruzer   # ✔ Connected
```

Then, in a **new** Claude Code session (tools are loaded when a session starts), ask for example "find the kruzer-portal service" or "what is the deploy status of kruzer-portal?".

How the token is handled (plan D8):
- The server is registered at **user scope** with a `headersHelper`: a copy of `scripts/mcp-headers.sh` in `~/.kruzer/bin/`, so a branch checked out in the repo cannot change what Claude Code runs. Run `make mcp-setup` again after editing the script. Claude Code runs it on every connection; it reads the static MCP token from the portal's Secret through your kubeconfig and prints the `Authorization` header only to Claude Code.
- The token is **never stored on disk** (`~/.claude.json` only holds the URL and the helper's path) and never shown in a terminal. Rotating it in the secrets backend needs no change in Claude Code.
- If the cluster is down, the helper fails and Claude Code shows the server as failed: run `make up`, or `make wake ENV=staging` if it is asleep.
- `make verify` checks the tools, `find_service`, `get_deploy_status` and the repo's helper, not the installed copy: `claude mcp get kruzer` tests that one.
- The token's access is limited to the catalog, TechDocs, the scaffolder and the Kruzer actions. Per-user identity (OAuth) comes with Keycloak in phase 4.

## Verification and CI

- `make verify`: about 55 checks grouped by component, including the end-to-end External Secrets flow (it writes a new value to the demo path and compares hashes, never values). The map of acceptance criteria → checks is in the header of [`scripts/verify.sh`](../scripts/verify.sh).
- CI ([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)): gitleaks over the whole history and `make lint` on every PR and push to `main`, on GitHub-hosted runners, with tools pinned by checksum.
