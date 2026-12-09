---
title: "An ExternalSecret's status message does not say why it failed"
date: 2026-12-01
area: secrets
tags: [external-secrets, verify, isolation]
---

# 0006. An ExternalSecret's status message does not say why it failed

## Symptom

The check "a service namespace cannot read platform secrets" passed for the wrong reason: the status said "could not get secret data" whether access was denied or the path did not exist.

## Root cause

ESO reports a generic message for any provider error. A check that matches the message cannot tell a denied read from a missing value.

## Fix

Test the effect, not the message: write a real value to a forbidden path, try to read it from the other store, and require both no Secret and the permission error in ESO's log.

## Prevention

`make verify` tests store isolation for real (kruzer-platform PR #8). General rule: a negative check must prove the reason, not just the failure.

## References

- kruzer-platform [#8](https://github.com/kruzer-platform/kruzer-platform/pull/8)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T7)
