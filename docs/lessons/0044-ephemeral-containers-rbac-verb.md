---
title: "A check on `create pods/ephemeralcontainers` misses who can add an ephemeral container"
date: 2026-12-24
area: scripts
tags: [kubernetes, rbac, testing]
---

# 0044. A check on `create pods/ephemeralcontainers` misses who can add an ephemeral container

## Symptom

T5c's task asked `make verify` to list who can `create pods/ephemeralcontainers`, and to see it fail on a RoleBinding that grants `create`. That check would have passed its own test and still missed a real grant. Found while designing it.

## Root cause

An ephemeral container is added to a pod that exists: `kubectl debug` sends a `PATCH` to `pods/ephemeralcontainers`, and the API also takes `PUT`. RBAC asks for `patch` or `update`, never `create` (seen on kind: an account with `get` and `create` is refused, one with `get` and `patch` is not). The planted fault used the same wrong verb as the check, so it would have proved nothing.

## Fix

`ag_ephemeral_grants` in `scripts/verify.sh` reads `update` and `patch` (and `create`).

## Prevention

- The check was seen failing on a RoleBinding for each verb.
- For a check on RBAC, take the verb from the request the action really sends (`kubectl -v=8`), not from the action's name. The planted fault must be a grant that lets someone do it.

## References

- [ADR 0025](../decisions/0025-sandbox-service-account.md); GKE migration plan §17, T5c
