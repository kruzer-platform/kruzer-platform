# kruzer-platform

Repository of the **Kruzer** platform, an AI software factory: people and AI agents build, deploy and operate software through the same path. People hold the helm; agents execute.

This repo is the **declarative definition of the deployed platform**: it creates the cluster, installs Argo CD and, from there, Argo CD deploys everything else from this repo (GitOps).

- Architecture and decisions: `docs/architecture.md`. Read it before proposing any design.
- Work is done in phases: `specs/phase-N/spec.md` (what and why), `plan.md` (how) and `tasks.md` (steps).
- **Scope**: `docs/architecture.md` describes every phase. **Implement only the phase of the current spec.** Future phases are context: use them to avoid closing doors (for example, a folder structure where Backstage or LiteLLM fit later), but do not add anything that belongs to another phase. If something seems worth bringing forward, propose it in the plan and wait for approval.

## How we work (lightweight SDD)

1. For each phase, read `spec.md` and `docs/architecture.md`.
2. Propose `plan.md` (technical design, folder structure, versions and decisions with their rationale) and `tasks.md` (small tasks, each with how to verify it). **Do not implement anything until the plan is approved.**
3. Execute one task at a time: implement → verify → commit. Before marking a task done in `tasks.md`, run the **`qa`** subagent on its "Verify" lines: a task is never marked `[x]` with any ❌ (👤 items go to Juank).
4. **At phase close, `qa` produces the acceptance criteria table** (as in phase 1's T24). **The last task of every phase is fixed: the phase retro.** Review the phase's PRs and findings (`plan.md`, last section), add the missing lessons and ADRs (see "Knowledge base") and turn each cheap prevention into a check.
5. **If an architecture decision comes up that is not in the spec or in `docs/architecture.md`, stop and ask.** Do not decide it on your own.
6. If the spec and reality clash (for example, a tool does not behave as expected), document it in `plan.md` and ask before changing approach.

## Before opening a PR

The full flow is the **`open-pr`** skill. Required:

1. **`verifier`** (`make verify-pr`): no `FAIL`.
2. **`reviewer`** on the diff at `"$(git rev-parse --git-dir)/review.diff"` (works in worktrees): no blockers; should-fix items fixed or answered.
3. **`security-reviewer`** on the same diff, **only for PRs expected to be `risk:high`** (the verifier prints the tier; `unknown` counts as high): no blockers.
4. The PR uses the template: expected risk tier, the reviewers' summary lines and, for high, "what to look at".

**Never run the `verifier` or `make verify-pr` on a branch someone else wrote** (for example `gh pr checkout` of a contributor's PR): `make verify-pr` runs without a permission prompt, so it would run that branch's Makefile and scripts with Juank's access (ADR 0023). The rule does not replace reviewing changes to the Makefile or the scripts it calls.

## Token use

- **Trim command output**: `| tail -n 40`, `| grep -E 'error|FAIL'`, quiet flags (`-q`, `--quiet`, `>/dev/null` on installs). Read only the failing part of a log (`gh run view --log-failed | tail`).
- **Read large files by ranges**: find the place with `grep -n`, then read those lines.
- **One session per task or PR**. What the next one needs goes into the repo (`tasks.md`, `plan.md`, a lesson), not the chat.
- Long, occasional recipes are skills (`.claude/skills/`): `open-pr`, `see-check-fail`. Keep this file short.

## Knowledge base

What we decided and what we learned lives in the repo, so humans and agents share it. Keep entries small, self-contained and greppable: agents will search them through a `search_knowledge` MCP tool.

- **Before starting a task, read `docs/lessons/`** for the area you touch (the index in `docs/lessons/README.md`, or `grep -ril <keyword> docs/lessons`).
- **If you solved a non-obvious problem, add a lesson in the same PR** (`docs/lessons/NNNN-slug.md`: symptom, root cause, fix, prevention). The prevention links the check, script or rule that stops it from happening again.
- **If you made or changed an architectural decision, add or supersede an ADR in the same PR** (`docs/decisions/NNNN-slug.md`) and update `docs/architecture.md`, which describes the current state. Decisions not in the spec are still raised before being made.
- **Never edit hand-written YAML with tools that rewrite the whole file** (for example `yq -i`): make targeted edits and keep diffs minimal (lesson 0004).
- **Always branch from an up-to-date `origin/main`**: `git fetch origin && git switch -c <branch> origin/main` (lesson 0015).

## Git workflow

- **`main` is protected** (ruleset, `make protect-main`): no direct pushes; changes land through pull requests with CI green.
- **Who merges, by risk tier** ([ADR 0017](docs/decisions/0017-risk-based-pr-approval.md)): the `risk-tier` CI check labels every PR `risk:low`, `risk:medium` or `risk:high` by the paths it touches (`.github/risk-tiers`; unlisted paths are high). low and medium: Claude enables auto-merge once CI is green and the reviewers have no blockers. **high: never auto-merge**; Juank reviews, adds `human-approved` and merges. **Claude never adds `human-approved`**: Claude Code acts with Juank's GitHub identity, so this is a trust rule. Details: skill `open-pr`.
- **One branch and one PR per group of related tasks** (not per task). Branch names: `phase-N/<short-topic>`.
- **Squash merge**, so `main` keeps one commit per PR.
- Argo CD only applies what is on `main`. Prefer small PRs merged often so changes can be tested in the cluster. Temporarily pointing the local environment at a branch is allowed for large changes, but it must be reverted to `main` before the PR is merged.
- Commits follow Conventional Commits (`feat:`, `fix:`, `chore:`, `docs:`).

## Technical principles

- **GitOps**: no change to the cluster outside Git. The Makefile only creates the cluster and bootstraps Argo CD; everything else is an Argo CD app.
- **Declarative and idempotent**: running `make up` twice breaks nothing.
- **Pinned versions** (charts, images, binaries). Never `latest`.
- **Configuration in one place**: repo owner, domain, registry and VM resources live in a configuration file or Makefile variables, never repeated or hardcoded.
- **Open source and self-hosted first.**
- **Portability** (ADR 0031; it covers state, not the secrets backend):
  - State lives only in CloudNativePG Postgres or S3-compatible object storage, never in a cloud's managed database or cache.
  - A new stateful component adds its row to `docs/operations/data-inventory.md` in the same PR.
  - A provider is only an infra layer (`infra/<provider>/`) that fulfils the contract.
- **Language: everything in English** — code, names, comments, commits, PRs, docs and specs.

## Security rules (mandatory, no exceptions)

The repo is public: the history must stay clean, and nothing sensitive may ever be committed.

1. **Never write secret values** in files, commits, PRs, issues or messages. Configuration only holds references; values arrive through External Secrets from the secrets backend.
2. **`.gitignore` from the first commit**: `.env*`, kubeconfigs, keys (`*.pem`, `*.key`), `*.tfstate*` and any local credentials file.
3. **gitleaks** as a pre-commit hook and as a CI job on every PR. If gitleaks fails, nothing is committed.
4. **Never print secrets** in scripts or in CI.
5. **Images without secrets inside**: secrets are injected at runtime.
6. **CI on GitHub-hosted runners** (not self-hosted). Do not use `pull_request_target`, with one exception: a job that never checks out, builds or runs the pull request's code and only reads its metadata through the API (today only `risk-tier`, ADR 0017). Any such job is high risk.
7. Sensitive bootstrap material (OpenBao unseal keys and root token, kubeconfig, deploy key) is stored **outside the repo** (in `~/.kruzer/`) and is never logged.
8. If a secret leaks: report it immediately so it can be rotated. Removing it from history is not enough.

## Verification

Before considering a task done:
- `make lint`: YAML valid, manifests and charts render and pass kubeconform, scripts pass shellcheck, versions pinned, portability check passes.
- gitleaks finds nothing.
- If the task touches the cluster: `make verify` passes and all Argo CD apps are `Synced` and `Healthy`.
- Every new or changed check was seen failing once for the right reason (skill `see-check-fail`, lesson 0017).
- CI is green on the PR.
