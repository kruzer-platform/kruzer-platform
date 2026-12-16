---
title: "Data from a medium-tier file became code in scripts that run without a prompt"
date: 2026-12-16
area: scripts
tags: [security, verify-pr, render, yq, shell-injection, symlinks, risk-tiers]
---

# 0035. Data from a medium-tier file became code in scripts that run without a prompt

## Symptom

After `make verify-pr` was allowed without a permission prompt (#52), review found that values from medium-tier files (`apps/`, `platform/`), which auto-merge, reached places where they act as code or as file locations:

- `verify.sh` put agent names from `platform/litellm/values.yaml` into `sh -c` inside openbao-0, with the root token.
- `render.sh` put application names into yq expressions (yq can read files with `load`), passed `helm.releaseName` as helm's first argument (`--post-renderer=...` is a flag), and let `path`, `valueFiles`, `chart`, `repoURL` and symlinks point outside the repo. A plain directory is `cat` as a whole, so a crafted path could put `~/.kruzer/` files into the lint log and the excerpt the verifier reads.

## Root cause

The scripts were written for trusted input: the files were ours, and someone looked at each run. Two later changes made the input untrusted without touching the scripts: medium PRs auto-merge (ADR 0017), and the command that runs the scripts stopped asking first (ADR 0023). Fixing one path at a time kept missing others: a containment check that resolved only the directory was bypassed by a symlinked file.

## Fix

- Names are checked against a plain-name pattern before any use (`verify.sh`, `render.sh`, and `make lint` for the agent lists), and go into yq as data (`strenv`).
- `render.sh` renders from **a copy of what Git would track** (tracked files plus untracked ones not ignored), so ignored files (`.kruzer/`, `kubeconfig*`, `.env*`) and `.git/` do not exist where paths resolve. Only the root `.gitignore` (high) may un-ignore files: a nested one with a `!` line stops it. A git failure or an empty copy stops it too, instead of rendering nothing. A symlink among those files, or in a clone, stops it, so a resolved path is the real file. Then:
  - every `path` and value file must resolve inside that tree (or the clone), and a `path` may not be empty or start with `-`;
  - charts are plain names that are not a local path, from `https://` repos; Git sources are `https://`;
  - kustomize sources are refused (they load directory bases outside their root, and remote ones);
  - every `helm template` runs with `--skip-schema-validation`: Helm v4 resolves a `values.schema.json` `$ref`, `file://` included, so a schema could read any local file. Argo CD still validates in the cluster.

  Failures print the path, never the file.
- `make lint` starts with a no-symlink step and stops there, because its other steps read files, following links, and print lines of them. kubeconform's two schema locations are pinned to a commit, and every rendered `kind` and `apiVersion` must be plain before it runs (no `*List` kinds, whose items it would validate unchecked; DNS-label groups), because both go into the schema URL and kubeconform resolves the schema's `$ref`. Lint's first step also refuses a nested `.gitignore` that un-ignores files, and a git failure there stops lint.
- The Makefile and every script `make verify-pr` runs are `risk:high`.

## Prevention

- A script that runs without a prompt treats every value from a medium or low file as hostile: check it against an allowlist pattern, or pass it as data (an argument, `strenv`, argv). Never splice it into `sh -c`, a yq/jq expression or a command's first argument.
- For file locations, remove what must never be read (render from a copy of the tracked files), ban symlinks, and only then check the resolved path. Checking resolved paths with symlinks or ignored files around leaves a bypass. Tools resolve references on their own too (a JSON schema `$ref`): turn those off.
- Each check was seen failing on a planted input (lesson 0017), all restored: for `render.sh`, `..`, deep `../` to an existing file, absolute, empty and `-`-leading paths; `$values//etc/hosts`; a `../` chart, a chart named like a local dir (`apps`); `oci://` and `file://` chart repos and a `file://` Git repo; a `--post-renderer` release name; a kustomization; a symlink to `~/.kruzer` (render and lint); a nested `.gitignore` with `!.env` (render and lint); a `kind` of `../../evil#x`, a `List`, an `apiVersion` of `../v1`; git failing (render and lint) and git listing nothing. An ignored root `kubeconfig.yaml` named by a value file and by `path: .`, and a schema `$ref` to a file outside the repo, were never read. Plus a bad agent name for lint.

## References

- ADR [0023](../decisions/0023-development-subagents.md) (Update, PR #52)
- kruzer-platform [#52](https://github.com/kruzer-platform/kruzer-platform/pull/52), [#53](https://github.com/kruzer-platform/kruzer-platform/pull/53), [#54](https://github.com/kruzer-platform/kruzer-platform/pull/54)
