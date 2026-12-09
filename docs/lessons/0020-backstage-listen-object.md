---
title: "The Backstage chart makes backend.listen an object"
date: 2026-12-02
area: portal
tags: [backstage, helm, config]
---

# 0020. The Backstage chart makes backend.listen an object

## Symptom

The first portal image did not start in the cluster; it started fine with `docker run`.

## Root cause

The Backstage chart sets `APP_CONFIG_backend_listen_port`, which turns `backend.listen` into an object; the image's config had `listen: ':7007'` (a string), and the merge failed.

## Fix

`backend.listen: { port: 7007 }` in `app-config.production.yaml` (kruzer-portal PR #2).

## Prevention

The local smoke test starts the image with the same variable the chart sets.

## References

- kruzer-portal [#2](https://github.com/kruzer-platform/kruzer-portal/pull/2)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T12)
