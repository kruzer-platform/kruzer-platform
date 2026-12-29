#!/usr/bin/env bash
# Infra layer, provider "gke": loads secrets from the Mac into GCP Secret Manager (plan §7,
# D15). The secrets themselves (no versions) come from Terraform's foundation module; this
# only writes their values, which never pass through Terraform.
#   - each key's payload is a JSON object built from the Mac's files (key_payload, lib.sh);
#   - it is compared by SHA-256 with the latest version, read straight into shasum; a new
#     version is added only when they differ, through --data-file=- on stdin (never an
#     argument: arguments show in ps and in shell history);
#   - after each key (written or not), every enabled version but the latest is destroyed, so
#     each secret keeps one active (billed) version;
#   - the ExternalSecrets that read a changed key are resynced (ESO may be in its backoff
#     after a missing value or binding, lesson 0005).
# No value is ever printed. Usage: ENV=<env> infra/gke/secrets-load.sh [key...]
#   (no key: every key of the catalog that ENV uses)
# shellcheck source=infra/gke/gke.sh
source "$(dirname "$0")/gke.sh"
require_tools shasum
catalog_require_valid
umask 077
require_private_secrets

all_keys="$(catalog_keys)"
keys="${*:-$all_keys}"
for key in $keys; do
  grep -qxF -- "$key" <<<"$all_keys" || die "'$key' is not a catalog key of $ENV"
done

sha() { shasum -a 256 | cut -d' ' -f1; }
latest_sha() {   # the hash of the latest version's payload, or of nothing when there is none
  gcloud secrets versions access latest --secret "$1" --project "$PROJECT" 2>/dev/null | sha
}
# Destroys every enabled version but the latest (each is billed).
prune_versions() {
  local key=$1 latest v versions
  latest="$(gcloud secrets versions describe latest --secret "$key" --project "$PROJECT" --format='value(name)')"
  latest="${latest##*/}"
  [[ $latest =~ ^[0-9]+$ ]] || die "$key: cannot read its latest version"
  # Captured first: a failed list inside for ... in $(...) would just prune nothing (lesson 0039).
  versions="$(gcloud secrets versions list "$key" --project "$PROJECT" --filter='state=ENABLED' --format='value(name)')" ||
    { warn "$key: cannot list its versions (none pruned; the next load retries)"; return 0; }
  for v in $versions; do
    v="${v##*/}"
    [[ $v =~ ^[0-9]+$ ]] || continue
    [ "$v" = "$latest" ] && continue
    gcloud secrets versions destroy "$v" --secret "$key" --project "$PROJECT" --quiet >/dev/null 2>&1 ||
      warn "$key: could not destroy version $v (it keeps costing; the next load retries)"
  done
}

written="" kept=0 skipped=""
for key in $keys; do
  absent="$(key_missing_names "$key")"
  if [ -n "$absent" ]; then
    skipped="$skipped $key"
    warn "Secret Manager: $key not loaded, missing on the Mac: $(tr '\n' ' ' <<<"$absent")(make secret-load ENV=$ENV NAME=<name>)"
    continue
  fi
  want="$(key_payload "$key" | sha)"
  if [ "$want" = "$(latest_sha "$key")" ]; then
    kept=$((kept + 1))
  else
    out="$(key_payload "$key" | gcloud secrets versions add "$key" --data-file=- --project "$PROJECT" 2>&1 >/dev/null)" ||
      die "Secret Manager: could not add a version to $key (does it exist? make infra-up ENV=$ENV): ${out//$'\n'/ }"
    [ "$want" = "$(latest_sha "$key")" ] || die "Secret Manager: $key does not hold the Mac's value after the write"
    written="$written $key"
    log "Secret Manager: $key written"
  fi
  prune_versions "$key"
done
log "Secret Manager ($ENV): $(wc -w <<<"$written" | tr -d ' ') written, $kept unchanged, $(wc -w <<<"$skipped" | tr -d ' ') not loaded (no value was shown)"

# Resync the ExternalSecrets that read a changed key, so the change arrives now and not after
# ESO's backoff or refreshInterval. Skipped before the cluster or ESO exist.
if [ -n "$written" ] && [ -f "$KUBECONFIG_FILE" ] && k get crd externalsecrets.external-secrets.io >/dev/null 2>&1; then
  changed="$(tr ' ' '\n' <<<"$written" | jq -Rsc 'split("\n") | map(select(. != ""))')"
  targets="$(k get externalsecrets -A -o json | jq -r --argjson keys "$changed" '.items[]
    | select([.spec | (.data[]?.remoteRef.key), (.dataFrom[]?.extract.key)] | any(. as $k | $keys | index($k)))
    | "\(.metadata.namespace) \(.metadata.name)"')"
  while read -r ns name; do
    [ -n "$ns" ] || continue
    k -n "$ns" annotate externalsecret "$name" --overwrite "force-sync=$(date +%s)" >/dev/null
  done <<<"$targets"
  log "Resynced $(grep -c . <<<"$targets" || true) ExternalSecrets that read a changed key"
fi
warn_backup_stale
