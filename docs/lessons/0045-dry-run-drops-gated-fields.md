---
title: "A server-side dry run silently drops a field behind a disabled feature gate"
date: 2026-12-25
area: scripts
tags: [kubernetes, admission, testing, feature-gates]
---

# 0045. A server-side dry run silently drops a field behind a disabled feature gate

## Symptom

A pod with a projected `podCertificate` (or `clusterTrustBundle`) source is admitted by `kubectl create --dry-run=server` with no error or warning. With `-o yaml`, the source is empty: `sources: [{}]`. A probe that expects a refusal still gets one from an allowlist, for the empty source, so it passes without testing the field.

## Root cause

The API server knows the field but clears it on create while its feature gate is off, before admission policies run. In Kubernetes 1.36 `ClusterTrustBundle`, `ClusterTrustBundleProjection` and `PodCertificateRequest` are beta and off by default, on kind and on GKE.

## Fix

The rule was tested on kind with the three gates on (and `--runtime-config=certificates.k8s.io/v1beta1=true`), after seeing the field in the output of an admitted pod.

## Prevention

- Before trusting a refusal of a beta field, see it admitted without the rule and read it back with `-o yaml`.
- The gates of a cluster: `kubectl get --raw /metrics | grep kubernetes_feature_enabled`.
- `ag_admission_works` (`scripts/verify.sh`) says in a comment which two probes depend on a gate. No check fails when the gate is off: the refusal is still right, and `ag_admission_bound` compares the expressions themselves.

## References

- [ADR 0025](../decisions/0025-sandbox-service-account.md); GKE migration plan §17, T5g
