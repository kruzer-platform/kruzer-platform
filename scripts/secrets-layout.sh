#!/usr/bin/env bash
# One-time move of ~/.kruzer/secrets/ (the layout before 2026-12-23) to the layout of
# plan §7 (D14), by each name's scope in platform/secret-stores/catalog.yaml:
#   shared → ~/.kruzer/shared/secrets/<name>
#   env    → ~/.kruzer/<env>/secrets/<name>: the entry's only environment, or local (the
#            values in the old folder were all local's)
# It prints names only and never overwrites: a file already at its destination is
# compared by content, and the old copy is removed only when they are identical. A file
# that is not a catalog name stays where it is, and the old folder with it.
# Usage: scripts/secrets-layout.sh   (idempotent; nothing to do once the old folder is gone)
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools yq jq
catalog_require_valid
umask 077

[ -d "$LEGACY_SECRETS_DIR" ] || { log "No $LEGACY_SECRETS_DIR: nothing to move"; exit 0; }

rows="$(catalog_rows)"
unknown="" conflict="" moved=0
for f in "$LEGACY_SECRETS_DIR"/* "$LEGACY_SECRETS_DIR"/.[!.]*; do
  [ -e "$f" ] || continue
  name="$(basename "$f")"
  row="$(awk -F'\t' -v n="$name" '$1 == n { print $2 "\t" $9; exit }' <<<"$rows")"
  if ! [[ $name =~ $PLAIN_NAME_RE ]] || [ -z "$row" ] || [ ! -f "$f" ] || [ -L "$f" ]; then
    unknown="$unknown $name"
    continue
  fi
  IFS=$'\t' read -r scope envs <<<"$row"
  if [ "$scope" = shared ]; then
    dir="$SHARED_SECRETS_DIR"
  else
    case ",$envs," in
      *,local,*) env=local ;;
      *)         env="${envs%%,*}" ;;
    esac
    dir="$KRUZER_HOME/$env/secrets"
  fi
  ensure_private_dir "$(dirname "$dir")"
  ensure_private_dir "$dir"
  dest="$dir/$name"
  if [ -e "$dest" ]; then
    if cmp -s "$f" "$dest"; then
      rm -f "$f"
      log "$name: already in ${dir#"$KRUZER_HOME"/} with the same content; old copy removed"
    else
      conflict="$conflict $name"
    fi
    continue
  fi
  mv "$f" "$dest"
  chmod 600 "$dest"
  moved=$((moved + 1))
  log "$name → ${dir#"$KRUZER_HOME"/}"
done

log "Moved $moved values (no value was shown)"
[ -z "$conflict" ] || warn "different values already at the destination, both kept (compare them, keep one, run again):$conflict"
[ -z "$unknown" ] || warn "not catalog names, left in $LEGACY_SECRETS_DIR (move or delete them by hand, then run again):$unknown"
[ -z "$conflict$unknown" ] || exit 1
rmdir "$LEGACY_SECRETS_DIR"
log "Removed the empty $LEGACY_SECRETS_DIR"
