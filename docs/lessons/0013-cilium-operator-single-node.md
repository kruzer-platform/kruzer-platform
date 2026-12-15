---
title: "RKE2 + Cilium on a single node: one operator replica stays Pending"
date: 2026-12-01
area: infra
tags: [rke2, cilium, single-node]
---

# 0013. RKE2 + Cilium on a single node: one operator replica stays Pending

## Symptom

`cilium-operator` had one replica `Pending` forever, so the cluster never looked fully healthy.

## Root cause

The chart deploys 2 operator replicas with anti-affinity; a single-node cluster can only place one.

## Fix

1 replica, set through RKE2's `HelmChartConfig` in [`infra/rke2-local/rke2-cilium-config.yaml`](../../infra/rke2-local/rke2-cilium-config.yaml) (infra layer; `make up` writes it into the VM).

## Prevention

`make verify` checks that there are no pending pods. EKS (several nodes) keeps the default.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
- [`infra/rke2-local/`](../../infra/rke2-local/)
