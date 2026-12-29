---
title: "A new value in the secrets' catalog reaches the cluster only with make up"
date: 2026-12-29
area: secrets
tags: [external-secrets, secret-manager, argocd, sync-waves]
---

# 0062. A new value in the secrets' catalog reaches the cluster only with make up

## Symptom

Merging a new entry of `platform/secret-stores/catalog.yaml` changes nothing in the environment by itself. A service that asks for that value has an ExternalSecret that cannot be Ready. Found while preparing kruzer-agent-runtime #12, and avoided there: the value was loaded before the merge.

## Root cause

Argo CD does not write values: Git holds only their names, and the Mac is their source (ADR 0024). On `staging`, `make up` creates the Secret Manager secret and writes the value. The ExternalSecret is in an earlier sync wave than the Deployment, so Argo CD stops there, and after 10 retries it does not try that commit again by itself.

## Fix

`make up ENV=<env>` after merging the catalog's change, and only then merge the service that uses it. If the order was the other one: `make up`, and then a new sync of the app.

## Prevention

- The order is written in [secrets](../secrets.md), "Using a secret from a component". No check: CI cannot see the values of an environment.
- The catalog's change goes in its own PR, before the service's, and its description asks for `make up`.

## References

- [Phase 2 plan](../../specs/phase-2/plan.md) §12 (T10b), [ADR 0024](../decisions/0024-secrets-source-on-the-mac-backend-per-environment.md)
