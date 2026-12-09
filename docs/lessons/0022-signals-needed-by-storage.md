---
title: "Removing the signals plugin breaks core.storage after sign-in"
date: 2026-12-02
area: portal
tags: [backstage, plugins, signals, frontend]
---

# 0022. Removing the signals plugin breaks core.storage after sign-in

## Symptom

After signing in: `No API factory available for dependency apiRef{plugin.signal.service} of dependent apiRef{core.storage}`.

## Root cause

The user-settings storage API depends on the signals API. T8 removed signals together with notifications, which looked unused.

## Fix

Restore the signals frontend and backend plugins (kruzer-portal PR #4).

## Prevention

Not yet: a headless-browser test of the portal image after sign-in in CI (proposed with 0023). Before removing a scaffolded plugin, search for APIs that depend on it.

## References

- kruzer-portal [#4](https://github.com/kruzer-platform/kruzer-portal/pull/4)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T16)
