---
title: "TechDocs without docs/index.md: the site has no home"
date: 2026-12-02
area: portal
tags: [techdocs, mkdocs, docs]
---

# 0025. TechDocs without docs/index.md: the site has no home

## Symptom

The portal showed the kruzer-platform docs as "not found" / "taking longer than usual".

## Root cause

TechDocs opens a site at `index.html`; without `docs/index.md` (or a first nav page called `index.md`) there is none.

## Fix

`docs/index.md` as the first page of `mkdocs.yml`'s nav.

## Prevention

`make verify` checks each site's `index.html`; `make lint` checks every nav page exists.

## References

- kruzer-platform [#14](https://github.com/kruzer-platform/kruzer-platform/pull/14)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T16)
