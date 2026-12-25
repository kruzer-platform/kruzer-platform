---
title: "In an AppProject, a destination like !x allows everything except x"
date: 2026-12-24
area: gitops
tags: [argocd, security, testing]
---

# 0043. In an AppProject, a destination like !x allows everything except x

## Symptom

On a test cluster, a project meant for one service had that service's namespace as its only allowed destination, plus `!backstage`, `!kube-*` and other reserved names. A repo in that project still replaced an object in another service's namespace.

## Root cause

A `!x` destination is not only a refusal. Argo CD reads it as "any namespace but x": for every other namespace, that entry matches and allows it (`isDestinationMatched`, Argo CD 3.6.3). Next to `"*"`, as in the shared project `services`, it makes no difference. Next to a single namespace, it cancels the limit.

## Fix

The project has exactly one destination and no `!` entry. A reserved name is resolved before that: the chart renders a project with no destinations.

## Prevention

- Task T5f of the GKE migration: `make verify` will check that each service's project has a single destination and no `!` entry.
- The attack is tested, not only the configuration read: the project looked right.

## References

- [`specs/gke-migration/plan.md`](../../specs/gke-migration/plan.md) §10, D21
