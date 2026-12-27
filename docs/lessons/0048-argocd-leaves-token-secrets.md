---
title: "Argo CD leaves a ServiceAccount token Secret in the cluster when it leaves Git"
date: 2026-12-27
area: gitops
tags: [argocd, secrets, serviceaccount, prune]
---

# 0048. Argo CD leaves a ServiceAccount token Secret in the cluster when it leaves Git

## Symptom

A Secret of type `kubernetes.io/service-account-token`, planted through Git on a test branch, was removed from the chart. The app, with `prune: true`, went back to `Synced` and `Healthy`, but the Secret, with a working token in it, was still there.

## Root cause

Argo CD did not list the Secret among the app's resources, although it had the app's tracking annotation, so there was nothing to prune. The likely reason, not confirmed, is that Argo CD counts such a Secret as a child of its ServiceAccount.

## Fix

Delete it by hand: `kubectl -n <namespace> delete secret <name>`. That also revokes its token.

## Prevention

- Do not trust `Synced` for this type of Secret: ask the cluster for it.
- In `agent-runs`, the admission policy `agent-runs-token-secrets` refuses it, and `ag_no_token_secret` (`make verify`) fails while one exists: it was seen failing on this one after the app was `Synced`.

## References

- GKE migration plan §17 (T7, fourth PR), ADR 0025
