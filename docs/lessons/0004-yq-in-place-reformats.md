---
title: "yq -i reformats a hand-written YAML file"
date: 2026-12-09
area: scripts
tags: [yaml, yq, values, diff]
---

# 0004. yq -i reformats a hand-written YAML file

## Symptom

`make portal-bump` changed one image tag, but the diff of `clusters/local/values.yaml` had 21 changed lines: blank lines removed, aligned comments re-spaced.

## Root cause

`yq -i` parses and re-serializes the whole document. It keeps comments but not the original layout, so every hand-written formatting choice is lost.

## Fix

Edit only the line that changes: check the old value appears exactly once, replace it (write to a temp file and copy back), then read the value back with `yq` to confirm. See `scripts/portal-bump.sh`.

## Prevention

CLAUDE.md, Knowledge base: never edit hand-written YAML with a tool that rewrites the whole file; keep diffs minimal. `make lint` refuses `yq -i` in every script (step 2a, since 2026-12-28), except on the kubeconfig that `infra/gke/gke.sh` generates.

## References

- kruzer-platform [#17](https://github.com/kruzer-platform/kruzer-platform/pull/17)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15
