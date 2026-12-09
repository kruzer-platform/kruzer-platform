---
title: "Black page over HTTP: the CSP upgrades every request to HTTPS"
date: 2026-12-02
area: portal
tags: [backstage, csp, http, tls]
---

# 0021. Black page over HTTP: the CSP upgrades every request to HTTPS

## Symptom

The portal showed a black page; the browser console had certificate errors for every script.

## Root cause

Backstage's default Content Security Policy includes `upgrade-insecure-requests`. Locally there is no TLS, so the browser asked Traefik for HTTPS and got its default certificate.

## Fix

`backend.csp.upgrade-insecure-requests: false` for the local environment only (`clusters/local/overrides/backstage.yaml`).

## Prevention

`make verify` checks the CSP header of the local portal. Any browser test outside the cluster must use the same setting (it hid 0023 in a first attempt).

## References

- kruzer-platform [#15](https://github.com/kruzer-platform/kruzer-platform/pull/15)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T16)
