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

`make lint` refuses `grep -q` after a pipe in every script (step 2a). Until 2026-12-28 nothing enforced it, and it had come back in three places, two of them in `make verify`: the retro of the GKE migration found them.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
