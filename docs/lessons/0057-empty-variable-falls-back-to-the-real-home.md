---
title: "A test with an empty KRUZER_HOME ran on the real ~/.kruzer"
date: 2026-12-28
area: scripts
tags: [bash, defaults, testing, kruzer-home, secrets]
---

# 0057. A test with an empty KRUZER_HOME ran on the real ~/.kruzer

## Symptom

A test of the script that moves the secrets' files was meant for a scratch folder. It moved the real ones in `~/.kruzer/` instead (GKE plan T5), with no error. The move was the planned one, so nothing was lost: luck, not design.

## Root cause

- The scratch path was set inside a `&&` chain that stopped halfway, so the script got `KRUZER_HOME=""`.
- `${KRUZER_HOME:-$HOME/.kruzer}` treats empty like unset, and takes the default. For a folder of secrets, the default is the one place a failed test must not reach.

## Fix

`scripts/lib.sh` and `scripts/mcp-headers.sh` stop when `KRUZER_HOME` is set but empty: `KRUZER_HOME is set but empty: unset it, or give it a path`. Unset still means the default.

## Prevention

- That guard, for every script that sources `lib.sh`.
- In a test, set the scratch path in its own command and use it as `${T:?}`, which stops when it is empty.

## References

- GKE migration plan §17 (T5), lesson [0055](0055-headers-helper-has-no-env.md) (the same default, reached another way)
