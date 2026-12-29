---
title: "A commit that only adds an Argo CD hook does not sync until the next real change"
date: 2026-12-27
area: gitops
tags: [argocd, hooks, sync, testing]
---

# 0049. A commit that only adds an Argo CD hook does not sync until the next real change

## Symptom

A service's repo got a planted `PreSync` hook that named another service's object, to see Argo CD refuse it. After the merge the Application was `Synced` and `Healthy`, with no error: it looked as if the attack had been accepted, or had never existed.

## Root cause

Hooks do not count in the comparison between Git and the cluster. With nothing else changed the Application stays `Synced`, and automated sync has nothing to do ("Skipping auto-sync: application status is Synced"). The hook runs with the next sync, here the next image bump.

## Fix

Merge a real change too. The next bump started the sync, and Argo CD refused it: `namespace <other> is not permitted in project 'service-<name>'`.

## Prevention

No automatic check yet: a hook is legitimate in a service's repo, and nothing in the cluster tells a pending one from a finished one. What to do by hand:

- When a test plants a hook, compare the revision of the last operation (`.status.operationState.syncResult.revision`) with the commit. `Synced` only says there is no difference.
- In a review, a hook that "did nothing" after its merge is still waiting for the next deploy.
- A failed sync retries its own commit and holds back the next one. `argocd app terminate-op <app>` ends it (GKE plan §17, T5f). The same with an app that never becomes healthy, such as a database that never gets ready: the commit that reverts it waits too (T9).

## References

- GKE migration plan §17 (T7, fifth PR), ADR 0028
