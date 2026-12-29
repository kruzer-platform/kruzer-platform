# Secrets

Values **never** go through Git or a chat. Services only read normal Kubernetes `Secret`s; they do not talk to the backend. Decisions: [ADR 0006](decisions/0006-secrets-eso-neutral-stores.md) and [ADR 0024](decisions/0024-secrets-source-on-the-mac-backend-per-environment.md).

## The model: the Mac is the source of truth

Every secret of every environment lives **on the Mac**, one file per value (mode `600`, folders `700`, no trailing newline). Clusters only hold copies, loaded from the Mac. Losing a cluster loses nothing.

| Folder | Holds |
|---|---|
| `~/.kruzer/shared/secrets/<name>` | Values that are the same in every environment (`scope: shared`): the Anthropic key, the GitHub Apps' keys, the GHCR token, Slack |
| `~/.kruzer/<env>/secrets/<name>` | One environment's values (`scope: env`): every generated value, the OAuth App's secret (one OAuth App per environment), and values only one environment uses |

[`platform/secret-stores/catalog.yaml`](../platform/secret-stores/catalog.yaml) lists every value: its name, scope, the environments that use it, where it comes from and the backend keys it is written to. Scripts read it as data; `make lint` checks it.

- **Generated values** (database passwords, MCP tokens, LiteLLM keys, Grafana's password, the demo message) are created on the Mac by `make up` (`scripts/secrets-generate.sh`), once: it never replaces an existing value.
- **Provided values** (they come from GitHub, Anthropic, Slack, Cloudflare, Tailscale or smee.io) are loaded by hand with `make secret-load`.
- **Issued values** (Argo CD's token for the portal) are issued by a component in the cluster; the script that obtains it saves it on the Mac before loading it. A new cluster issues a new one.

`make up`, `make secret-load` and every secrets script refuse a secrets file or folder that others can read, and warn when a secrets file changed after the last [backup](operations.md#backup-of-kruzer).

## Flow

```
the Mac                backend                      ClusterSecretStore      ExternalSecret          Secret
~/.kruzer/…/secrets → (OpenBao on local,       →   platform-secrets   →   (in Git, keys      →   (Kubernetes)
 make up,              GCP Secret Manager on        service-secrets         only)
 make secret-load      staging, AWS later)          shared-secrets
```

| Environment | Backend | ESO authenticates with |
|---|---|---|
| `local` | OpenBao, in the cluster | Kubernetes auth (one role per store) |
| `staging` | GCP Secret Manager | Workload Identity, no static key (one IAM binding per secret) |
| `prod` | AWS Secrets Manager, planned | IRSA or Pod Identity |

- There are three `ClusterSecretStore`s on the environment's backend. No `ExternalSecret` names the backend, and the keys are the same everywhere: an `ExternalSecret` is the same file in every environment.

  | Store | Usable from | Reads |
  |---|---|---|
  | **`platform-secrets`** | namespaces **without** the `kruzer.io/service` label (the platform) | `platform_*` |
  | **`service-secrets`** | namespaces **with** the `kruzer.io/service` label (the services) | `services_<its namespace>_*` |
  | **`shared-secrets`** ([ADR 0027](decisions/0027-shared-secrets-store.md)) | the same namespaces as `service-secrets` | `services_shared_*`, nothing else |

- **A service can never read a platform secret, nor another service's.** The store's namespace condition stops it in the cluster, and the backend enforces it again: on OpenBao each store logs in with its own role, whose policy only covers its own keys ([`platform/openbao/policies/`](../platform/openbao/policies/)); on Secret Manager each secret has one binding, for `external-secrets/platform-secrets-reader` (`platform_*`), for the service namespace's `default` ServiceAccount (`services_<ns>_*`), or for `external-secrets/shared-secrets-reader` (`services_shared_*`). `make verify` checks it with a throwaway service namespace, and on `staging` it checks every secret's binding (`infra/gke/verify.sh`).
- **A service brings no store of its own** ([ADR 0029](decisions/0029-operators-identities.md)): a `SecretStore` without credentials reads as ESO itself, so a service's repo and namespace only have `ExternalSecret`s, through `service-secrets` or `shared-secrets`. On `staging` ESO's own account reads nothing anyway.
- **No pod can read a platform or a shared secret from the backend on `staging`.** `platform-secrets` and `shared-secrets` read as `platform-secrets-reader` and `shared-secrets-reader`, identities no pod runs as; ESO requests their tokens. On `local` (frozen, [ADR 0026](decisions/0026-local-frozen-staging-first.md)) `shared-secrets` logs in like `service-secrets`, whose OpenBao policy also covers `services_shared_*`.

## Key convention

Keys have `_` between their parts, on every backend (GCP Secret Manager allows no `/`; Kubernetes names never contain `_`, so it is unambiguous):

| For | Key in the backend |
|---|---|
| Platform components | `platform_<namespace>_<name>` (through `platform-secrets`) |
| Services | `services_<service>_<name>` (through `service-secrets`) |
| Every service namespace | `services_shared_<name>` (through `shared-secrets`; `make lint` checks it): only catalog entries marked `clusterWide: true` (today the GHCR pull token) |

Each key holds a JSON object: one field per value (`property` in the `ExternalSecret`), plus fixed fields that are not secret (a database `username`).

## Using a secret from a component

1. Add the value to the catalog (a PR): its name, scope, environments, source and the key and field it goes to.
2. Add an `ExternalSecret` in Git that references the store and the key. `make lint` fails if a key or field is not in the catalog. Working example: [`platform/secrets-demo/external-secret.yaml`](../platform/secrets-demo/external-secret.yaml).

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: example
  namespace: kruzer-demo
spec:
  refreshInterval: 1m
  secretStoreRef:
    kind: ClusterSecretStore
    name: platform-secrets
  target:
    name: example
  data:
    - secretKey: message
      remoteRef:
        key: platform_demo_example
        property: message
```

3. On `staging`, `make infra-up ENV=staging` creates the Secret Manager secret and its binding; `make up` (or `make secret-load`) writes the value. Do it before merging the service that uses it: Argo CD never writes values, and the service would not deploy (lesson [0062](lessons/0062-new-catalog-value-needs-make-up.md)).

## Loading or changing a value

```sh
make secret-load ENV=<env> NAME=<name> [FILE=<path>]
```

- For a **provided** value, the new value comes from `FILE`, from a hidden prompt, or from stdin. It is saved on the Mac first (in `shared/` or `<env>/` by the catalog's scope), then written to every key that holds it. It is never printed.
- For a **generated** or **issued** value it takes no input: it loads the Mac's file again (to bring a backend back to the Mac's value).
- On `staging` the loader compares by hash and adds a Secret Manager version only when the value changed, keeps one active version per secret, and resyncs the `ExternalSecret`s that read it.

To rotate a generated value: delete its file on the Mac, run `make up ENV=<env>`. Grafana only reads the admin password on its first start; after changing it, restart the Grafana pod. The agent runtime reads `runtime-api-token` only when it starts: after changing it, restart its Deployment, or the old token keeps working.

## Provided values

How to create them: [Getting started](getting-started.md#one-time-github-setup-from-phase-1) and [Agents setup](agents/setup.md). The full list, with the keys each one goes to, is the catalog.

| Name | Scope | Environments | What it is |
|---|---|---|---|
| `github-app-key` | shared | local, staging | Private key of the GitHub App |
| `ghcr-pull-token` | shared | local, staging | Classic token with only `read:packages`, to pull images from GHCR. Two keys, one per store: every namespace labelled `kruzer.io/registry-pull=true` gets it as the `ghcr-pull` Secret |
| `anthropic-api-key` | shared | local, staging | Anthropic API key with prepaid credit. Only LiteLLM reads it; agents get LiteLLM virtual keys, never this one |
| `slack-bot-token`, `slack-app-token` | shared | local, staging | Tokens of the Slack app "Kruzer" (bot, and app-level for Socket Mode). When two environments run the runtime at once, each gets its own Slack app and these move to the per-environment folders |
| `agents-webhook-secret` | shared | local, staging | Secret to verify the `kruzer-agents` App's webhook signatures |
| `agents-app-key` | shared | local, staging | Private key of the `kruzer-agents` App; only the runtime reads it, and it never reaches an agent's sandbox |
| `github-oauth-client-secret` | env | local, staging | Client secret of the environment's OAuth App (portal sign-in) |
| `smee-url` | env | local | smee.io channel that relays the `kruzer-agents` App's webhooks to the runtime (a capability URL) |
| `cloudflare-api-token` | env | staging | Cloudflare token with DNS edit on the zone (cert-manager, external-dns) |
| `tailscale-oauth-client-id`, `tailscale-oauth-client-secret` | env | staging | OAuth client of the Tailscale operator |

## OpenBao on `local`

`make up` initializes and unseals OpenBao (Shamir, one key; `make unseal` after a VM restart) and loads every key from the Mac. To look at it: `http://bao.<IP>.nip.io/ui/`, with the root token that `make openbao-token` copies. Change values through `make secret-load`, not in OpenBao: the Mac is the source of truth, and the next `make up` puts the Mac's value back.

## Rules

- Agents can ask for a secret to exist, but never see or load its value.
- If a secret leaks: rotate it immediately. Removing it from the history is not enough.

Full rules in [`CLAUDE.md`](../CLAUDE.md).
