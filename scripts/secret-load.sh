#!/usr/bin/env bash
# Loads one value of the catalog (platform/secret-stores/catalog.yaml) into ENV's secrets
# backend, without it passing through Git, a chat or the terminal output (plan §7, D14).
#   - provided values: the new value comes from FILE, a hidden prompt, or stdin (when
#     piped). It is saved on the Mac first (~/.kruzer/shared/secrets/<name> or
#     ~/.kruzer/<env>/secrets/<name>, mode 600), because the Mac is the source of truth;
#   - generated and issued values take no input: their file on the Mac is loaded again
#     (to bring a backend back to the Mac's value);
#   - then every backend key that holds the value is written, through the backend of
#     clusters/<env>/values.yaml (components.secretStores.backend);
#   - it never prints the value.
# Usage: ENV=<env> secret-load.sh <name> [file]
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq
require_env
catalog_require_valid
umask 077
require_private_secrets

NAME="${1:-}"
FILE="${2:-}"
names() { catalog_names | tr '\n' ' '; }
[ -n "$NAME" ] || die "usage: make secret-load ENV=$ENV NAME=<name> [FILE=<path>]   (names on $ENV: $(names))"
catalog_has "$NAME" || die "unknown NAME for $ENV (names on $ENV: $(names))"
source_kind="$(catalog_field "$NAME" 3)"
dest="$(secret_file "$NAME")"

if [ "$source_kind" = provided ]; then
  dir="$(dirname "$dest")"
  ensure_private_dir "$(dirname "$dir")"
  ensure_private_dir "$dir"
  tmp="$(mktemp "$dir/.$NAME.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  if [ -n "$FILE" ]; then
    [ -f "$FILE" ] || die "file not found: $FILE"
    cat "$FILE" > "$tmp"
  elif [ -t 0 ]; then
    printf 'Value for %s (input is hidden, Enter to finish): ' "$NAME" >&2
    IFS= read -rs value
    printf '\n' >&2
    printf '%s' "$value" > "$tmp"
    unset value
  else
    cat > "$tmp"
  fi
  [ -s "$tmp" ] || die "empty value: nothing loaded"
  chmod 600 "$tmp"
  mv "$tmp" "$dest"
  log "Saved $NAME on the Mac: $dest (600)"
else
  [ -z "$FILE" ] || die "$NAME is $source_kind: it takes no FILE (it is loaded again from $dest)"
  [ -s "$dest" ] || die "$NAME is $source_kind and $dest does not exist yet: run make up ENV=$ENV"
fi

name_keys="$(catalog_name_keys "$NAME")" || die "cannot read $NAME's keys from the catalog"
# shellcheck disable=SC2086  # one argument per key (plain names, checked by the catalog)
secrets_load_keys $name_keys
# A key shared with a value not on the Mac yet was skipped by the loader: say so here too.
loaded="" waiting=""
for key in $name_keys; do
  needs="$(key_missing_names "$key")" || die "cannot check $key's values on the Mac"
  if [ -n "$needs" ]; then waiting="$waiting $key"; else loaded="$loaded $key"; fi
done
[ -z "$loaded" ] || log "Loaded $NAME into $ENV (${loaded# }). The value was not shown."
[ -z "$waiting" ] || warn "Not loaded yet:${waiting} (each waits for the other values it holds, listed above; $NAME is saved on the Mac)"
[ -n "$FILE" ] && [ "$FILE" != "$dest" ] && warn "You can delete $FILE now: $dest is the copy every environment loads from."
warn_backup_stale
exit 0
