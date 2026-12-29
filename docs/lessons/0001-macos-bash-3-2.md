---
title: "macOS bash 3.2: no mapfile, empty arrays fail under set -u, braces expand inside nested quotes"
date: 2026-12-01
area: scripts
tags: [bash, macos, portability, brace-expansion]
---

# 0001. macOS bash 3.2: no mapfile, empty arrays fail under set -u, braces expand inside nested quotes

## Symptom

Scripts that worked in CI (Linux, bash 5) failed on the Mac: `mapfile: command not found`, and `unbound variable` when expanding an empty array with `set -u`. Later (2026-12-25), a jq filter with `{a: 1, b: 2}` reached jq in pieces, without its braces.

## Root cause

macOS ships bash 3.2 (GPLv2) as `/bin/bash`. It has no `mapfile`/`readarray`, and before bash 4.4 `"${arr[@]}"` on an empty array is an unbound-variable error under `set -u`. It also expands braces inside a double-quoted string nested in `"$(f "...{a,b}...")"`.

## Fix

`while IFS= read -r x; do ...; done < <(cmd)` instead of `mapfile`; guard empty arrays (`${arr[@]+"${arr[@]}"}`) or avoid arrays where a loop is enough. When `cmd` can fail or call `die`, use `x="$(cmd)"` and then `done <<<"$x"` instead: a failure inside `< <(...)` does not stop the script ([lesson 0039](0039-process-substitution-hides-failures.md)). For text with braces inside `"$(...)"`, use single quotes, or a variable set before.

## Prevention

CI runs the scripts on Linux and every task is closed after running them on the Mac (`make up`, `make verify`). `make lint` refuses `mapfile`, `readarray` and associative arrays in every script (step 2a, since 2026-12-28): shellcheck does not flag them. It does not see the empty arrays or the braces.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
