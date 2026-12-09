---
title: "Private repos reveal the GitHub App permissions that public repos hide"
date: 2026-12-09
area: github
tags: [github-app, permissions, private-repos, techdocs, backstage]
---

# 0032. Private repos reveal the GitHub App permissions that public repos hide

## Symptom

The docs of the first private service (`hello-private`) failed in the portal: `Failed to build the docs page for entity component:default/hello-private: Request failed for https://api.github.com/repos/kruzer-platform/hello-private/commits/main/status?per_page=0, 403 Forbidden`. The same template's public service (`hello`) and the platform repos worked.

## Root cause

TechDocs asks GitHub for the commit status of the branch before building. On a public repo anyone can read it, so the App never needed the permission; on a private repo it requires **Commit statuses: read**, which the App did not have. Tested with an installation token of the App: contents 200, `commits/main/status` 403 on the private repo, 200 on the public one.

## Fix

Juank added **Commit statuses: Read-only** to `kruzer-platform-app` and accepted the new permissions on the org installation. No code change. The permission tables in `docs/getting-started.md` and `specs/phase-1/plan.md` §7 now include it.

## Prevention

Every path that works on public repos is tested once with a private one too (T21 deployed a private service for that reason). `make verify-e2e` (T24) runs with `VISIBILITY=private` as well. To check an App permission without guessing: mint an installation token and call the endpoint, printing only HTTP codes.

The same review found a wider risk, not a bug: the App's **Administration: write** on all repositories, needed to create repos, also lets it delete any repo of the org. Kept for phase 1 (decision D2); a split of the App and a human-only decommission flow are proposed in [ADR 0016](../decisions/0016-service-decommission.md).

## References

- [`docs/getting-started.md`](../getting-started.md), GitHub App permissions
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §7, §15
