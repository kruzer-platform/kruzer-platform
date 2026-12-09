#!/usr/bin/env bash
# Points components.backstage.image.tag (clusters/<env>/values.yaml) to a portal image
# that really exists (plan D10). Nobody types or completes a commit SHA by hand: it
# comes from the CI run that published the image, and GHCR must confirm the manifest.
#   no argument → the latest main commit whose "ci" run published the image;
#   <sha>       → that commit (full SHA), checked the same way.
# Needs gh authenticated with read:packages (docs/getting-started.md).
# Usage: portal-bump.sh [sha]
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools gh jq yq curl

OWNER="$(values_cfg '.github.owner')"
REGISTRY="$(values_cfg '.registry')"
IMAGE_REPO="$(values_cfg '.components.backstage.image.repository')"
SLUG="$OWNER/$IMAGE_REPO"
current="$(values_cfg '.components.backstage.image.tag')"

if [ -n "${1:-}" ]; then
  sha=$1
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "give the full 40-character commit SHA, not '$sha'"
else
  # The latest successful ci run on main whose publish job succeeded.
  sha=""
  while read -r run head; do
    if gh run view "$run" --repo "$SLUG" --json jobs \
         --jq '.jobs[] | select(.name | test("Publish")) | .conclusion' | grep -qx success; then
      sha=$head; break
    fi
  done < <(gh run list --repo "$SLUG" --branch main --workflow ci --status success --limit 10 \
             --json databaseId,headSha --jq '.[] | "\(.databaseId) \(.headSha)"')
  [ -n "$sha" ] || die "no successful ci run on $SLUG main published an image"
fi

# GHCR must have the manifest. The token goes from gh to curl through stdin.
token="$(printf 'user = "x:%s"\n' "$(gh auth token)" \
  | curl -sf -K - "https://$REGISTRY/token?service=$REGISTRY&scope=repository:$SLUG:pull" | jq -r '.token // empty')" \
  || die "could not get a registry token (gh needs the read:packages scope)"
code="$(printf 'header = "Authorization: Bearer %s"\n' "$token" \
  | curl -s -o /dev/null -w '%{http_code}' -K - \
      -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
      "https://$REGISTRY/v2/$SLUG/manifests/$sha")"
unset token
[ "$code" = 200 ] || die "$REGISTRY/$SLUG:$sha does not exist (HTTP $code): nothing changed"

if [ "$sha" = "$current" ]; then
  log "Portal already at $sha"
  exit 0
fi
# Replace only that line: yq -i would reformat the whole hand-written file (comments,
# blank lines). The current tag is unique in the file (40 hex characters).
[ "$(grep -c "tag: $current" "$PLATFORM_VALUES")" = 1 ] || die "the current tag is not exactly once in $PLATFORM_VALUES"
tmp="$(mktemp "${TMPDIR:-/tmp}/values.XXXXXX")"
sed "s/tag: $current/tag: $sha/" "$PLATFORM_VALUES" > "$tmp" && cat "$tmp" > "$PLATFORM_VALUES" && rm -f "$tmp"
[ "$(values_cfg '.components.backstage.image.tag')" = "$sha" ] || die "the tag was not updated"
log "Portal image: $REGISTRY/$SLUG:${current:0:7} → ${sha:0:7} (verified in $REGISTRY). Commit it in a PR."
