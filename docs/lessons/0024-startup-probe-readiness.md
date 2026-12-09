---
title: "Backstage stuck after a VM restart (DNS not ready)"
date: 2026-12-08
area: portal
tags: [backstage, probes, dns, vm-restart]
---

# 0024. Backstage stuck after a VM restart (DNS not ready)

## Symptom

After restarting the VM the portal never answered, but the pod was `Running` and never restarted.

## Root cause

Backstage started before the cluster DNS was ready (`EAI_AGAIN portal-db-rw`), stayed alive without finishing its start, and the startup probe pointed at liveness, which kept answering 200.

## Fix

The startup probe checks readiness (`/.backstage/health/v1/readiness`), so the pod is restarted until it really starts.

## Prevention

The probe itself (kruzer-platform PR #16) and `make verify` (the portal answers).

## References

- kruzer-platform [#16](https://github.com/kruzer-platform/kruzer-platform/pull/16)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T16)
