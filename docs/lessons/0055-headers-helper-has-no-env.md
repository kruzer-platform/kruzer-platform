---
title: "Claude Code runs the MCP headersHelper without make's ENV: it asked the wrong cluster for the token"
date: 2026-12-28
area: scripts
tags: [mcp, claude-code, make, env, worktree]
---

# 0055. Claude Code runs the MCP headersHelper without make's ENV: it asked the wrong cluster for the token

## Symptom

Found by reading `scripts/mcp-setup.sh` before the cutover to `staging`. `make mcp-setup ENV=staging` would have passed its own check and registered the portal of `staging`. Every connection afterwards would have asked `local`, which is stopped, for the token: run without `ENV`, the helper failed after 40 s with `Unable to connect to the server`.

## Root cause

- `make` exports `ENV`, so the check inside `mcp-setup.sh` ran the helper with `ENV=staging`. Claude Code runs it later on its own, without that variable, and `mcp-headers.sh` falls back to `local`.
- The registered path was the one of the checkout that ran the command. From a worktree, it stops existing when the worktree is removed.

## Fix

`mcp-setup.sh` registers `ENV=<env> <main checkout>/scripts/mcp-headers.sh`.

## Prevention

- `mcp-setup.sh` checks the exact command it registers, with `ENV` removed from the environment (`env -u ENV sh -c "$helper"`).
- A command saved for another program to run is tested as that program runs it, not with the variables of the script that saves it.

## References

- GKE migration plan §17 (T11)
