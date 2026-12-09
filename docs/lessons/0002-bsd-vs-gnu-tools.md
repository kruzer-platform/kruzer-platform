---
title: "BSD vs GNU tools: mktemp, sed -i, timeout"
date: 2026-12-01
area: scripts
tags: [bash, macos, linux, ci, portability]
---

# 0002. BSD vs GNU tools: mktemp, sed -i, timeout

## Symptom

CI was red for 6 commits in a row while everything passed on the Mac, and nobody looked at it.

## Root cause

`mktemp -t name` without `XXXXXX` works on macOS (BSD) but fails on Linux (GNU). Other traps of the same kind: `sed -i` needs an argument on BSD and none on GNU, and macOS has no `timeout`.

## Fix

Portable forms only: `mktemp "${TMPDIR:-/tmp}/name.XXXXXX"`, write to a temp file and `cat` it back instead of `sed -i`, loops with `sleep` instead of `timeout`.

## Prevention

Green CI is part of closing every task (CLAUDE.md, Verification), so a red CI cannot go unnoticed again. No lint rule for the individual commands yet.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
