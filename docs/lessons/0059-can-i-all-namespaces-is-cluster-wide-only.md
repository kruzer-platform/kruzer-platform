---
title: "kubectl auth can-i --all-namespaces does not see what a RoleBinding grants"
date: 2026-12-28
area: scripts
tags: [kubernetes, rbac, kubectl, can-i, verify]
---

# 0059. kubectl auth can-i --all-namespaces does not see what a RoleBinding grants

## Symptom

A new check had to prove that the sandboxes' ServiceAccount reads no Secret. `kubectl auth can-i get secrets --all-namespaces --as <account>` answered `no`, and the check passed with a RoleBinding planted in `agent-runs` that let the account read them there.

## Root cause

`--all-namespaces` asks "may it do this in **every** namespace at once?", which only a cluster-wide grant gives. It does not ask "in any of them?". A `no` says nothing about RoleBindings.

## Fix

`ag_sandbox_sa` (`scripts/verify.sh`) goes through every namespace with `kubectl auth can-i --list -n <ns> --as <account>` and accepts only the self-review rules every account gets.

## Prevention

- That check. It compares what the account may do with a short allowed list, so a grant nobody thought of (`pods/exec`, a token request) fails it too.
- To prove an account may **not** do something, ask in each namespace. `--all-namespaces` is fine only to prove that it may.
- `can-i --list` sees only RBAC on GKE: what Google's IAM grants needs its own check (`infra/gke/verify.sh`).

## References

- GKE migration plan §17 (T5b), [ADR 0025](../decisions/0025-sandbox-service-account.md), lesson [0017](0017-see-a-check-fail-first.md)
