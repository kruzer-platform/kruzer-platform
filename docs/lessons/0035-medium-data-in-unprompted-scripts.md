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
- `render.sh` rejects every symlink in the repo and in each clone first, so a resolved path is the real file. Then every `path` and value file must resolve inside the repo (or the clone), charts must be plain names from `https://`/`oci://` repos, Git sources must be `https://`, and kustomizations may not name remote resources. Failures print the path, never the file.
- The Makefile and every script `make verify-pr` runs are `risk:high`.

## Prevention

- A script that runs without a prompt treats every value from a medium or low file as hostile: check it against an allowlist pattern, or pass it as data (an argument, `strenv`, argv). Never splice it into `sh -c`, a yq/jq expression or a command's first argument.
- For file locations, ban symlinks first and then check the resolved path. Checking resolved paths with symlinks allowed leaves a bypass.
- Each check was seen failing on a planted input (lesson 0017): ten plants for `render.sh` (`..`, absolute and empty paths, `$values//etc/hosts`, a local chart, `file://` chart and Git repos, a `--post-renderer` release name, a symlink to `~/.kruzer`, a remote kustomize resource), plus a bad agent name for lint.

## References

- ADR [0023](../decisions/0023-development-subagents.md) (Update, PR #52)
- kruzer-platform [#52](https://github.com/kruzer-platform/kruzer-platform/pull/52), [#53](https://github.com/kruzer-platform/kruzer-platform/pull/53)
