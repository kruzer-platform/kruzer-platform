# Phase 2 — Tasks

Plan: [`plan.md`](plan.md). One task at a time, or two in parallel as plan §11 says (Juank, 2026-12-28). **From T10 on, everything is built and checked on `staging`** (`ENV=staging`); before marking a task `[x]`, the `qa` subagent checks its **Verify** line against the real system (no ❌; 👤 items go to Juank). Every new check is seen failing once before it is trusted (lesson 0017): the Verify lines say how. PR numbers refer to `plan.md` §1.

**Before PR 1** (its own PR, from the merged dev workflow): `risk-tier` counts `human-approved` only from Juank's user, and the `startup_failure` of its first run is fixed. Verify: throwaway PRs — low → `risk-tier` success; high → failure; `human-approved` added by Juank → success; a new push → the label is removed; then `make protect-main` requires it in both repos.

## PR 1 — `kruzer-platform` · `phase-2/foundations`

- [x] **T0 — Re-plan in the docs** (spec, Task 0)
  - `docs/architecture.md`: "Plan by phases" with the re-plan (phase 2 absorbs the review agent; Temporal, Langfuse, Loki, Tempo and evals in phase 3, where the cloud environment is decided); phase 1 "Done"; remove the stale "Pending" items. ADR 0016: the agents' App split happens in phase 2; the portal's App split stays in phase 4.
  - Verify: `make lint` OK; `docs/architecture.md` shows phase 1 "Done", phase 2 = "First agents (MVP)" with the three agents, phase 3 = Langfuse/evals/Loki/Tempo/Temporal; ADR 0016 mentions `kruzer-agents`; no "Phase 0 spec.md" pending item.

- [x] **T1 — Setup docs, the Slack manifest and the secret names** (plan §6)
  - `docs/agents/setup.md` (S1–S4 step by step), `docs/agents/slack-app-manifest.yaml`, the new names in `PROVIDED_SECRETS` (`anthropic-api-key`, `slack-bot-token`, `slack-app-token`, `smee-url`, `agents-webhook-secret`, `agents-app-key`) with their OpenBao paths.
  - Verify: `make secret-load` accepts the six names and refuses an unknown one; `make lint` OK; the manifest is valid YAML with `socket_mode_enabled: true` and the `message.channels` event. 👤 Juank completed S1–S4 (the values exist in OpenBao: checked by path, never printed).

- [x] **T2 — Assumption checks** (plan Q9, D7, Q4, Q2, D14, §9; like phase 1's T1; needs T1 and S1–S4)
  - Throwaway checks, results in `plan.md` §12: (a) LiteLLM `-stable` without a licence: `/metrics` exposes per-key spend; a key with a tiny `max_budget` is blocked; `hide_secrets` works or is refused as Enterprise; whether any non-admin key can read spend by tag. (b) Headless Claude Code (pinned) through LiteLLM's `/v1/messages` with an alias: a `-p` run returns JSON with `result` and `total_cost_usd`, with a read-only root filesystem (records every path that needed an `emptyDir`). (c) Memory and time of **one** sandbox running the template service's `make verify` (with `-race`), to size D9 and decide A8. (d) From a pod with a draft `CiliumNetworkPolicy`: `go mod download` works with the planned FQDNs, and fails without one of them (records the real list). (e) A `kruzer-agents` token narrowed to one repo and `contents: read` cannot push and cannot read another private repo. (f) A repo ruleset on a public repo of the org with GitHub Actions as bypass actor: the CI tag bump still pushes to `main`, a direct push with another token is refused.
  - Verify: §12 has one row per check (a)–(f) with the command and its result; every ✘ has a decision (fallback taken, or plan changed with Juank's OK); A8 decided.

## PR 2 — `kruzer-platform` · `phase-2/litellm`

- [x] **T3 — LiteLLM deployed** (spec §1, ADR 0015)
  - Local chart `platform/litellm/` (Deployment with a pinned normal release, since the `-stable` track stopped in May 2026 (T2 a1), one worker, hardened, **no Ingress**; Service; config with the aliases `kruzer-default`, `kruzer-review`, `kruzer-fast`), CNPG `litellm-db`, ExternalSecrets (provider key, master key), app `litellm` in wave 2; `litellm` added to `reservedNamespaces` (D15). Master key seeded by `openbao-init.sh` if missing.
  - Verify: app `Synced`/`Healthy`; `/health/liveliness` 200 from inside the cluster and no Ingress exists; a one-token `/v1/messages` call with a test key on `kruzer-fast` answers; the provider key is in no rendered manifest, ConfigMap or pod log (`grep -c sk-ant` = 0, seen = 1 on a planted fake value first); gitleaks clean (criterion 1).

- [x] **T4 — One virtual key per agent, budgets** (spec §1, D2)
  - Per-agent keys (create-pr, review-pr, create-service) generated once and written to LiteLLM's path and the runtime's path together; a PostSync key-sync Job that creates or updates each key with its alias, budget, rate limits and allowed models; the global monthly cap; values in `platform/litellm/values.yaml`.
  - Verify: `/key/info` for each key (by alias) shows the budget and models; a test key with a tiny budget gets "budget exceeded" on the second call (criterion 2); running the sync twice changes nothing; `make verify` compares both copies of each key by hash and fails when one is altered (seen once).

- [x] **T5 — Metrics and the "Kruzer agents" dashboard** (spec §1, criterion 3)
  - ServiceMonitor (or the PostgreSQL-datasource fallback decided in T2), the dashboard ConfigMap: requests, tokens, latency, errors, spend and budget used per agent; `make verify` checks for LiteLLM.
  - Verify: after one call per test key, Prometheus (or the datasource query) returns spend > 0 labelled by agent; the dashboard is listed by Grafana's API with its panels; the new `make verify` checks fail with LiteLLM scaled to 0 and pass after (seen once). 👤 Juank looks at the dashboard.

## PR 3 — `kruzer-platform` · `phase-2/agent-sandbox-platform`

- [x] **T6 — Per-service secret scoping, rulesets by kind of repo, reserved namespaces** (plan D13, D14, D15)
  - The `service-secrets` OpenBao policy templated by namespace (`services/<namespace>/*` + `services/shared/*`), service ExternalSecrets authenticating with their namespace's ServiceAccount; `agent-runs` in `reservedNamespaces`. **Rulesets by kind** (D14): the topic `kruzer-platform-component` on kruzer-platform and kruzer-portal; `make protect-main` reads each repo's topics and applies the platform ruleset (PR + CI + `risk-tier`) or the **services ruleset** (PR + green CI + 1 code-owner review, `CODEOWNERS` `* @devjuank`, no bypass); new services get it at creation (T8, a scaffolder step with the portal's App) and `make protect-main` repairs it. Platform components deployed as services get their own AppProject `platform-components`, and their namespaces are reserved for services (Juank's decision: otherwise a service could deploy an ExternalSecret into the runtime's namespace and read its secrets). ADRs: amendment of 0006 (secret scoping, the cross-namespace path) and **0018** (who merges by kind of repo, the strict services rule and its cost, the long-term `kruzer-deployments` fix; supersedes part of 0012).
  - Verify: from a test service namespace, an ExternalSecret for `services/kruzer-agent-runtime/github-app` **fails** and one for its own path and for `services/shared/ghcr-pull` works (before/after shown); `make verify` checks that **every repo of the org has the ruleset of its kind** and fails on a repo with the wrong one or with no kind (seen once); on a service repo, a direct push to `main` is refused and a PR approved only by the agents' App does not merge; a service manifest targeting `agent-runs` is refused by the AppProject.

- [x] **T7 — The agents' App, `agent-runs`, RBAC and Cilium policies** (spec §2, §5, plan Q2, Q3, Q4, D9, D10)
  - `platform/agents/` (wave 3): namespace with PSA `restricted` and the `kruzer.io/service` and `kruzer.io/registry-pull` labels, the runtime's `Role`/`RoleBinding`, the per-agent LiteLLM keys (ExternalSecret), the base `CiliumNetworkPolicy` over **every pod of the namespace** (FQDNs from T2 d, `storage.googleapis.com` included and its risk documented) and the per-agent ones from `values.yaml`. ADR **0019** "The agents' own GitHub App". Moved: the App ID `6141292`, installation ID `191044699` and approver's Slack ID `U0CR7E090MS` go to the runtime's own config (T10: the runtime is the only consumer; update in T8: the App's IDs went to `clusters/local/values.yaml` (`github.agentsApp`), the single source, since `make verify-e2e` uses them too; the runtime reads them there); the `mcp-agents` ExternalSecret comes with the token (T8).
  - Verify: the App's installation permissions (via its JWT) have no `administration` and no `workflows`; a run-style token narrowed to one service repo **cannot merge** a PR and **cannot push to `main`** (criterion 6); a test pod with the agent label (hardened like D9, pulling a private GHCR image) reaches LiteLLM, the `backstage` Service, `api.github.com` and `proxy.golang.org`, and **cannot** reach `api.anthropic.com`, `example.com` or `portal.<ip>.nip.io` (criterion 4); a non-hardened pod is rejected by PSA; the runtime's ServiceAccount can create a Job in `agent-runs` and cannot in `default` (`kubectl auth can-i`).

## PR 4 — `kruzer-portal` · `phase-2/agents-support`

- [x] **T8 — `search_knowledge`, the agents' and the runtime's MCP tokens, the template's bump PR** (spec §8, plan D8, D11, Q5, D14)
  - `search_knowledge` action in `plugins/kruzer-backend` with unit tests; two more static tokens: `mcp-agents` (no scaffolder) and `mcp-runtime` (with scaffolder, the runtime's own). In the Go template: `CODEOWNERS` (`* @devjuank`); the CI no longer pushes to `main` but opens the **bump PR** (only `newTag` changed, label `deploy-bump`, required statuses posted by the CI, auto-merge enabled); a scaffolder step applies the services ruleset at creation (`kruzer:protect-repo`, the same rule as `make protect-main`); in kruzer-platform, `make verify-e2e` waits at the service's bump PR, prints its link and continues after Juank's approval (its "second commit to `main`" step goes); `AGENTS.md` gets a section for agents (how to verify, commit style, "end a fix with a lesson") and says that `main` needs Juank's approval; docs: phase 1's "commit → deployed in ~3 min" becomes "deployed ~3 min after approval". ADR 0011 amended (three tokens). Then the portal image bump PR in kruzer-platform.
  - Verify: through the MCP, `search_knowledge "yq -i"` returns lesson 0004 first and a query on secrets returns ADR 0006 (criterion 13); with `mcp-agents`, `find_service` works, and `create_service` is a known gap that `make verify` reports (plan D8, amended 2026-12-11: its refusal is deferred to the MCP gateway); `create_service` refuses the template's hidden parameters; with `mcp-runtime`, the dry run works; the template test checks that the generated CI never pushes to `main` and that a bump PR changing anything but `newTag` is refused (seen failing; for the `newTag` refusal Juank accepted, 2026-12-15, the negative cases `check-bump.sh` runs in every portal CI); tests green. Carried over from T6/T7 (they need an active service): on the service `make verify-e2e` creates, a direct push to `main` is refused, and a PR approved only by the agents' App does not merge.

## PR 5–9 — `kruzer-agent-runtime` (new repo; a platform component, plan D12)

- [x] **T9 — Create the runtime's repo through the platform MCP** (spec §3, criterion 7, plan D12)
  - `create_service` (dry run, then real) for `kruzer-agent-runtime` from the Go template, from Claude Code; deployed by the `services` ApplicationSet as a hello service at first (its first deploy waits for Juank's approval of the bump PR). It is a **platform component**: the `kruzer-platform-component` topic, the platform ruleset (`make protect-main`), the `risk-tier` workflow with its own `.github/risk-tiers` and `.github/approvers`. 👤 Juank adds `kruzer-agent-runtime` to the org's Actions policy `allow-risk-tier-pull-request-target`.
  - Verify: the scaffolder task for `kruzer-agent-runtime` exists (an MCP task); the repo has the `kruzer-service` and `kruzer-platform-component` topics and the platform ruleset (`make verify`'s per-kind check); a throwaway PR there gets `risk-tier`; the Application `kruzer-agent-runtime` is `Synced`/`Healthy` (criterion 7).

**T10 — Runtime core** (spec §3, plan Q1, Q2, Q5, D3, D4, D10, D16–D22, [ADR 0020](../../docs/decisions/0020-agent-runtime-design.md)). Split on 2026-12-28 (Juank). The two decisions it was waiting for are taken: no agent works on platform components (D16), and the sandboxes' DNS and `create_service` are closed (D17, D18). **No real sandbox runs before T10a is merged.**

- [ ] **T10a — The agents' MCP server and the network** (kruzer-portal, then kruzer-platform; plan D17, D18)
  - kruzer-portal: the MCP server `agents` with its allowlist; then `make portal-bump ENV=staging`.
  - `platform/agents`: the sandboxes' DNS limited to their hosts; the portal only at `/api/mcp-actions/v1/agents`. The runtime's exceptions (and their copy in `scripts/verify.sh`): LiteLLM on 4000, the portal on 7007, and its Postgres (LiteLLM's and the portal's own policies already let it in, GKE plan T5h). ADR 0011's amendment is confirmed or corrected with what was seen.
  - `make verify`: D8's known gap becomes a check; the policies are compared whole.
  - Verify (`staging`): from a hardened pod in `agent-runs` with the agents' token, `find_service` and `search_knowledge` answer at the `agents` server; `create_service` is refused there, and the default server is unreachable, also with an encoded path, `..` and a trailing slash; a DNS query for a name outside the list is refused, and `git clone`, `go mod download` and LiteLLM still work. `make mcp-setup`'s server still offers every tool. Each new check seen failing once. `make verify ENV=staging` passes.

- [ ] **T10b — Core: contract, run record, queue, definitions** (kruzer-agent-runtime; plan Q1, Q3, D22)
  - The contract's schema and examples (D22), first, in its own commit. The CNPG `runtime-db`, table `runs` and its executions; the queue (max 2); the loader of `agents/*.yaml`, checked against the platform side; the authenticated internal API; the comparison with the Jobs on start (D19), against a fake launcher; the run metrics; deploy manifests (ServiceAccount, ExternalSecrets, CNPG). `docs/operations/data-inventory.md` gets the database's row (kruzer-platform).
  - Verify: `make verify` in the repo and CI green; the runtime `Synced`/`Healthy` on `staging`; `/readyz` reports the database up, and not ready with it scaled down (seen once); an unauthenticated API call is refused; three runs asked at once: two run, one waits, and they survive a restart of the runtime's pod; the metrics are in Prometheus.

- [ ] **T10c — Launcher: Jobs, results and the relaunch** (kruzer-agent-runtime; plan D3, D9, D19, D22)
  - The Job builder (D9, ServiceAccount `agent-sandbox`), the per-run Secret and its deletion, the endpoints for the result and the transcript (kept in memory until T10f), the watcher, the relaunch.
  - Verify (`staging`): a run with a no-op agent creates a Job that the policies of `agent-runs` admit, ends `Complete` and is deleted by TTL, with its Secret; a result with another run's token, or a second one, is refused; a run whose node is deleted is launched again once and ends (criterion 17), and what the pod looked like is written in plan §12; one that exits with an error, and one that reaches the time limit, are not launched again; the runtime restarted during a run finishes it.

- [ ] **T10d — GitHub: tokens, branches, PRs, CI** (kruzer-agent-runtime; plan Q2, D4, D16)
  - Token minting per step, the branch and PR writer, the CI watcher (2 fix rounds, logs through `actions: read` as untrusted data).
  - Verify: a token for a repo without `kruzer-service` is refused, and for one with `kruzer-platform-component` too (tried with `kruzer-agent-runtime`, criterion 6); a patch that touches `.github/workflows/`, or does not apply, is refused; a canned patch on a test service ends in a PR by `kruzer-agents[bot]`; a red CI is seen and its log fetched; an `incomplete` result opens no PR.

- [ ] **T10e — Slack** (kruzer-agent-runtime)
  - The bot (Socket Mode, `message.channels` filtered to its own threads), routing to the agent, notifications: progress, result, cost, and `incomplete`, `failed` or relaunched said plainly.
  - Verify: `/readyz` also reports Slack connected; `@Kruzer ping` in `#kruzer` gets an answer in the thread; a no-op run reports its end there; a message in a thread the bot did not start is ignored.

- [ ] **T10f — Transcripts** (kruzer-platform, then kruzer-agent-runtime; plan D20)
  - `infra/gke`: the bucket (private, 30 days), the runtime's right to create objects only, its place in the contract, and the checks in `infra/gke/verify.sh`. The runtime's network exception for the metadata server. `docs/operations/data-inventory.md` gets the bucket's row.
  - The runtime: the filter, then the upload; the object's path in the run record.
  - Verify (`staging`): a finished run has its transcript in the bucket (criterion 17); planted values (the run's own token, a fake AWS key) are not in it; with the filter broken, nothing is stored and the run says so; the runtime's account cannot read, replace or delete an object, nor use the backups' bucket; no other service, nor a sandbox, reaches the metadata server.

- [ ] **T11 — Sandbox image** (spec §4, plan D7, Q7)
  - `sandbox/Dockerfile` (Claude Code pinned, git, gh, Go, make; non-root), the Kruzer primer, the entrypoint (clone with the read token, run `claude --bare -p …` with a 25 min limit, send the transcript and the result as D22's contract says), both images built by CI with the same SHA. Starts when T10b's contract is merged; until T10c, it is tested against a fake runtime.
  - Verify: a sandbox Job pulls the image from GHCR and runs with a read-only root filesystem and no service account token (criterion 5); inside, `claude --version` is the pinned one; one headless call through LiteLLM succeeds; no Anthropic key in the image (`docker history`/env grep); finished Jobs are gone after the TTL. With the pinned version, `stream-json` ends with the result line (D20); a run stopped by `--max-turns` or by the time limit is reported as `incomplete`, each seen once.

- [ ] **T12 — create-service agent** (spec §6, plan Q5, criterion 8)
  - `agents/create-service.yaml`; resolution with `kruzer-fast`, dry run, the Create/Cancel buttons, approver check, real creation with the runtime's token, links in the thread.
  - Verify: from `#kruzer`, a request produces a dry-run summary with buttons; a press by a non-approver is refused; Juank's press creates exactly the shown parameters; the service ends `Synced`/`Healthy`; the thread has the repo, catalog and deploy links. 👤 Juank presses the button.

- [ ] **T13 — create-pr agent** (spec §6, criteria 9–11)
  - `agents/create-pr.yaml` and its prompt; clarifying question when ambiguous; patch upload; branch `agent/<run-id>`, PR by the App with request, summary, run id and cost (from LiteLLM by session id); CI watch with 2 fix rounds.
  - Verify: a Slack request on a test service ends in a PR authored by `kruzer-agents[bot]` with green CI and the run id and real cost (LiteLLM, by session id) in its description, linked in the thread, which only merges after Juank's approval (criterion 9); an ambiguous request gets a question, and a plain thread reply continues the run (criterion 10); a request designed to break CI ends after 2 fix rounds with a report (criterion 11); the run's sandbox token could not push (checked on a real run). A request stopped at a low turn limit gets "incomplete" in the thread and no PR; a request on `kruzer-agent-runtime` is refused (D16).

- [ ] **T14 — review-pr agent and the webhook** (spec §6, §7, plan D5, D21, criterion 12)
  - The webhook endpoint with signature verification, the reconciliation loop, `agents/review-pr.yaml` with its own prompt and alias, the review poster (COMMENT only, agent name and run id in the body). [ADR 0021](../../docs/decisions/0021-agents-webhooks-no-relay.md). The public webhook needs an exact exception in `platform/services/templates/admission.yaml` (the runtime's namespace, the `webhooks` entrypoint, the host `hooks.<domain>`): every service is refused both (ADR 0028, 2026-12-25). Only the path `/github/webhook` is public. 👤 Juank changes the App's webhook URL. Then `smee-url` goes: from the catalog, the backends, `docs/secrets.md` and `docs/agents/setup.md` (S3), and Juank deletes its file on the Mac.
  - Verify: the PR from T13 gets a review (summary + inline comments with severity) by `kruzer-agents[bot]` naming review-pr, with state `COMMENTED`; a webhook with a wrong signature is rejected (runtime log); with the App's webhook turned off, the reconciliation loop reviews a new PR within 5 min; from outside, no other path of the runtime answers at `hooks.<domain>`; a PR on a platform component gets no review (D16); no review is ever `APPROVED` (`gh api …/reviews`).

## PR 10 — `kruzer-platform` · `phase-2/verify-agents`

- [ ] **T15 — `make verify-agents`, capacity and docs** (spec §9, criteria 14–15)
  - `scripts/verify-agents.sh` (plan §8), `make verify` with every component's checks, capacity measured with 2 concurrent runs, `docs/architecture.md` (components, capacity), `docs/operations.md`.
  - Verify (`staging`): `make verify` OK; `make verify-agents` OK (it waits at the agent's PR and the bump PR, prints their links and continues after Juank's approvals), archives what it created, and fails when review-pr is disabled (seen once); capacity (memory in use and CPU of each node) with 2 concurrent real runs recorded in `docs/architecture.md`.

## PR 11 — `kruzer-platform` · `phase-2/acceptance`

- [ ] **T16 — Acceptance by `qa`, retro and lessons** (criterion 16)
  - The `qa` subagent produces the table of the 17 acceptance criteria from the real system; Juank checks only the 👤 items. Then the phase retro (`CLAUDE.md`): lessons for every non-obvious problem of the phase, cheap preventions turned into checks, phase 2 marked done in `docs/architecture.md`.
  - Verify: the table is in this file with no ❌; every finding of `plan.md` §12 has a lesson or a reason not to; `docs/architecture.md` shows phase 2 "Done".
