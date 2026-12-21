---
title: "A required check never runs on a PR opened with GITHUB_TOKEN"
date: 2026-12-21
area: ci
tags: [github-actions, github-token, rulesets, risk-tier, bump-pr]
---

# 0036. A required check never runs on a PR opened with GITHUB_TOKEN

## Symptom

Found in review, before it happened: `kruzer-agent-runtime` is created from the service template, whose CI opens a deploy bump PR, but it follows the platform ruleset. That ruleset requires `risk-tier`, which would never report on the bump PR, so no deploy could merge.

## Root cause

GitHub does not start workflows on its own for events caused by `GITHUB_TOKEN`. The template's CI posts the `ci` status of the bump PR itself, but nothing posts `risk-tier`. The opposite mistake is worse: requiring only `ci`, with no review, lets the bump PR (auto-merge already on) deploy with nobody's approval.

## Fix

The ruleset requires exactly `ci` and `risk-tier`, and `deploy/` is high in the repo's risk tiers. Juank adds `human-approved` to the bump PR: that event is his, not `GITHUB_TOKEN`'s, so `risk-tier` runs, and the PR merges (ADR 0018).

## Prevention

- `scripts/protect-main.sh` requires `ci` and `risk-tier` on repos with both topics, and refuses one without the `risk-tier` workflow.
- `make verify` ("every repo of the org has a kind and the ruleset of its kind") checks that exactly those two are required, only from GitHub Actions.
- Before requiring a check, ask who opens the PRs and whether the check runs on each of them.

## References

- ADR [0018](../decisions/0018-merge-rules-by-kind-of-repo.md), ADR [0017](../decisions/0017-risk-based-pr-approval.md)
