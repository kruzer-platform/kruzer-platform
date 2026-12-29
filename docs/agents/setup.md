# Agents: one-time setup

What Juank sets up by hand, once, before the phase 2 agents can run ([`specs/phase-2/plan.md`](../../specs/phase-2/plan.md) §6). Everything else is in Git and Argo CD.

**Rules for every value below**

- Load it with `make secret-load NAME=<name>` **in your own terminal** (the prompt hides what you type). Never paste a value into a chat, an issue or a file in the repo.
- `make secret-load` saves it on the Mac (`~/.kruzer/shared/secrets/<name>` or `~/.kruzer/<env>/secrets/<name>`, mode 600, outside the repo: the source of truth, [Secrets](../secrets.md)) and writes it to the environment's backend, so `make up` restores it after a rebuild.
- Identifiers that are not secret (an App ID, an installation ID, a Slack member ID) go to `clusters/local/values.yaml` through a PR: tell Claude.
- The cluster must be up (`make up`).
- Each service namespace reads only its own `services_<namespace>_*` keys, and `services_shared_*` through the `shared-secrets` store (phase 2 plan D13; flat keys since GKE plan D16; ADR 0027).

| Step | Names loaded | Backend key (the catalog lists them all) |
|---|---|---|
| S1 Anthropic | `anthropic-api-key` | `platform_litellm_anthropic` |
| S2 Slack | `slack-bot-token`, `slack-app-token` | `services_kruzer-agent-runtime_slack-bot`, `…_slack-app` |
| S3 Relay | `smee-url` | `services_kruzer-agent-runtime_smee` |
| S4 GitHub App | `agents-webhook-secret`, `agents-app-key` | `services_kruzer-agent-runtime_github-webhook`, `…_github-app` |

## S1 — Anthropic API key with prepaid credit

Agents never use a personal Claude subscription: they use an API key with its own credit and limit, and only LiteLLM ever sees it.

1. Open https://console.anthropic.com → **Settings → Workspaces → Create workspace**: `kruzer-local`.
2. **Settings → Billing → Buy credits**: a prepaid amount (for example US$20).
3. In the workspace `kruzer-local`: **Limits → Spend limit**, for example US$40 per month. This is the last line of defence against a runaway agent.
4. **API keys → Create key**: workspace `kruzer-local`, name `kruzer-litellm-local`. Copy it (it is shown once).
5. In your terminal: `make secret-load NAME=anthropic-api-key` and paste it at the hidden prompt.

## S2 — Slack workspace and the "Kruzer" app (Socket Mode)

Socket Mode means the bot connects out to Slack: the cluster needs no public URL.

1. Use your Slack workspace, or create one at https://slack.com/get-started#/createnew. Create the channel `#kruzer`.
2. https://api.slack.com/apps → **Create New App → From a manifest** → pick the workspace → paste the content of [`slack-app-manifest.yaml`](slack-app-manifest.yaml) (YAML tab) → **Create**.
3. **Install App → Install to Workspace → Allow**. Copy the **Bot User OAuth Token** (`xoxb-…`) and run `make secret-load NAME=slack-bot-token`.
4. **Basic Information → App-Level Tokens → Generate Token and Scopes**: name `socket`, scope `connections:write` → **Generate**. Copy it (`xapp-…`) and run `make secret-load NAME=slack-app-token`.
5. In `#kruzer`, type `/invite @Kruzer`.
6. Your member ID: in Slack, your profile → **⋮ (More) → Copy member ID** (`U…`). Tell Claude: it goes to `values.yaml` as the only person who can approve a service creation.

Check: the app appears in `#kruzer`'s member list.

## S3 — Webhook relay channel (smee.io)

GitHub cannot reach the local cluster. The runtime reads the GitHub App's webhooks from a smee.io channel (no inbound port) and verifies their signature.

1. Open https://smee.io/new and copy the channel URL (`https://smee.io/<random>`). Anyone with the URL can read what goes through it: treat it as a secret.
2. `make secret-load NAME=smee-url`.

## S4 — The `kruzer-agents` GitHub App

The agents' own identity: their PRs and reviews are authored by `kruzer-agents[bot]`, never by you. It has no `administration` and no `workflows` permission, and the runtime narrows each token to one repo for one hour.

1. https://github.com/organizations/kruzer-platform/settings/apps → **New GitHub App**.
2. **GitHub App name**: `kruzer-agents`. **Homepage URL**: `https://github.com/kruzer-platform`.
3. **Webhook**: Active. **Webhook URL**: the smee URL from S3. **Webhook secret**: generate one in your terminal with `openssl rand -hex 32`, paste it here, and load **the same value** with `make secret-load NAME=agents-webhook-secret`.
4. **Repository permissions**:

   | Permission | Access |
   |---|---|
   | Actions | Read-only (CI logs for the fix rounds) |
   | Checks | Read-only |
   | Commit statuses | Read-only (private repos, lesson [0032](../lessons/0032-private-repos-reveal-app-permissions.md)) |
   | Contents | Read and write |
   | Issues | Read and write (comments) |
   | Metadata | Read-only (mandatory) |
   | Pull requests | Read and write |
   | **Administration**, **Workflows** and everything else | **No access** |

   Organization and account permissions: **none**.
5. **Subscribe to events**: **Pull request**.
6. **Where can this GitHub App be installed?** **Only on this account** → **Create GitHub App**.
7. On the App's page, note the **App ID**. **Private keys → Generate a private key**: a `.pem` file is downloaded. Load it with `make secret-load NAME=agents-app-key FILE=<path to the .pem>`, then delete the downloaded file.
8. **Install App** (left menu) → `kruzer-platform` → **All repositories** → **Install**. The browser ends on the installation's page: its URL ends in the **installation ID** (`…/installations/<number>`).
9. Tell Claude the App ID and the installation ID: they go to `values.yaml`.

Check: https://github.com/organizations/kruzer-platform/settings/installations lists `kruzer-agents`; the App's **Advanced** tab shows a delivery to the smee URL after the next pull request in a service repo.

## Check everything was loaded

`make secret-load` confirms each value without showing it. To see which ones are in place, without values:

```sh
ls ~/.kruzer/shared/secrets/ ~/.kruzer/local/secrets/
```

`shared/` must list `anthropic-api-key`, `slack-bot-token`, `slack-app-token`, `agents-webhook-secret` and `agents-app-key`, and `local/` must list `smee-url`. `make verify` compares every backend key with the Mac's files by hash, never showing the values.
