---
title: "OAuth callback: GitHub does not accept nip.io subdomains"
date: 2026-12-01
area: github
tags: [oauth, nip.io, sign-in, portal]
---

# 0019. OAuth callback: GitHub does not accept nip.io subdomains

## Symptom

Signing in to the portal failed with "The redirect_uri is not associated with this application".

## Root cause

The plan used the callback `http://nip.io/...` so any `portal.<IP>.nip.io` would match as a subdomain. GitHub does not treat it as one (`nip.io` is on the public suffix list).

## Fix

The OAuth App's callback contains the VM IP. When the VM is recreated, `make up` prints the URL to update in GitHub. EKS will have a stable domain.

## Prevention

`make up` prints the callback; `docs/getting-started.md` explains the step. Only an anonymous request was tested at first, which cannot show this: GitHub validates the redirect only after sign-in.

## References

- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T1)
