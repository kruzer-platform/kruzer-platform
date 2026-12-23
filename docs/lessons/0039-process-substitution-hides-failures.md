---
title: "A failure inside < <(...) does not stop the script"
date: 2026-12-22
area: scripts
tags: [bash, set-e, pipefail, process-substitution, die]
---

# 0039. A failure inside `< <(...)` does not stop the script

## Symptom

Found by the reviewer in `infra/gke/`, before it ever bit. `node_pools` checks each pool's name and count and calls `die` on a bad one. Its callers read it as `while read ...; done < <(node_pools)`. With a bad pool name, `make sleep` would have resized the pools before it, printed "Asleep" and exited 0; `wait_cluster_ready` would have waited for the wrong number of nodes and failed 10 minutes later with a misleading message.

## Root cause

A process substitution runs in its own subshell. `die` (or any failing command) exits that subshell only; the loop just sees the input end. `set -e` and `pipefail` do not cover it: the substitution is not part of a pipeline, and bash does not check its exit status. Lesson 0001 recommends `< <(cmd)` instead of `mapfile`, which is right for commands that cannot fail.

## Fix

`pools="$(node_pools)"` first, then `done <<<"$pools"`: a command substitution's failure stops the script under `set -e`. The same for the `yq` that `node_pools` reads, and for `tf_vars` in `terraform.sh`. An empty list, or a pool with `nodeCount` below 1, is refused too (`die`), and `up.sh` checks the list before Terraform runs. Terraform has the same precondition on the cluster resource: on the node pools it never ran, since a `for_each` resource with an empty map has no instances (seen failing with `terraform plan` on `nodePools: []`).

## Prevention

- Rule, in lesson 0001's fix and in the comment over `node_pools` (`infra/gke/gke.sh`): when the command can fail or `die`, never feed a loop with `< <(...)`; capture it, then use `<<<`.
- Seen failing: a planted pool name `Small_Bad` now stops `make sleep` before any resize.
- No lint rule: a `< <(...)` on a command that cannot fail (`git ls-files`) is fine, and shellcheck does not tell them apart.

## References

- `infra/gke/gke.sh`, `infra/gke/sleep.sh`, `infra/gke/wake.sh`, `infra/gke/terraform.sh`
- [Lesson 0001](0001-macos-bash-3-2.md)
