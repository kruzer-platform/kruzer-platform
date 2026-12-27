#!/usr/bin/env bash
# Registers the platform MCP in Claude Code at user scope (plan §8, D8): an HTTP server
# at http(s)://portal.<domain>/api/mcp-actions/v1 whose Authorization header comes from
# scripts/mcp-headers.sh on every connection. User scope, because Claude Code runs a
# headersHelper of local or project scope only after the folder's trust dialog (T1).
# Idempotent: re-run it after the VM gets a new IP (the domain changes).
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools claude jq kubectl

NAME=kruzer
domain="$(cluster_cfg '.domain')"
url="$(platform_scheme)://portal.$domain/api/mcp-actions/v1"
helper="$REPO_ROOT/scripts/mcp-headers.sh"

# The helper must work before Claude Code depends on it (its output is not shown).
"$helper" | jq -e '.Authorization | startswith("Bearer ")' >/dev/null \
  || die "scripts/mcp-headers.sh did not produce the header (is the portal deployed? make verify)"

config="$(jq -nc --arg url "$url" --arg helper "$helper" '{type: "http", url: $url, headersHelper: $helper}')"
if claude mcp get "$NAME" >/dev/null 2>&1; then
  claude mcp remove "$NAME" --scope user >/dev/null 2>&1 || true
fi
claude mcp add-json --scope user "$NAME" "$config" >/dev/null
log "Claude Code: MCP server '$NAME' → $url (user scope, token from scripts/mcp-headers.sh)"
log "Check it with: claude mcp get $NAME"
