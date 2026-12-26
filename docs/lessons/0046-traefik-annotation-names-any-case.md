---
title: "Traefik reads its annotations' names in any case"
date: 2026-12-25
area: gitops
tags: [traefik, ingress, admission, kubernetes]
---

# 0046. Traefik reads its annotations' names in any case

## Symptom

An admission rule that refuses `traefik.ingress.kubernetes.io/router.entrypoints: webhooks` would admit an Ingress with `router.entryPoints: webhooks`, and Traefik publishes it on `webhooks` all the same. Found while designing the rule, and seen on kind with Traefik 3.7.20.

## Root cause

Kubernetes compares annotation names exactly. Traefik turns its annotations into labels and matches each part with its configuration's fields ignoring case (`strings.EqualFold` in `traefik/paerser`). A rule on the documented spelling covers one of many.

## Fix

The rule compares names and values in lower case (`lowerAscii()` in CEL).

## Prevention

- `svc_admission_works` (`scripts/verify.sh`) probes `router.entryPoints`; it was seen failing with a rule that does not ignore case.
- For a rule on an annotation, read how its consumer parses the name, not only its documentation.

## References

- [ADR 0028](../decisions/0028-service-network-policy.md); GKE migration plan §17, T7
