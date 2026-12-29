# Phase 2 — First agents (MVP)

> **Amended on 2026-12-28** (Juank, after the GKE migration): what is left of the phase (T10–T16) is built and checked on **`staging`**. Webhooks arrive through its public load balancer, with no relay. Agents leave the platform components alone. A run whose node is lost is launched again once, and every run's transcript is kept. The changed lines are marked *(amended 2026-12-28)*; the design is in [`plan.md`](plan.md), D16–D22.

## Goal

Kruzer's first platform agents, end to end, on the platform built in phases 0 and 1:

1. **create-service**: from Slack, creates a service through the platform MCP (Backstage).
2. **create-pr**: from Slack, makes a change in a service repo and opens a PR.
3. **review-pr**: triggered when a PR is opened or updated in a service repo; comments only.

All model calls go through **LiteLLM**, and the agents' tokens, latency, errors and cost are visible in Grafana.

**Verifiable result**: a Slack message ends in an open PR with green CI; another agent reviews that PR automatically; Grafana shows what each run cost.

## Why this scope (re-plan)

The original plan split this between phase 2 (LiteLLM + one agent) and phase 3 (review agent + Temporal, Langfuse, Loki, Tempo, `kruzer-agents`). The MVP only needs the agents and basic observability, so phase 2 absorbs the review agent and **postpones the heavy infrastructure**:

- **Phase 3 (quality)**: Langfuse (traces) and evals; Loki and Tempo; Temporal when agents are chained. This is where the local capacity runs out and the cloud environment is decided.
- Phases 4 and 5 stay as they are.

Task 0 records this re-plan in `docs/architecture.md`.

## What already exists (do not rebuild)

- Cluster, Argo CD app-of-apps, OpenBao + ESO (`platform-secrets`, `service-secrets`), Prometheus + Grafana with `env`/`cluster` labels, Cilium (phase 0).
- Backstage portal with GitHub sign-in, catalog, TechDocs, the agent-ready Go template, the `services` ApplicationSet, the `kruzer-platform-app` GitHub App and the platform MCP v1 (`find_service`, `get_service_docs`, `get_deploy_status`, `list_templates`, `create_service` with dry run) (phase 1).
- Knowledge base: `docs/decisions/` (ADRs) and `docs/lessons/` in `kruzer-platform`; the "Context layer" section in `docs/architecture.md`.
- Dev workflow: `reviewer`, `verifier` and `qa` subagents; risk-tier PR approval.
- Read ADRs 0008, 0011, 0012, 0015 and 0016 and the lessons for every area you touch before planning.

## Repos involved

| Repo | What changes |
|---|---|
| `kruzer-platform` | LiteLLM (+ its Postgres), the agents' GitHub App secrets, ~~webhook relay~~ the webhook's Ingress *(amended 2026-12-28)*, Cilium policies for agent pods, Grafana dashboards, `make verify` checks, docs |
| `kruzer-portal` | `search_knowledge` MCP tool; Go template: anything the agents need (e.g. `AGENTS.md` sections) |
| `kruzer-agent-runtime` (new) | The runtime and the sandbox image. **Created from the Kruzer Go template through the portal or the MCP** (dogfooding), deployed by the `services` ApplicationSet |

## Scope

### Task 0 — Docs and re-plan
- `docs/architecture.md`: update "Plan by phases" with this re-plan; phase 1 status "Done"; remove stale "Pending" items (e.g. "Phase 0 spec.md").
- ADR 0016: the GitHub App split for **agents** happens in this phase (a separate `kruzer-agents` App, below); the split of the portal's App stays for phase 4.

### 1. LiteLLM (model gateway) — ADR 0015
- Deployed by Argo CD, with its own Postgres (CloudNativePG). Master key and provider key in OpenBao, through ESO. Pinned version.
- Model aliases so clients never name a provider model: e.g. `kruzer-default`, `kruzer-fast` (the mapping lives in LiteLLM config).
- **One virtual key per agent**, with a budget and rate limits; keys stored in OpenBao.
- A basic guardrail (e.g. masking secrets/PII in prompts) if available in the open source edition; otherwise document what is missing.
- Prometheus metrics scraped; a Grafana dashboard per agent: requests, tokens, latency, errors, cost, budget used.

### 2. Agents' GitHub identity
- A new GitHub App, **`kruzer-agents`**, owned by the org: `contents: write`, `pull_requests: write`, `issues: write` (comments), `checks: read`, `metadata: read`. **No `administration`.** It never bypasses the rulesets, so agents cannot merge.
- The runtime mints an **installation token limited to the one repo of the run**, valid 1 hour.
- The agent's commits and PRs are authored by the App, not by Juank.

### 3. `kruzer-agent-runtime`
- **API** for triggers (Slack, GitHub webhooks), authenticated.
- **Slack bot in Socket Mode** (no inbound exposure). For the MVP, one Slack app/bot ("Kruzer") that routes to the right agent; agent names in Slack stay pending.
- **Run launcher**: one Kubernetes Job per run, from the agent definition. A concurrency limit (e.g. 2 runs at a time).
- **Agent definitions** as YAML in this repo (prompt, model alias, triggers, allowed MCP tools, egress allowlist, budget key). They move to `kruzer-agents` later without changing format. *(Amended 2026-12-29: the egress allowlist is in `platform/agents` and the budget in `platform/litellm`; plan §12, T10b.)*
- **Run record** (minimal): id, agent, requester, repo, status, PR link, cost. Where it lives is an open question for the plan.
- **Notifications**: progress and result in the Slack thread (PR link, status, cost).
- **Failure handling**: if the PR's CI fails, at most 2 fix rounds, then report in the thread. *(amended 2026-12-28)* A run whose node is lost is launched again once; one that fails, or stops at a limit, is not. A run that did not finish is reported as such and opens no PR.
- **Transcripts** *(amended 2026-12-28)*: what the agent did, step by step, is kept in object storage without secrets, and expires on its own.

### 4. Sandbox image
- Headless Claude Code (pinned version), git, gh, Go toolchain, make; built in CI, pushed to GHCR.
- `ANTHROPIC_BASE_URL` → LiteLLM, with the agent's virtual key. No provider key ever reaches the pod.
- **Kruzer primer** (context layer level 1): how the platform works, conventions, security rules, "check docs/lessons", "end a fix with a lesson". Baked into the image; this is the harness v0.
- The platform MCP configured, with the static token (ADR 0011).

### 5. Isolation (every agent pod) — "Agent isolation" in the architecture
- Hardened pod: non-root, no privilege escalation, read-only root filesystem except the work dir, resource limits, **no service account token**, `ttlSecondsAfterFinished`.
- **Egress closed by default** with Cilium FQDN policies: LiteLLM, the platform MCP, GitHub (API, git, GHCR) and the Go module proxy only. Anything else declared per agent.
- gVisor, the MCP gateway and per-agent permissions from a Backstage form are **out of scope**.

### 6. The three agents
- **create-service** (Slack): resolves the request, calls `create_service` with **dry run first**, posts the plan in the thread, and creates the service only after Juank confirms in the thread. Replies with the repo, catalog and deploy links.
- **create-pr** (Slack): resolves the service with `find_service`, clones the repo, follows its `AGENTS.md`, runs its verification command, opens a PR (description: request, summary, run id, cost). If the request is ambiguous, it asks in the thread before starting.
- **review-pr** (webhook): on `pull_request` opened/synchronize in a repo with the `kruzer-service` topic, reviews the diff against the repo's `AGENTS.md`, the platform conventions and `search_knowledge`; posts inline comments with severity and a summary. *(amended 2026-12-28)* Only a PR from a branch of the same repo is reviewed, never a fork's. **Never approves, never pushes.** Uses a different model alias or prompt than create-pr.
- *(amended 2026-12-28)* **No agent works on a platform component** (topic `kruzer-platform-component`), the runtime's own repo included.
- PR content is untrusted input: nothing read from a PR, issue or Slack message can make an agent act outside its definition.

### 7. Trigger for review-pr
- *(amended 2026-12-28)* On `staging`, GitHub posts the `kruzer-agents` App's webhooks to `hooks.<domain>`, the only public host. The runtime **verifies the webhook signature**, and a loop finds what a lost webhook missed. Without a relay, `local` has only the loop. The original text:
- ~~GitHub cannot reach the local cluster. Locally, the `kruzer-agents` App's webhooks reach the runtime through a **webhook relay with no inbound port** (assumption: smee.io), and the runtime **verifies the webhook signature**. On EKS this becomes a normal ingress.~~

### 8. `search_knowledge` MCP tool (context layer level 4)
- In `kruzer-portal`'s MCP plugin: plain text search over the ADRs, lessons and TechDocs of the platform repos; returns titles, paths and matching snippets. Same interface later for the RAG.

### 9. Verification
- `make verify` grows with checks for every component (LiteLLM healthy, keys present, dashboards, runtime up, policies applied).
- **`make verify-agents`** (end to end, like `verify-e2e`): create-pr on a test service opens a PR with green CI; review-pr comments on it; cost appears in Grafana. Cleanup follows ADR 0016 (archive, never delete).
- **Capacity**: measure memory and CPU pressure with 2 concurrent runs; record it in the architecture.

## Out of scope

- Temporal, Langfuse, evals, Loki, Tempo (phase 3).
- `kruzer-agents` repo, `kruzer-harness` repo, MCP gateway, warm pool beyond the baked image.
- gVisor, Kyverno, Keycloak, per-agent permissions from a Backstage form (phase 4).
- Agents approving or merging PRs; risk classifier (phase 5).
- Observability agent, ticket-triggered agents, spec agent (later phases).
- Resuming an agent's work after a pod dies (retry from scratch).
- Cloud environment (EKS or EC2). *(amended 2026-12-28: `staging` on GKE exists since the GKE migration; EKS stays out)*

## Assumptions (confirm before approving the plan)

| Assumption | Proposed value |
|---|---|
| Model provider | Anthropic API key with prepaid credit, created by Juank, loaded with `make secret-load`. Agents never use Juank's Claude subscription |
| Models | `kruzer-default` → a Sonnet-class model (create-pr, review-pr); `kruzer-fast` → a Haiku-class model (create-service, routing) |
| Budgets | Per-agent daily budget plus a global monthly cap (initial values proposed in the plan, set by Juank) |
| Slack | A workspace owned by Juank; one Slack app "Kruzer" in Socket Mode |
| Agents' GitHub identity | New App `kruzer-agents`, no `administration` |
| review-pr trigger | ~~GitHub App webhook through smee.io locally~~ *(amended 2026-12-28)* GitHub App webhook to `hooks.<domain>` on `staging` |
| Runtime language | Go, from the Kruzer Go template |
| Concurrency | Max 2 concurrent runs |

## Acceptance criteria

1. LiteLLM is deployed by Argo CD, `Synced`/`Healthy`; the provider key exists only in the secrets backend *(amended 2026-12-28: Secret Manager on `staging`)* and its source on the Mac (gitleaks clean, not in any rendered manifest or log).
2. Each agent has its own virtual key; a test with a tiny budget shows calls blocked when exceeded.
3. Grafana shows, per agent: requests, tokens, latency, errors and cost.
4. From an agent pod: LiteLLM, GitHub, the platform MCP and the Go proxy are reachable; the Anthropic API and any other host are not. *(amended 2026-12-28)* DNS refuses any other name, and `create_service` cannot be called.
5. Agent pods run non-root, with a read-only root filesystem, no service account token and resource limits; finished Jobs are cleaned up.
6. The `kruzer-agents` App has no `administration` permission; each run's token works only on its repo; an agent cannot merge into `main`. *(amended 2026-12-28)* A run on a platform component is refused.
7. `kruzer-agent-runtime` was created from the Go template through the portal or the MCP, and is deployed by the `services` ApplicationSet.
8. Slack → create-service: dry run posted, service created only after confirmation, deployed `Synced`/`Healthy`, links in the thread.
9. Slack → create-pr on a test service: PR opened by the App, CI green, PR description with run id and cost, link in the thread.
10. An ambiguous request gets a question in the thread instead of a guess.
11. If CI fails, the agent tries at most 2 fixes and then reports in the thread.
12. review-pr comments automatically on the PR from criterion 9 (inline comments + summary); it never approves or pushes.
13. `search_knowledge "yq -i"` returns lesson 0004; a query about secrets returns ADR 0006.
14. `make verify` and `make verify-agents` pass; capacity with 2 concurrent runs is recorded.
15. Docs: architecture updated (re-plan, components, capacity); ADRs for the agents' App, the runtime design and the webhooks *(amended 2026-12-28: no relay)*; lessons for every non-obvious problem.
16. The phase 2 acceptance table is produced by the `qa` subagent; Juank checks only the 👤 items.
17. *(added 2026-12-28)* A run whose node is deleted is launched again once and ends; the transcript of a finished run is in the bucket, and a planted secret is not in it.

## Open questions for the plan

- Where the run record lives for the MVP (Job labels/annotations, a small Postgres, or LiteLLM's spend logs plus the Slack thread).
- How the runtime holds and uses the `kruzer-agents` private key (and never exposes it to the sandbox).
- Agent definition format and how the runtime turns it into a Job, a network policy and a LiteLLM key.
- Cilium FQDN policies: DNS proxy behaviour with nip.io and the Go module proxy; what lesson-worthy traps to expect.
- How the create-service confirmation in the Slack thread works (and who may confirm: only Juank).
- Prompt injection: which actions each agent can never take regardless of what it reads.
- Whether the sandbox image lives in `kruzer-agent-runtime` (planned) and how it is versioned with the runtime.
- Sync waves for LiteLLM and its Postgres; how `make up` stays idempotent with the new secrets.
- Which LiteLLM features used are open source vs enterprise-only (guardrails, per-key metrics).
