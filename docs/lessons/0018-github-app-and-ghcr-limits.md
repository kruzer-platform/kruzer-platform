---
title: "GitHub: what an App and GHCR cannot do"
date: 2026-12-01
area: github
tags: [github-app, ghcr, packages, organization]
---

# 0018. GitHub: what an App and GHCR cannot do

## Symptom

Plans that assumed (a) an App creates repos in a personal account, (b) images of public repos are public, and (c) the App's token can pull private packages, all failed when tested.

## Root cause

An App can only create repos in an organization it is installed on. GHCR creates every new org package as private, whatever the repo's visibility. A GitHub App installation token gets a registry token but 403 on private manifests.

## Fix

An organization (`kruzer-platform`) for every Kruzer repo; a `read:packages` token as the pull credential (`ghcr-pull` in every namespace).

## Prevention

Assumptions about third-party products are tested in a throwaway setup before the plan depends on them (phase 1, T1). `make verify` checks the pull credential against GHCR from platform and service namespaces.

## References

- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T1)
- [`docs/decisions/0009-ghcr-pull-secret-everywhere.md`](../decisions/0009-ghcr-pull-secret-everywhere.md)
