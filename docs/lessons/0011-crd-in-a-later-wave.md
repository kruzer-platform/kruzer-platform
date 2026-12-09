---
title: "A resource whose CRD arrives in a later sync wave"
date: 2026-12-01
area: gitops
tags: [argocd, sync-waves, crd, cloudnative-pg, monitoring]
---

# 0011. A resource whose CRD arrives in a later sync wave

## Symptom

CloudNativePG (wave -1) could create a `PodMonitor`, but the `PodMonitor` CRD is installed by kube-prometheus-stack in wave 1: on a fresh cluster that resource cannot be created and the app fails its first sync.

## Root cause

Argo CD applies apps in sync-wave order. A resource whose CRD comes from an app in a later wave does not exist yet when it is applied.

## Fix

`podMonitorEnabled: false` in `platform/cloudnative-pg/values.yaml` for now, with a comment explaining why. Operators go in early waves; resources that depend on another app's CRDs go after it.

## Prevention

`make down` + `make up` from scratch at phase acceptance exercises the whole order; `make verify` requires every app healthy.

## References

- [`platform/cloudnative-pg/values.yaml`](../../platform/cloudnative-pg/values.yaml)
- kruzer-platform [#7](https://github.com/kruzer-platform/kruzer-platform/pull/7)
