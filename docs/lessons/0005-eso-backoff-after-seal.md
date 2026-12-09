---
title: "ESO backs off for up to ~16 minutes after OpenBao was sealed"
date: 2026-12-01
area: secrets
tags: [external-secrets, openbao, unseal, vm-restart]
---

# 0005. ESO backs off for up to ~16 minutes after OpenBao was sealed

## Symptom

After a VM restart and the unseal, Secrets stayed stale and pods kept failing for a long time, although OpenBao was already healthy.

## Root cause

While OpenBao is sealed, External Secrets Operator retries each `ExternalSecret` with exponential backoff (up to ~16 min) and ignores `refreshInterval` until the backoff ends.

## Fix

After every unseal, `scripts/openbao-init.sh` forces a resync of every `ExternalSecret` (the `force-sync` annotation), and `make up` waits until all of them are synced.

## Prevention

`make up` (resync + wait) and `make verify` (every `ExternalSecret` synced).

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
- [`docs/operations.md`](../operations.md)
