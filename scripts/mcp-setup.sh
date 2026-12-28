#!/usr/bin/env bash
# Registers the platform MCP in Claude Code at user scope (plan §8, D8): an HTTP server
# at http(s)://portal.<domain>/api/mcp-actions/v1 whose Authorization header comes from
# scripts/mcp-headers.sh on every connection. User scope, because Claude Code runs a
# headersHelper of local or project scope only after the folder's trust dialog (T1).
# Idempotent: re-run it after the VM gets a new IP (the domain changes) or to change ENV.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools claude git jq kubectl

NAME=kruzer
domain="$(cluster_cfg '.domain')"
url="$(platform_scheme)://portal.$domain/api/mcp-actions/v1"
# The main checkout's helper: a worktree's path stops existing when the worktree is removed.
main_checkout="$(dirname "$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)")"
[ -x "$main_checkout/scripts/mcp-headers.sh" ] || die "no scripts/mcp-headers.sh in the main checkout ($main_checkout)"
# Claude Code runs this command in a shell without ENV, so the command itself names it.
helper="$(printf 'ENV=%q %q' "$ENV" "$main_checkout/scripts/mcp-headers.sh")"

# The helper must work before Claude Code depends on it (its output is not shown). It is
# checked as Claude Code runs it: without the ENV that make exports.
env -u ENV sh -c "$helper" | jq -e '.Authorization | startswith("Bearer ")' >/dev/null \
  || die "scripts/mcp-headers.sh did not produce the header (is the portal deployed? make verify)"

config="$(jq -nc --arg url "$url" --arg helper "$helper" '{type: "http", url: $url, headersHelper: $helper}')"
if claude mcp get "$NAME" >/dev/null 2>&1; then
  claude mcp remove "$NAME" --scope user >/dev/null 2>&1 || true
fi
claude mcp add-json --scope user "$NAME" "$config" >/dev/null
log "Claude Code: MCP server '$NAME' → $url (user scope, token from scripts/mcp-headers.sh)"
log "Check it with: claude mcp get $NAME"
