#!/usr/bin/env bash
# Generates on the Mac every missing generated value of ENV (plan §7, D14): one file per
# value in ~/.kruzer/<env>/secrets/ (scope env) or ~/.kruzer/shared/secrets/ (scope shared),
# mode 600, created with openssl through a generator of the fixed set in lib.sh. It never
# replaces an existing value, and it prints names only. make up runs it before the platform.
# Usage: ENV=<env> scripts/secrets-generate.sh
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools yq jq openssl
require_env
catalog_require_valid
umask 077
require_private_secrets

names="$(catalog_names generated)"
created=0 kept=0
for name in $names; do
  file="$(secret_file "$name")"
  if [ -s "$file" ]; then
    kept=$((kept + 1))
    continue
  fi
  gen="$(catalog_field "$name" 4)"
  dir="$(dirname "$file")"
  ensure_private_dir "$(dirname "$dir")"
  ensure_private_dir "$dir"
  tmp="$(mktemp "$dir/.$name.XXXXXX")"
  if ! generate_value "$gen" > "$tmp" || [ ! -s "$tmp" ]; then
    rm -f "$tmp"
    die "could not generate $name"
  fi
  chmod 600 "$tmp"
  mv "$tmp" "$file"
  created=$((created + 1))
  log "Generated $name (${dir#"$KRUZER_HOME"/})"
done
log "Generated values of $ENV: $created created, $kept kept (no value was shown)"
warn_backup_stale
