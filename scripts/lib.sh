#!/usr/bin/env bash
# Shared helpers for every script. Source it; do not run it.
# Rule: never print secret values (keys, tokens, passwords) from any script.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV="${ENV:-local}"
CLUSTER_DIR="$REPO_ROOT/clusters/$ENV"
INFRA_CONFIG="$CLUSTER_DIR/infra.yaml"
PLATFORM_VALUES="$CLUSTER_DIR/values.yaml"

# Sensitive local material lives outside the repo (CLAUDE.md, security rule 7).
# Set but empty is a mistake (a variable that never got its value), not "use the default": a test
# meant for a scratch folder ran on the real one that way (lesson 0057).
[ -n "${KRUZER_HOME-unset}" ] || { echo "KRUZER_HOME is set but empty: unset it, or give it a path" >&2; exit 1; }
KRUZER_HOME="${KRUZER_HOME:-$HOME/.kruzer}"
ENV_HOME="$KRUZER_HOME/$ENV"
KUBECONFIG_FILE="$ENV_HOME/kubeconfig"
CLUSTER_FILE="$ENV_HOME/cluster.yaml"   # infra → platform contract (plan §1)

log()  { printf '\033[36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m✘\033[0m %s\n' "$*" >&2; exit 1; }

require_env() {
  [ -d "$CLUSTER_DIR" ] || die "environment '$ENV' not found (expected $CLUSTER_DIR)"
}

# Read a key from the infra or platform config of the current environment.
infra_cfg()  { require_env; yq -e "$1" "$INFRA_CONFIG"; }
values_cfg() { require_env; yq -e "$1" "$PLATFORM_VALUES"; }

# URL and slug of this repo, derived from github.owner + repo.name (the owner is written
# only in clusters/<env>/values.yaml). Optional argument: another values file.
platform_repo_url() {
  require_env
  yq -e '"git@github.com:" + .github.owner + "/" + .repo.name + ".git"' "${1:-$PLATFORM_VALUES}"
}
platform_repo_slug() { require_env; yq -e '.github.owner + "/" + .repo.name' "${1:-$PLATFORM_VALUES}"; }

# Read a key from the infra contract written by the infra layer.
cluster_cfg() {
  [ -f "$CLUSTER_FILE" ] || die "no cluster contract at $CLUSTER_FILE: run 'make infra-up ENV=$ENV' first"
  yq -e "$1" "$CLUSTER_FILE"
}

# https where the contract says the platform serves TLS, http where it does not (local has no key).
platform_scheme() {
  case "$(cluster_cfg '.tls // "false"')" in
    true)  echo https ;;
    false) echo http ;;
    *)     die "tls in $CLUSTER_FILE must be true or false" ;;
  esac
}

# HTTP code of an image manifest in the registry (200 = it exists). The gh token goes
# to curl through stdin, never on a command line. Needs gh with read:packages.
# Usage: registry_manifest_code <registry> <owner/name> <tag>
registry_manifest_code() {
  local registry=$1 slug=$2 tag=$3 token
  token="$(printf 'user = "x:%s"\n' "$(gh auth token)" \
    | curl -sf -K - "https://$registry/token?service=$registry&scope=repository:$slug:pull" | jq -r '.token // empty')" || token=""
  [ -n "$token" ] || { echo 000; return; }
  printf 'header = "Authorization: Bearer %s"\n' "$token" \
    | curl -s -o /dev/null -w '%{http_code}' -K - \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
        "https://$registry/v2/$slug/manifests/$tag"
}

# Private directory (700) for sensitive local material.
ensure_private_dir() { mkdir -p "$1"; chmod 700 "$1"; }

# --- OpenBao (the local secrets backend) ------------------------------------------
OPENBAO_NS=openbao
OPENBAO_POD=openbao-0
OPENBAO_INIT_FILE="$ENV_HOME/openbao-init.json"

# Runs a shell command in the OpenBao pod as root. The root token goes through stdin
# (first line), never on a command line; whatever the caller pipes in follows it.
bao_root() {
  { jq -r '.root_token' "$OPENBAO_INIT_FILE"; cat; } |
    kubectl -n "$OPENBAO_NS" exec -i "$OPENBAO_POD" -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"
}

# stdin: a token; stdout: a curl config line with its Authorization header. The builtin
# printf keeps the token off every command line (an external printf would show it in ps).
bearer_config() { local t; IFS= read -r -d '' t || true; printf 'header = "Authorization: Bearer %s"\n' "$t"; }

# --- The secrets catalog (plan §7, D14–D17, ADR 0024) ------------------------------------
# platform/secret-stores/catalog.yaml lists every value. The Mac is the source of truth:
# one file per value, mode 600, in ~/.kruzer/shared/secrets/ (scope shared) or
# ~/.kruzer/<env>/secrets/ (scope env). Clusters hold copies. The catalog is data: names
# are checked as plain names before they become a path or an argument (lesson 0035), and
# a generator is picked by name from a fixed set.
CATALOG="$REPO_ROOT/platform/secret-stores/catalog.yaml"
SHARED_SECRETS_DIR="$KRUZER_HOME/shared/secrets"
ENV_SECRETS_DIR="$ENV_HOME/secrets"
LEGACY_SECRETS_DIR="$KRUZER_HOME/secrets"   # the layout before 2026-12-23 (scripts/secrets-layout.sh)
LAST_BACKUP_FILE="$KRUZER_HOME/.last-backup"
PLAIN_NAME_RE='^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'

# One line per target, tab-separated: name scope source generator clusterWide key property
# fixed environments. fixed is k=v,k=v (or -); empty columns are - so read keeps the order.
catalog_rows() {
  # shellcheck disable=SC2016  # $s is a yq variable
  yq -r '.secrets[] as $s | $s.targets[] | [$s.name, $s.scope, $s.source, ($s.generator // "-"), ($s.clusterWide // false), .key, .property, ((.fixed // {}) | to_entries | map(.key + "=" + .value) | join(",") | select(. != "") // "-"), ($s.environments | join(","))] | @tsv' "$CATALOG"
}
# The rows of the values the current ENV uses.
catalog_env_rows() { catalog_rows | awk -F'\t' -v e="$ENV" '{ n = split($9, a, ","); for (i = 1; i <= n; i++) if (a[i] == e) { print; break } }'; }

# Prints one line per problem in the catalog; prints nothing when it is valid.
catalog_problems() {
  local rows dup name scope source gen cw key prop fixed envs part e parts
  rows="$(catalog_rows)" || { echo "catalog: cannot read $CATALOG"; return; }
  [ -n "$rows" ] || { echo "catalog: no entries"; return; }
  dup="$(yq -r '.secrets[].name' "$CATALOG" | sort | uniq -d)"
  [ -z "$dup" ] || echo "catalog: names listed twice: $(tr '\n' ' ' <<<"$dup")"
  dup="$(cut -f6,7 <<<"$rows" | sort | uniq -d | tr '\t' '.')"
  [ -z "$dup" ] || echo "catalog: key fields written by two values: $(tr '\n' ' ' <<<"$dup")"
  yq -e '.secrets[] | select((.targets | length) == 0 or (.environments | length) == 0)' "$CATALOG" >/dev/null 2>&1 &&
    echo "catalog: an entry has no targets or no environments"
  while IFS=$'\t' read -r name scope source gen cw key prop fixed envs; do
    [[ $name =~ $PLAIN_NAME_RE ]] || echo "catalog: name '$name' is not a plain name"
    [[ $prop =~ $PLAIN_NAME_RE ]] || echo "catalog: $name: property '$prop' is not a plain name"
    case "$scope" in shared|env) ;; *) echo "catalog: $name: scope '$scope' is not shared or env" ;; esac
    case "$source:$gen" in
      provided:-|issued:-|generated:password|generated:token|generated:litellm-key|generated:demo) ;;
      *) echo "catalog: $name: source '$source' with generator '$gen' (generators: password token litellm-key demo, only for source generated)" ;;
    esac
    for e in ${envs//,/ }; do [[ $e =~ $PLAIN_NAME_RE ]] || echo "catalog: $name: environment '$e' is not a plain name"; done
    case "$key" in
      platform_*_*|services_*_*) ;;
      *) echo "catalog: $name: key '$key' is not platform_<namespace>_<name> or services_<namespace>_<name>" ;;
    esac
    IFS=_ read -ra parts <<<"$key"   # no word splitting on spaces, no globbing
    for part in "${parts[@]}"; do [[ $part =~ $PLAIN_NAME_RE ]] || echo "catalog: $name: key '$key' has a part that is not a plain name"; done
    [[ $key == *__* || $key == _* || $key == *_ ]] && echo "catalog: $name: key '$key' has an empty part"
    [[ $key == services_shared_* && $cw != true ]] && echo "catalog: $name: $key is readable by every service namespace, so the entry must say clusterWide: true"
    [[ $cw == true && $key == services_* && $key != services_shared_* ]] && echo "catalog: $name: clusterWide values go to services_shared_*, not $key"
    if [ "$fixed" != - ]; then
      for part in ${fixed//,/ }; do
        [[ ${part%%=*} =~ $PLAIN_NAME_RE && ${part#*=} =~ $PLAIN_NAME_RE && $part == *=* ]] ||
          echo "catalog: $name: fixed fields of $key must be plain names"
      done
    fi
  done <<<"$rows"
}
catalog_require_valid() {
  local problems
  problems="$(catalog_problems)"
  [ -z "$problems" ] || die "invalid catalog ($CATALOG):"$'\n'"$problems"
}

# Names the current ENV uses, optionally of one source.
catalog_names() { catalog_env_rows | awk -F'\t' -v s="${1:-}" 's == "" || $3 == s { print $1 }' | awk '!seen[$0]++'; }
# Captured first: grep -q after a pipe can SIGPIPE its writer under pipefail (lesson 0003).
catalog_has()   { local names; [[ $1 =~ $PLAIN_NAME_RE ]] && names="$(catalog_names)" && grep -qxF -- "$1" <<<"$names"; }
catalog_field() { catalog_env_rows | awk -F'\t' -v n="$1" -v c="$2" '$1 == n { print $c; exit }'; }   # catalog_field <name> <column>
catalog_keys()  { catalog_env_rows | cut -f6 | sort -u; }
# The keys one name writes to.
catalog_name_keys() { catalog_env_rows | awk -F'\t' -v n="$1" '$1 == n { print $6 }' | sort -u; }

# The Mac's file of a value (by scope). The name must be a catalog name.
secret_file() {
  catalog_has "$1" || die "unknown secret name '$1' for $ENV"
  case "$(catalog_field "$1" 2)" in
    shared) printf '%s/%s\n' "$SHARED_SECRETS_DIR" "$1" ;;
    env)    printf '%s/%s\n' "$ENV_SECRETS_DIR" "$1" ;;
  esac
}

# The names whose file is missing or empty for the key's fields (one per line).
key_missing_names() {
  local name
  for name in $(catalog_env_rows | awk -F'\t' -v k="$1" '$6 == k { print $1 }'); do
    [ -s "$(secret_file "$name")" ] || echo "$name"
  done
}

# The JSON payload of one backend key, built from the Mac's files: one field per value,
# plus the fixed fields; keys sorted, so the same values always give the same bytes.
# Values are read by jq from the files (--rawfile), never passed as arguments (ps). The
# payload goes to stdout: pipe it to a backend or a hash, never to the terminal.
key_payload() {
  # shellcheck disable=SC2016  # $pN, $vN, $fN and $gN are jq variables
  local key=$1 rows args=() filter='{}' i=0 name prop fixed kv
  # Read the rows first: a failure inside a process substitution would not stop set -e (lesson 0039).
  rows="$(catalog_env_rows | awk -F'\t' -v k="$key" '$6 == k { print $1 "\t" $7 "\t" $8 }')"
  [ -n "$rows" ] || die "no catalog value writes key '$key' on $ENV"
  while IFS=$'\t' read -r name prop fixed; do
    # Field names are jq arguments too (--arg), so the catalog never becomes jq code (lesson 0035).
    args+=(--arg "p$i" "$prop" --rawfile "v$i" "$(secret_file "$name")")
    filter="$filter + {(\$p$i): \$v$i}"
    if [ "$fixed" != - ]; then
      for kv in ${fixed//,/ }; do
        args+=(--arg "f$i" "${kv%%=*}" --arg "g$i" "${kv#*=}")
        filter="$filter + {(\$f$i): \$g$i}"
        i=$((i + 1))
      done
    fi
    i=$((i + 1))
  done <<<"$rows"
  jq -n -cjS "${args[@]}" "$filter"
}

# Generates one value with a generator of the fixed set; any other name fails.
generate_value() {
  case "$1" in
    password)    openssl rand -base64 24 | tr -d '\n' ;;
    token)       openssl rand -hex 32 | tr -d '\n' ;;
    litellm-key) printf 'sk-%s' "$(openssl rand -hex 24)" ;;   # LiteLLM keys start with sk-
    demo)        printf 'hello-from-kruzer-%s' "$(openssl rand -hex 4)" ;;
    *)           die "unknown generator '$1' (generators: password token litellm-key demo)" ;;
  esac
}

# Refuses secrets files or folders that others can read (files 600, folders 700), and the
# old layout. Prints names only.
# Octal permissions of a path. GNU's stat first: GNU reads BSD's -f as --file-system and
# prints to stdout before failing, while BSD's stat rejects -c with no output (lesson 0002).
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

require_private_secrets() {
  local bad
  [ ! -e "$LEGACY_SECRETS_DIR" ] || die "$LEGACY_SECRETS_DIR is the old layout: run scripts/secrets-layout.sh once (it moves each value to shared/ or <env>/)"
  [ -d "$KRUZER_HOME" ] || return 0
  # find does not follow links: a linked home, <env> or shared folder would hide what is below.
  [ ! -L "$KRUZER_HOME" ] || die "$KRUZER_HOME must be a folder, not a symlink"
  bad="$(find "$KRUZER_HOME" -mindepth 1 -maxdepth 1 -type l -print)"
  [ -z "$bad" ] || die "no symlinks at the top of $KRUZER_HOME; fix these: $(tr '\n' ' ' <<<"$bad")"
  bad="$(find "$KRUZER_HOME" \( -path '*/secrets' -o -path '*/secrets/*' \) \( \( -type f ! -perm 600 \) -o \( -type d ! -perm 700 \) -o -type l \) -print)"
  [ -z "$bad" ] || die "secrets files must be mode 600 and their folders 700, and no symlinks; fix these: $(tr '\n' ' ' <<<"$bad")"
}

# Warns when a secrets file changed after the last make home-backup (names only).
warn_backup_stale() {
  local newer
  if [ ! -f "$LAST_BACKUP_FILE" ]; then
    warn "no backup of $KRUZER_HOME yet: run make home-backup FILE=<path outside the Mac>"
    return 0
  fi
  newer="$(find "$KRUZER_HOME" -path '*/secrets/*' -type f -newer "$LAST_BACKUP_FILE" -print 2>/dev/null)"
  [ -z "$newer" ] || warn "secrets changed after the last backup: $(tr '\n' ' ' <<<"${newer//$KRUZER_HOME\//}")— run make home-backup FILE=<path>"
}

# The backend of the current ENV (clusters/<env>/values.yaml).
secrets_backend() {
  local b
  b="$(values_cfg '.components.secretStores.backend')"
  case "$b" in openbao|gcpsm) printf '%s\n' "$b" ;; *) die "unknown secrets backend '$b' (openbao, gcpsm)" ;; esac
}

# --- Loading into OpenBao (local) -----------------------------------------------------
# Writes one key from the Mac's files when its content differs (compared by hash, never
# shown). bao kv put with - reads the JSON object from stdin.
# Logs and returns non-zero on its own: it is called in a condition, where set -e is off.
openbao_load_key() {
  local key=$1 want have
  want="$(key_payload "$key" | shasum -a 256 | cut -d' ' -f1)" || return 1
  have="$(bao_root "bao kv get -mount=secret -format=json $key 2>/dev/null" </dev/null | jq -cjS '.data.data // empty' | shasum -a 256 | cut -d' ' -f1)" || have=""
  if [ "$want" = "$have" ]; then
    log "OpenBao: $key kept"
    return 0
  fi
  key_payload "$key" | bao_root "bao kv put -mount=secret $key - >/dev/null" || return 1
  log "OpenBao: $key written"
}

# Loads every key of the current ENV whose values are all on the Mac; reports the rest.
# Usage: openbao_load [key...]   (no key: every key of the catalog)
openbao_load() {
  local key missing keys
  catalog_require_valid   # keys reach a root shell in the pod (lesson 0035)
  keys="${*:-$(catalog_keys)}"
  for key in $keys; do
    missing="$(key_missing_names "$key")"
    if [ -n "$missing" ]; then
      warn "OpenBao: $key not loaded, missing on the Mac: $(tr '\n' ' ' <<<"$missing")"
      continue
    fi
    openbao_load_key "$key" || die "OpenBao: could not write $key (is it unsealed? make unseal ENV=$ENV)"
  done
}

# --- Loading, by backend --------------------------------------------------------------
# Writes the given keys (all of the catalog when none) into ENV's backend. gcpsm's loader
# lives in infra/gke/ because gcloud is only used there (spec criterion 3).
secrets_load_keys() {
  local backend
  backend="$(secrets_backend)"   # captured first: a die inside case "$(...)" would not stop us (lesson 0039)
  case "$backend" in
    openbao)
      export KUBECONFIG="$KUBECONFIG_FILE"
      [ -f "$OPENBAO_INIT_FILE" ] || die "OpenBao is not initialized ($OPENBAO_INIT_FILE missing): run make up ENV=$ENV first"
      openbao_load "$@" ;;
    gcpsm)
      "$REPO_ROOT/infra/gke/secrets-load.sh" "$@" ;;
  esac
}

require_tools() {
  local missing=() t
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (see README → Requirements)"
}
