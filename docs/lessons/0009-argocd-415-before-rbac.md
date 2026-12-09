---
title: "Argo CD answers 415 to a body-less request before checking permissions"
date: 2026-12-02
area: gitops
tags: [argocd, api, rbac, verify]
---

# 0009. Argo CD answers 415 to a body-less request before checking permissions

## Symptom

The check "the portal's Argo CD token cannot sync" could never pass: it got 415 instead of the expected 403.

## Root cause

Argo CD's API rejects a sync request without a JSON body (415 Unsupported Media Type) before evaluating RBAC, so the request never reached the permission check.

## Fix

Send a well-formed dry-run sync request and require 403.

## Prevention

The check in `make verify`. General rule: a negative permission check must send a request that would succeed with the right permissions.

## References

- kruzer-platform [#12](https://github.com/kruzer-platform/kruzer-platform/pull/12)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T12)
