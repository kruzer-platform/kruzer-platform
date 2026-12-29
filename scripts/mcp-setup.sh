#!/usr/bin/env bash
# Registers the platform MCP in Claude Code at user scope (plan §8, D8): an HTTP server
# at http(s)://portal.<domain>/api/mcp-actions/v1 whose Authorization header comes from
# scripts/mcp-headers.sh on every connection. User scope, because Claude Code runs a
# headersHelper of local or project scope only after the folder's trust dialog (T1).
# Idempotent: re-run it after the VM gets a new IP (the domain changes) or to change ENV.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools claude jq kubectl

NAME=kruzer
domain="$(cluster_cfg '.domain')"
url="$(platform_scheme)://portal.$domain/api/mcp-actions/v1"
# A copy outside the repo: Claude Code runs it on every connection, with no prompt, so it must not
# change with the branch a checkout is on, nor stop existing with a worktree. Re-run after editing it.
ensure_private_dir "$KRUZER_HOME/bin"
installed="$KRUZER_HOME/bin/mcp-headers.sh"
install -m 700 "$REPO_ROOT/scripts/mcp-headers.sh" "$installed"
# Claude Code does not have the variables make exports, so the command itself names them.
helper="$(printf 'ENV=%q KRUZER_HOME=%q %q' "$ENV" "$KRUZER_HOME" "$installed")"

# The helper must work before Claude Code depends on it (its output is not shown). It is
# checked as Claude Code runs it: without those variables.
env -u ENV -u KRUZER_HOME sh -c "$helper" | jq -e '.Authorization | startswith("Bearer ")' >/dev/null \
  || die "scripts/mcp-headers.sh did not produce the header (is the portal deployed? make verify)"

config="$(jq -nc --arg url "$url" --arg helper "$helper" '{type: "http", url: $url, headersHelper: $helper}')"
if claude mcp get "$NAME" >/dev/null 2>&1; then
  claude mcp remove "$NAME" --scope user >/dev/null 2>&1 || true
fi
claude mcp add-json --scope user "$NAME" "$config" >/dev/null
log "Claude Code: MCP server '$NAME' → $url (user scope, token from $installed)"
log "Check it with: claude mcp get $NAME"
