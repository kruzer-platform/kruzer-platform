---
title: "A branch created from another PR's branch conflicts after a squash merge"
date: 2026-12-09
area: git
tags: [git, squash, conflicts, ci]
---

# 0015. A branch created from another PR's branch conflicts after a squash merge

## Symptom

PR #17 showed "This branch has conflicts" and CI never started, even after reopening the PR and pushing an empty commit. It looked like a GitHub outage.

## Root cause

The branch had been created from PR #16's branch, not from `main`. The squash merge put the same changes on `main` as a different commit, so the old commit conflicted with itself. GitHub does not run `pull_request` workflows while the PR cannot be merged (it needs the merge commit).

## Fix

`git fetch origin && git rebase origin/main` (git dropped the already-merged commit), then force-push with `--force-with-lease`.

## Prevention

CLAUDE.md, Knowledge base: always branch from an up-to-date `origin/main` (`git fetch origin && git switch -c <branch> origin/main`). When CI does not start, check `mergeable` first (`gh pr view <n> --json mergeable`). Not yet: a `pre-push` hook that warns when the branch does not contain `origin/main` (proposed).

## References

- kruzer-platform [#17](https://github.com/kruzer-platform/kruzer-platform/pull/17)
