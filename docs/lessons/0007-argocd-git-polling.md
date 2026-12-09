---
title: "Argo CD polls Git every 2-3 minutes: wait for the latest commit"
date: 2026-12-01
area: gitops
tags: [argocd, verify, timing]
---

# 0007. Argo CD polls Git every 2-3 minutes: wait for the latest commit

## Symptom

Right after a merge, `verify` reported everything green, but on the previous state: Argo CD had not seen the new commit yet.

## Root cause

Argo CD polls the repo every ~3 minutes (no webhook locally). `Synced`/`Healthy` refers to the last revision it fetched, not to `main`'s head.

## Fix

`scripts/wait-apps.sh` and `verify` wait until the root app's revision is `origin/main`'s head before judging the apps.

## Prevention

Built into `wait-apps.sh` and `make verify`. After a merge, expect up to ~3 minutes before the cluster changes.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
