---
title: "Backstage config traps: duplicate keys, APP_CONFIG names, required fields"
date: 2026-12-02
area: portal
tags: [backstage, config, github-app]
---

# 0026. Backstage config traps: duplicate keys, APP_CONFIG names, required fields

## Symptom

Config that looked right was ignored or refused: a key defined twice by the scaffold, an override through `APP_CONFIG_*` that did nothing, and a GitHub App integration rejected at startup.

## Root cause

YAML keeps only the last duplicate key; `APP_CONFIG_*` variables cannot address keys with hyphens; Backstage's config schema requires `clientId` and `clientSecret` for a GitHub App even when only installation tokens are used.

## Fix

Merged the duplicate blocks; hyphenated keys set in config files, not variables; the App's public client ID plus a documented placeholder for `clientSecret`.

## Prevention

The portal's lint and the smoke test of the image with the production config. Not yet: a duplicate-key check on `app-config*.yaml` (proposed).

## References

- kruzer-portal [#3](https://github.com/kruzer-platform/kruzer-portal/pull/3)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T14-T15)
