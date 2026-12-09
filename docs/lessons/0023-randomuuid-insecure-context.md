---
title: "crypto.randomUUID does not exist over plain HTTP, and localhost hides it"
date: 2026-12-09
area: portal
tags: [backstage, browser, secure-context, http, testing]
---

# 0023. crypto.randomUUID does not exist over plain HTTP, and localhost hides it

## Symptom

The portal stayed loading after sign-in; console: `globalThis.crypto.randomUUID is not a function`. Every test before had passed.

## Root cause

Browsers expose `crypto.randomUUID` only in secure contexts (HTTPS or `localhost`). The local portal is plain HTTP on `portal.<IP>.nip.io`. The signals client calls it on every subscription. Earlier tests ran on `localhost`, a secure context.

## Fix

A polyfill imported first in the app (`packages/app/src/polyfills.ts`), built on `crypto.getRandomValues`, installed only when the browser has no `randomUUID` (kruzer-portal PR #7).

## Prevention

Unit tests of the polyfill. Browser tests must use a non-localhost hostname, as the cluster does. Not yet: that browser test in the portal's CI (proposed).

## References

- kruzer-portal [#7](https://github.com/kruzer-platform/kruzer-portal/pull/7)
