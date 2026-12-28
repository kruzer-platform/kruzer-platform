---
title: "A bootstrap step that uses a platform URL fails on an empty cluster: the first certificate is not there yet"
date: 2026-12-27
area: infra
tags: [bootstrap, argocd, cert-manager, tls, rebuild]
---

# 0051. A bootstrap step that uses a platform URL fails on an empty cluster: the first certificate is not there yet

## Symptom

`make up ENV=staging` from an empty cluster stopped with `Argo CD token for the portal: could not open an admin session on https://argocd.staging.kruzer.app/api/v1`. Every earlier `make up` had passed that step.

## Root cause

`scripts/argocd-backstage-token.sh` asks Argo CD through its public name, once. On a new cluster that name needs Traefik's tailnet address, its DNS record and the first Let's Encrypt certificate, all deployed by Argo CD while the script runs. The certificate was ready about a minute after the failure. On a cluster that already runs, everything is there, so the step had never been seen on an empty one.

## Fix

The script waits up to 10 min for `/api/version` to answer with a valid certificate, before anything else. A second `make up` was enough to finish the rebuild without the fix.

## Prevention

- The wait itself, in `scripts/argocd-backstage-token.sh`: it says what it is waiting for, and how to look at the certificate when it gives up.
- A script that `make up` runs before `scripts/wait-apps.sh` cannot assume that a platform URL answers.
- Only a rebuild from an empty cluster shows this kind of error: a repeated `make up` does not.

## References

- GKE migration plan §17 (T7, sixth PR), lesson 0041
