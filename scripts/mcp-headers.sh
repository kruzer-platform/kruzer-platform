#!/usr/bin/env bash
# headersHelper of the platform MCP for Claude Code (plan §8, D8): prints the HTTP
# headers as JSON on stdout, for Claude Code only. The static MCP token is read from the
# portal's Secret through the local kubeconfig on every connection: it is never stored
# on disk, never on a command line and never shown in a terminal. Kept small and
# dependency-light: Claude Code runs it in a shell with a 10 s timeout.
set -euo pipefail
[ -n "${KRUZER_HOME-unset}" ] || { echo "KRUZER_HOME is set but empty: unset it, or give it a path" >&2; exit 1; }
KRUZER_HOME="${KRUZER_HOME:-$HOME/.kruzer}"
ENV="${ENV:-local}"
kubeconfig="$KRUZER_HOME/$ENV/kubeconfig"
[ -r "$kubeconfig" ] || { echo "mcp-headers: no kubeconfig at $kubeconfig (is the cluster up? make up)" >&2; exit 1; }

# kubectl → base64 → jq through pipes: the token only travels on stdin.
kubectl --kubeconfig "$kubeconfig" --request-timeout=8s -n backstage \
    get secret backstage-secrets -o jsonpath='{.data.MCP_TOKEN}' \
  | base64 -d \
  | jq -Rsc 'if length > 0 then {Authorization: ("Bearer " + .)} else error("empty MCP token") end'
