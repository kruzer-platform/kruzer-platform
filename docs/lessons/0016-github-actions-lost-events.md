---
title: "GitHub Actions outage: PR events lost"
date: 2026-12-02
area: ci
tags: [github-actions, outage, ci]
---

# 0016. GitHub Actions outage: PR events lost

## Symptom

PRs opened during a GitHub Actions incident never got their checks, so the ruleset blocked the merge.

## Root cause

Events delivered during the incident were dropped, not queued; GitHub does not replay them.

## Fix

Push a new commit to the branch (an empty one is enough) once Actions is healthy.

## Prevention

None needed beyond knowing it. Before assuming an outage, rule out conflicts (see 0015) and check githubstatus.com.

## References

- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15
