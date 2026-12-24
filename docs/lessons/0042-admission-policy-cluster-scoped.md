---
title: "A namespaceSelector does not keep an admission policy away from cluster-scoped objects"
date: 2026-12-24
area: gitops
tags: [kubernetes, admission, argocd, testing]
---

# 0042. A namespaceSelector does not keep an admission policy away from cluster-scoped objects

## Symptom

A `ValidatingAdmissionPolicy` meant for service namespaces would have refused every ClusterRole, CRD and cluster-wide network policy Argo CD applies. Found in review; the tests on kind and on `staging` had passed.

## Root cause

Two things together:

- The rule matched `*` resources with no `scope`, and the binding narrowed it with a `namespaceSelector`. Kubernetes never uses that selector to skip cluster-scoped objects (only for Namespaces themselves). For them `namespaceObject` is null, the expression errors, and `failurePolicy: Fail` refuses the request.
- The expression only reads objects with Argo CD's tracking annotation. The tests applied everything with `kubectl`, so nothing had it.

## Fix

`scope: Namespaced` on the rule.

## Prevention

- Every rule in `platform/services/templates/admission.yaml` sets its `scope`.
- `make verify` compares the rules with literals, and checks that a ClusterRole with the tracking annotation is admitted.
- What Argo CD will apply is tested with Argo CD applying it, not only with `kubectl`: tracking annotations, hooks and forced replaces only exist there. The same test showed that a hook can make Argo CD delete a namespace.

## References

- [ADR 0028](../decisions/0028-service-network-policy.md); GKE migration plan §17, T5e
