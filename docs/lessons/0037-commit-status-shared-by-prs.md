---
title: "A commit status is shared by every PR with that head commit"
date: 2026-12-21
area: ci
tags: [github-actions, statuses, risk-tier, pull_request_target, security]
---

# 0037. A commit status is shared by every PR with that head commit

## Symptom

Found by the security reviewer, by reading the workflow: a high-risk PR could get a green `risk-tier` without `human-approved`. Open the PR to `main` (high, fails), then a second PR from the same branch to another branch that already holds the risky change. The second PR lists only a harmless file, is low, and sets `risk-tier` to success on the same commit.

## Root cause

The tier was computed from one PR's file list, but a commit status belongs to the commit. Every PR with that head shares it, and the last run wins. Reading the live PR also left a race: it could be retargeted or pushed to between the event and the API call.

## Fix

The workflow runs only for PRs to `main` (`branches: [main]`) and classifies the event's head commit against `main` (`compare/<main's sha>...<sha>`), so every run on a commit gives the same tier.

## Prevention

- The comments in `.github/workflows/risk-tier.yml` say why it does not use the PR's file list.
- A gate that reports on a commit must compute its result only from that commit and a fixed base, never from data of the PR.
- The `security-reviewer` runs on every high-risk PR; it found this one in a copy of the workflow.

## References

- ADR [0017](../decisions/0017-risk-based-pr-approval.md)
