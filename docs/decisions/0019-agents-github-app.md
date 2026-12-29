# 0019. The agents' own GitHub App

- **Status**: Accepted
- **Date**: 2026-12-10
- **Current state**: `docs/agents/setup.md` (S4, the App's permissions), phase 2 plan Q2 and §7; the App's key in OpenBao at `services/kruzer-agent-runtime/github-app`

## Context

Phase 2's agents open PRs and post reviews. Using `kruzer-platform-app` (ADR 0008) would give them `administration` on every repo, including the power to create and delete repos ([ADR 0016](0016-service-decommission.md)). Using Juank's identity would make their work indistinguishable from his. The model runs code it wrote, on input it does not control (PRs, issues, Slack), so whatever credential reaches it can be abused by a prompt injection.

## Options considered

- `kruzer-platform-app` for the agents too
- A personal access token of a bot account
- **A separate GitHub App, `kruzer-agents`, with no `administration`, whose key only the runtime holds**

## Decision

- **`kruzer-agents`**, owned by the org and installed on all its repos: `contents: write`, `pull_requests: write`, `issues: write`, `checks: read`, `statuses: read` (private repos, lesson 0032), `actions: read` (CI logs for the fix rounds), `metadata: read`. **No `administration`, no `workflows`.** Created by hand (S4 in `docs/agents/setup.md`); its permissions are checked against its own credentials.
- **Only the runtime holds the private key** (OpenBao `services/kruzer-agent-runtime/github-app`, readable only from the runtime's namespace, ADR 0006's update). For each step of a run, the runtime mints an **installation token narrowed to one repo and to that step's permissions, for one hour**: `contents: read` for the sandbox (none for a public repo), `contents` + `pull_requests: write` for the runtime's own push and PR, `pull_requests: write` to post a review. Checked in phase 2 T2 (e): a read token cannot push (403) nor read another private repo (404); a write token acts only on its repo.
- **The sandbox never holds a credential that can change anything**: the runtime pushes `agent/<run-id>` branches, opens the PRs and posts reviews as comments only, after validating what the sandbox returned. The runtime mints tokens only for `kruzer-service` repos, and refuses patches that touch `.github/workflows/`.
- The agents' commits, PRs and reviews are authored by `kruzer-agents[bot]`; each one names the agent and the run id.

## Consequences

- Agents cannot create, delete or reconfigure repos, change workflows, or merge into a service's `main` (it needs Juank's review as code owner, [ADR 0018](0018-merge-rules-by-kind-of-repo.md)).
- **Residual risk**: the App is installed on every repo, so its key, if stolen from the runtime's namespace, could open PRs anywhere and merge a green low/medium PR in a platform repo (ADR 0017's gate counts `human-approved` only from Juank, so high-risk PRs stay blocked). Mitigations: the key lives only in the runtime's namespace; tokens are narrow and short; phase 4 brings per-user identity and finer installation scopes.
- A second App to rotate and audit, set up by hand once.

## Amendment (2026-12-28, before phase 2's T10)

Decided by Juank: **the runtime mints no token for a platform component** (topic `kruzer-platform-component`), even when the repo also has `kruzer-service`, as the runtime's own does. Those repos hold the agents' limits and ask for no code owner review ([ADR 0018](0018-merge-rules-by-kind-of-repo.md)), so a write token there could also merge a green low or medium PR. It holds for every agent, review-pr included. The residual risk of a stolen App key does not change.
