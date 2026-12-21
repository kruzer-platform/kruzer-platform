# 0017. Risk-based PR approval

- **Status**: Accepted
- **Date**: 2026-12-09
- **Current state**: in `kruzer-platform`: `.github/risk-tiers` (the source of truth for the tiers), `scripts/risk-tier.sh`, `.github/workflows/risk-tier.yml`, `CLAUDE.md` ("Before opening a PR", "Git workflow"). `kruzer-portal` gets the same through its own PR (pending)

## Context

Juank reviewed and merged almost every PR of phase 1 (35 PRs), most of them low risk. The rule so far, "Claude merges docs-only PRs", saved little: anything touching scripts or values went to Juank. Phase 2 adds agents that open PRs, so the review load would grow. Meanwhile the risky changes (secrets, permissions, rules, CI, decisions) need more attention, not less.

## Options considered

- Keep Juank merging everything except docs
- Two-tier rule by file type (docs vs. everything else)
- **Risk tiers by path, computed in CI, with auto-merge for low and medium and a human label for high**
- Required review from a second identity (CODEOWNERS): not possible yet, Claude Code uses Juank's identity

## Decision

- **Three tiers by path**, listed per repo in **`.github/risk-tiers`, the source of truth** (this ADR only summarizes it): roughly **low** for docs, task status and test-only changes; **medium** for the deployed components and the scripts that hold no secrets; **high** for the rules, CI, secrets, Argo CD and permissions, `clusters/` (the branch Argo CD follows and every chart version), the templates' security base, dependencies, `spec.md`/`plan.md` and ADRs. A PR takes the highest tier of its files; **an unlisted path is high**; a renamed file counts with its old and its new path.
- **A `risk-tier` workflow** labels the PR `risk:<tier>` and sets the commit status `risk-tier` on its head commit: **failure on high unless the label `human-approved` was added on the current head commit by an approver** (listed in `.github/approvers`, read from the base branch; today only Juank): adding the label marks that commit (a `human-approved` status), and the label only counts on a commit with the mark, so new pushes, force-pushes back to an older commit and lost events all need a new approval (an unmarked label is removed). The changed paths are those of the head commit against `main`, and only PRs to `main` are classified, because the status belongs to the commit and another PR can share it ([lesson 0037](../lessons/0037-commit-status-shared-by-prs.md)). At the API's limit of 300 files, the PR is high. The status is required by the `main` ruleset (`make protect-main`), only from the GitHub Actions app, so auto-merge waits for it.
- **It runs on `pull_request_target`**, so the workflow and the classifier come from the base branch and a PR cannot edit them to pass its own gate. It never checks out, builds or runs the PR's code: the changed paths come from the API and are only matched as text. This is the one exception to the security rule against `pull_request_target` (`CLAUDE.md`, rule 6), approved by Juank. Since December 2026 GitHub blocks `pull_request_target` on public repos unless an Actions policy allows it: an **org-level Actions policy allows it only for `.github/workflows/risk-tier.yml`** in the platform components' repos (set up by hand by Juank; `docs/getting-started.md`).
- **Before every PR**, Claude runs the `verifier` and `reviewer` subagents and fixes the blockers. **low and medium**: Claude enables auto-merge (`gh pr merge --auto --squash`). **high**: Juank reviews, adds `human-approved` and merges. Claude never adds that label. Exception: the bump PRs of a component created from the template have auto-merge enabled by their CI, and merge when Juank adds the label ([ADR 0018](0018-merge-rules-by-kind-of-repo.md)).
- **A `qa` subagent** checks each task's "Verify" lines and the phase's acceptance criteria against the real system, never against claims; a task with a ❌ is not marked done.

## Consequences

- Juank reviews only high-risk PRs and the 👤 items of `qa`; low and medium PRs merge once CI, the reviewer and the verifier agree.
- **Limitation**: Claude Code acts with Juank's GitHub identity, so GitHub cannot tell who adds `human-approved` or enables auto-merge. And a same-repo PR can add its own `pull_request` workflow that posts `risk-tier` (or `human-approved`) as success on its head: its token is the GitHub Actions app too, so `integration_id` does not stop it (such a PR touches `.github/`, which is high, but the gate is the one being bypassed). This is a **trust rule, not enforcement**. Real enforcement comes in phase 2 with the agents' own GitHub App (its PRs cannot carry Juank's approval) plus a required owner review on high-risk paths (CODEOWNERS).
- Medium changes reach the cluster without a human look; the safety net is the reviewer, the verifier, CI, `make verify` and a revert PR. Image bumps live in `clusters/`, so they are high: one PR for Juank per portal release.
- `pull_request_target` runs with a write token: the job must stay metadata-only. Any change to it is high risk (`.github/`).
- The subagents' "read-only" holds by tool list for `reviewer` (no Bash); for `verifier` and `qa`, which need commands, it is an instruction.
- The rules are versioned: tightening or loosening a tier is itself a high-risk PR.
