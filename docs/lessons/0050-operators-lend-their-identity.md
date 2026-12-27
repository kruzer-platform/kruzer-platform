---
title: "An operator lends its own identity to whoever can create its objects"
date: 2026-12-27
area: secrets
tags: [external-secrets, prometheus, admission, confused-deputy]
---

# 0050. An operator lends its own identity to whoever can create its objects

## Symptom

`make verify` proved that a service namespace could not use `platform-secrets`, and every IAM binding was right. Still, a `SecretStore` with only `provider.gcpsm.projectID`, created in a service namespace, read a `platform_*` secret. In the same way, a `ServiceMonitor` with `bearerTokenFile` received Prometheus' own token. Found by the security review of GKE T7's fifth PR, not by a check.

## Root cause

The checks tried the doors we had built (the three `ClusterSecretStore`s), not the ones the operator offers to every namespace. Without credentials of its own, a namespaced object makes the operator act as itself.

## Fix

ESO's account is bound to nothing: each store reads as a dedicated account. In service namespaces, admission only lets in the objects and fields a service needs (ADR 0029).

## Prevention

- `make verify`: "ESO's own account reads nothing", "no monitor can send a file of Prometheus' pod", and the dry runs of `svc_operators_refused`. All were seen failing.
- For each new operator, list the kinds it reads from any namespace, and ask with whose identity it acts on them and what happens when the object gives no credentials.

## References

- ADR 0029, GKE migration plan §17 (T5i)
