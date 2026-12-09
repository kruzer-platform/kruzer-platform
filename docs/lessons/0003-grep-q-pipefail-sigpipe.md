---
title: "grep -q after a pipe with pipefail fails at random (SIGPIPE)"
date: 2026-12-01
area: scripts
tags: [bash, pipefail, flaky, verify]
---

# 0003. grep -q after a pipe with pipefail fails at random (SIGPIPE)

## Symptom

`make verify` checks failed now and then with no change, only in the acceptance run (T19).

## Root cause

`cmd | grep -q x` with `set -o pipefail`: `grep -q` exits at the first match and closes the pipe; if `cmd` is still writing it dies with SIGPIPE (141), and `pipefail` reports the whole pipeline as failed.

## Fix

Capture first, then match: `out=$(cmd); grep -q x <<<"$out"`, or `grep -c` / `grep -x` without `-q` so grep reads everything.

## Prevention

The verify checks no longer use `grep -q` after a pipe. Not enforced by lint: a check that flags `| grep -q` in `scripts/` would be cheap (proposed).

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
