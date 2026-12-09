---
title: "Injected CAs look like drift to Argo CD"
date: 2026-12-01
area: gitops
tags: [argocd, external-secrets, cloudnative-pg, webhooks]
---

# 0008. Injected CAs look like drift to Argo CD

## Symptom

Apps with webhooks (ESO) stayed `OutOfSync` forever and Argo CD kept re-applying them.

## Root cause

Controllers inject their CA bundle into webhook configurations and CRDs at runtime; Argo CD compares against Git, where the field is empty.

## Fix

`ignoreDifferences` on the injected fields, plus the `RespectIgnoreDifferences=true` sync option so the sync does not overwrite them.

## Prevention

`make verify` requires every app `Synced` and `Healthy`, so the next chart with the same pattern shows up at once.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
