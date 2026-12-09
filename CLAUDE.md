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

1. Run the **`verifier`** subagent (`make lint`, gitleaks, and `make verify` when the cluster is up and the change reaches it). Fix every failure.
2. Write the diff for the **`reviewer`** (`git diff origin/main...HEAD > .git/review.diff`) and run it. Fix every blocker; fix should-fix items unless there is a reason, and say it.
3. Open the PR with the template: the risk tier you expect, the reviewer's summary line, and, for high, "what to look at".
4. After CI: low or medium → `gh pr merge <n> --auto --squash`; high → ask Juank.

## Knowledge base

What we decided and what we learned lives in the repo, so humans and agents share it. Keep entries small, self-contained and greppable: agents will search them through a `search_knowledge` MCP tool.

- **Before starting a task, read `docs/lessons/`** for the area you touch (the index in `docs/lessons/README.md`, or `grep -ril <keyword> docs/lessons`).
- **If you solved a non-obvious problem, add a lesson in the same PR** (`docs/lessons/NNNN-slug.md`: symptom, root cause, fix, prevention). The prevention links the check, script or rule that stops it from happening again.
- **If you made or changed an architectural decision, add or supersede an ADR in the same PR** (`docs/decisions/NNNN-slug.md`) and update `docs/architecture.md`, which describes the current state. Decisions not in the spec are still raised before being made.
- **Never edit hand-written YAML with tools that rewrite the whole file** (for example `yq -i`): make targeted edits and keep diffs minimal (lesson 0004).
- **Always branch from an up-to-date `origin/main`**: `git fetch origin && git switch -c <branch> origin/main` (lesson 0015).

## Git workflow

- **`main` is protected** (ruleset, `make protect-main`): no direct pushes; changes land through pull requests with CI green.
- **Who merges, by risk tier** ([ADR 0017](docs/decisions/0017-risk-based-pr-approval.md)). The `risk-tier` CI check classifies every PR by the paths it touches (`.github/risk-tiers`, run from `main`) and labels it `risk:low`, `risk:medium` or `risk:high`; a PR takes the highest tier of its files, and an unlisted path is high.
  - **low and medium**: once CI is green and the `reviewer` has no blockers, Claude enables auto-merge: `gh pr merge <n> --auto --squash`. GitHub merges it when every required check passes.
  - **high** (rules, CI, secrets, Argo CD and permissions, `spec.md`/`plan.md`, ADRs, unlisted paths): **never** auto-merge. Ask Juank, who reviews it, adds the label `human-approved` and merges it. **Claude never adds `human-approved`**; it counts only on the commit it was added on (a new push needs a new approval).
  - This is a trust rule: Claude Code acts with Juank's GitHub identity, so GitHub cannot tell them apart. Enforcement comes with the agents' own GitHub App (phase 2).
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
- CI is green on the PR.

<!-- risk-tier gate test (test/risk-high), to be closed without merging -->
