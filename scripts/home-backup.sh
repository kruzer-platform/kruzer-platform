#!/usr/bin/env bash
# Encrypted backup of ~/.kruzer/ (GKE plan §7, D14). The Mac holds every secret of every
# environment, so losing it loses all of them.
#   backup FILE        tar of ~/.kruzer/ streamed straight into age with a passphrase: no
#                      plaintext archive touches the disk. Writes ~/.kruzer/.last-backup.
#   restore-test FILE  decrypts into a private temporary folder, compares every file's path,
#                      mode and SHA-256 with ~/.kruzer/, prints only names that differ, and
#                      deletes the folder (also on error or Ctrl-C).
#   restore FILE       restores into a ~/.kruzer/ that does not exist yet; refuses otherwise.
# The passphrase is typed at age's prompt (long and random: let age generate it, keep it in
# a password manager, never on the Mac). No file content is ever printed.
# Usage: scripts/home-backup.sh backup|restore-test|restore FILE
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools age tar shasum
umask 077

MODE="${1:-}"
FILE="${2:-}"
[ -n "$FILE" ] || die "usage: make home-backup|home-restore-test|home-restore FILE=<path>"
HOME_PARENT="$(dirname "$KRUZER_HOME")"
HOME_NAME="$(basename "$KRUZER_HOME")"

# path mode sha256, one line per file; folders as path mode -. Relative to the root given.
manifest() {
  # Below the top folder (its mode is checked on its own: home_mode_ok); stat -f is BSD,
  # stat -c GNU (lesson 0002).
  (cd "$1" && find . -mindepth 1 \( -type f -o -type d \) ! -path ./.last-backup -print | LC_ALL=C sort | while IFS= read -r p; do
    mode="$(stat -f '%Lp' "$p" 2>/dev/null || stat -c '%a' "$p")"
    [[ $mode =~ ^[0-7]{3,4}$ ]] || { echo "cannot read the mode of $p" >&2; exit 1; }
    if [ -d "$p" ]; then
      printf '%s %s -\n' "$p" "$mode"
    else
      printf '%s %s %s\n' "$p" "$mode" "$(shasum -a 256 < "$p" | cut -d' ' -f1)"
    fi
  done)
}

# ~/.kruzer itself must be private (700): the archive's top folder carries no checked mode.
home_mode_ok() { [ "$(stat -f '%Lp' "$KRUZER_HOME" 2>/dev/null || stat -c '%a' "$KRUZER_HOME")" = 700 ]; }

case "$MODE" in
  backup)
    [ -d "$KRUZER_HOME" ] || die "no $KRUZER_HOME to back up"
    home_mode_ok || die "$KRUZER_HOME must be mode 700 (chmod 700 $KRUZER_HOME)"
    case "$(cd "$(dirname "$FILE")" 2>/dev/null && pwd -P)/" in
      "$(cd "$KRUZER_HOME" && pwd -P)"/*) die "the backup must not be inside $KRUZER_HOME" ;;
    esac
    [ ! -e "$FILE" ] || die "$FILE exists: choose a new name (a backup is never overwritten)"
    log "Encrypting $KRUZER_HOME into $FILE (age asks for the passphrase; let it generate one and keep it in your password manager)"
    tmp="$FILE.partial"
    [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || die "$tmp exists: remove it first (it is never followed or overwritten)"
    trap 'rm -f "$tmp"' EXIT
    tar -C "$HOME_PARENT" -cf - "$HOME_NAME" | age -p -o "$tmp" || die "backup failed: nothing written"
    mv "$tmp" "$FILE"
    trap - EXIT
    touch "$LAST_BACKUP_FILE"
    log "Backup written: $FILE ($(wc -c < "$FILE" | tr -d ' ') bytes, encrypted). Next: make home-restore-test FILE=$FILE"
    ;;
  restore-test)
    [ -f "$FILE" ] || die "no backup at $FILE"
    [ -d "$KRUZER_HOME" ] || die "no $KRUZER_HOME to compare with (to restore it: make home-restore FILE=$FILE)"
    home_mode_ok || die "$KRUZER_HOME must be mode 700 (chmod 700 $KRUZER_HOME)"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/kruzer-restore-test.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT INT TERM
    mkdir "$tmp/home"
    # The archive holds one top folder (~/.kruzer); its contents go straight into home/.
    age -d "$FILE" | tar -C "$tmp/home" --strip-components 1 -xpf - || die "could not decrypt or unpack $FILE"
    want="$(manifest "$KRUZER_HOME")" || die "cannot read $KRUZER_HOME"
    got="$(manifest "$tmp/home")" || die "cannot read the restored copy"
    if [ "$want" = "$got" ]; then
      log "Restore test OK: every file identical ($(grep -c ' [0-9a-f]\{64\}$' <<<"$want") files, paths, modes and SHA-256)"
    else
      diffs="$(diff <(cut -d' ' -f1 <<<"$want" | sort -u) <(cut -d' ' -f1 <<<"$got" | sort -u) | grep '^[<>]' || true)"
      changed="$(join <(sort <<<"$want") <(sort <<<"$got") 2>/dev/null | awk '$2 != $4 || $3 != $5 { print $1 }' || true)"
      die "the backup differs from $KRUZER_HOME (names only; < only here, > only in the backup):"$'\n'"$diffs"$'\n'"changed: $(tr '\n' ' ' <<<"$changed")"
    fi
    ;;
  restore)
    [ -f "$FILE" ] || die "no backup at $FILE"
    [ ! -e "$KRUZER_HOME" ] || die "$KRUZER_HOME exists: restore only into a home without it (move it away first)"
    mkdir -p "$HOME_PARENT"
    mkdir -m 700 "$KRUZER_HOME"
    if ! age -d "$FILE" | tar -C "$KRUZER_HOME" --strip-components 1 -xpf -; then
      die "could not decrypt or unpack $FILE ($KRUZER_HOME is incomplete: delete it before trying again)"
    fi
    chmod 700 "$KRUZER_HOME"
    require_private_secrets
    log "Restored $KRUZER_HOME from $FILE; secrets files 600, folders 700"
    ;;
  *) die "usage: scripts/home-backup.sh backup|restore-test|restore FILE" ;;
esac
