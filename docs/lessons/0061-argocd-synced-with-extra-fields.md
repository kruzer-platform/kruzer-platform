---
title: "Argo CD says Synced while a live policy has rules Git does not"
date: 2026-12-29
area: gitops
tags: [argocd, cilium, network-policy, drift, verify]
---

# 0061. Argo CD says Synced while a live policy has rules Git does not

## Symptom

A second list of rules (`specs`) was planted in the live `agent-runtime` policy, whose manifest only has `spec`. The app stayed `Synced`, self-heal did not remove it, and `make verify` would have passed: it compared `.spec` only.

## Root cause

Argo CD compares the fields that the manifest sets. A field added to the live object by someone else is not a difference, so there is nothing to heal. A Cilium policy takes rules in two places, `spec` and `specs`, and they add up.

## Fix

`ccnp_is` (`scripts/verify.sh`) also requires `specs` to be absent, as the check of the sandboxes' policy already did. Seen failing with that plant.

## Prevention

- That check, for the cluster-wide policies, and `ag_policy` for the sandboxes'.
- When a check guards against an extra permission, compare the whole object, and do not count on `Synced` for it. Extra **objects** need their own check too: Argo CD does not know them (`svc_only_policies`).

## References

- [Phase 2 plan](../../specs/phase-2/plan.md) §12 (T10a), [ADR 0028](../decisions/0028-service-network-policy.md), lesson [0056](0056-app-out-of-git-leaves-resources.md)
