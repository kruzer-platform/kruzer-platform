---
title: "An RBAC rule with an empty list of names opens every object: the backup plugin's Role read all Secrets"
date: 2026-12-28
area: secrets
tags: [rbac, cloudnative-pg, barman, workload-identity, admission]
---

# 0054. An RBAC rule with an empty list of names opens every object: the backup plugin's Role read all Secrets

## Symptom

None: everything works. Found by reading the Barman Cloud plugin's code (v0.16.0) before installing it, for the question of ADR 0029: with whose identity does this operator act?

## Root cause

For each database the plugin writes a Role with `get`, `list` and `watch` on `secrets`, limited by `resourceNames` to the Secrets its `ObjectStore` uses. With Workload Identity (`gkeEnvironment: true`) it uses none, so the list is empty. In RBAC an empty `resourceNames` is not "no object" but "every object": the database's account could read all the Secrets of its namespace, among them the Anthropic key in `litellm` and the GitHub App's key in `backstage`.

The safer way to authenticate, without a stored key, gave the wider rights.

## Fix

- The plugin's ClusterRole has no right on Secrets, and its code does not need one with Workload Identity. Kubernetes only lets it grant what it holds.
- A `MutatingAdmissionPolicy` (`platform/cnpg-barman-plugin/templates/admission.yaml`) takes that rule out of the Roles it writes. Without the policy, the plugin's Role is refused.

## Prevention

- `make verify` asks the API server what each database and the plugin may read (`bk_secrets` in `scripts/verify.sh`), instead of reading the Roles.
- Before adding an operator, read the rights it asks for **and the ones it hands out**. A list of names built by code can be empty.

## References

- [ADR 0030](../decisions/0030-postgres-backups.md), [ADR 0029](../decisions/0029-operators-identities.md), lesson [0050](0050-operators-lend-their-identity.md)
- `BuildRoleRules` in `internal/cnpgi/operator/specs/role.go` of cloudnative-pg/plugin-barman-cloud
