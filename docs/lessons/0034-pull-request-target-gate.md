---
title: "GitHub blocks pull_request_target on public repos, and a status read right after writing it can lag"
date: 2026-12-09
area: ci
tags: [github-actions, pull_request_target, actions-policy, risk-tier, statuses]
---

# 0034. GitHub blocks pull_request_target on public repos, and a status read right after writing it can lag

## Symptom

Two problems while testing the `risk-tier` gate (ADR 0017):

1. Every run of `.github/workflows/risk-tier.yml` ended in `startup_failure` with no job and nothing in the API. Only the run's page, signed in, showed the reason: `GitHub restricts 'pull_request_target' on public repositories by default. To allow the event trigger, configure an Actions policy.`
2. After the policy, Juank added `human-approved` to a high-risk PR, and `github-actions[bot]` removed it two seconds later, although Juank is in `.github/approvers` and the run had just posted the `human-approved` mark on the commit. The run's log: `human-approved was not added on this commit (<sha>): removed.`

## Root cause

1. Since December 2026, GitHub adds a default policy to public repositories that blocks workflows triggered by `pull_request_target`, unless an Actions policy explicitly allows the event. A policy that only targets the workflow, without "Restrict events" allowing `pull_request_target`, does not unblock it.
2. Read-after-write lag: the run posted the `human-approved` commit status and then listed the commit's statuses to count it; the list did not include it yet, so the run treated the label as stale and removed it.

## Fix

1. An org-level Actions policy, `allow-risk-tier-pull-request-target`: Active, the repositories `kruzer-platform` and `kruzer-portal`, workflow path `.github/workflows/risk-tier.yml`, and **Restrict events** allowing `pull_request_target` (`docs/getting-started.md`).
2. When the run itself marks the commit (an approver added the label), it counts as approved without re-reading the mark (kruzer-platform #35, kruzer-portal #11).

## Prevention

- The gate was tested end to end before being made required: low → success; high → failure; `human-approved` by Juank → success and the label stays; a new push → the label is removed. Only then `make protect-main` (`scripts/protect-main.sh`) required `risk-tier`.
- The policy is documented as a one-time setup step, since it lives outside Git ([`docs/getting-started.md`](../getting-started.md), "Actions policy for the risk-tier gate").
- The `marked_now` comment in `.github/workflows/risk-tier.yml` explains why the run does not re-read its own mark.
- When a workflow ends in `startup_failure`, read the run's page signed in: the API does not expose the reason.
- Never trust a read immediately after a write to GitHub's API in the same job: use what the job itself knows.

What the policy allows, and the residual risk: `pull_request_target` runs the base branch's workflow with write permissions, also for PRs from forks. It is safe only while that workflow never checks out or runs the PR's code (`CLAUDE.md`, security rule 6). Changing it is high risk and needs Juank's approval.

## References

- ADR [0017](../decisions/0017-risk-based-pr-approval.md)
- [`docs/getting-started.md`](../getting-started.md), "Actions policy for the risk-tier gate"
- kruzer-platform #33, #34, #35; kruzer-portal #10, #11
