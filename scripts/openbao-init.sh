#!/usr/bin/env bash
# Initializes, unseals and configures OpenBao (plan §8, D4, D5). Idempotent.
#   init      → only if not initialized: 1 key share, output to ~/.kruzer/<env>/openbao-init.json (600)
#   unseal    → only if sealed
#   configure → KV v2 at secret/, Kubernetes auth, policies from Git, role for ESO
#   load      → every key of the catalog from the Mac's files, when it differs (plan §7)
# Usage: openbao-init.sh [unseal]   ("unseal" stops after unsealing)
#
# SECURITY: the unseal key and the root token never appear in output, logs or on a
# command line. They go from the init file through stdin into the pod (the key to
# `bao write sys/unseal key=-`, the token to the BAO_TOKEN variable of a shell).
# Values come from the Mac's files (~/.kruzer/{shared,<env>}/secrets/) and are piped the
# same way; this script generates nothing (scripts/secrets-generate.sh does, on the Mac).
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq
require_private_secrets
catalog_require_valid

export KUBECONFIG="$KUBECONFIG_FILE"
INIT_FILE="$OPENBAO_INIT_FILE"
NS="$OPENBAO_NS"
POD="$OPENBAO_POD"
MODE="${1:-all}"

bao()        { kubectl -n "$NS" exec -i "$POD" -- bao "$@"; }
bao_status() { kubectl -n "$NS" exec "$POD" -- bao status -format=json 2>/dev/null || true; }   # exits 2 while sealed
# bao_root (root shell in the pod, token through stdin) comes from lib.sh.

# --- Wait for the pod --------------------------------------------------------------
log "Waiting for OpenBao ($NS/$POD) to be running"
for _ in $(seq 60); do
  [ "$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.status.phase}' 2>/dev/null)" = Running ] \
    && [ -n "$(bao_status)" ] && break
  sleep 5
done
[ -n "$(bao_status)" ] || die "OpenBao is not answering (kubectl -n $NS get pods)"

# --- Init ------------------------------------------------------------------------------
if [ "$(bao_status | jq -r '.initialized')" != true ]; then
  [ -e "$INIT_FILE" ] && die "OpenBao is NOT initialized but $INIT_FILE exists: it belongs to another cluster. Move it away and run again (it is not overwritten)."
  log "Initializing OpenBao (1 key share; keys go to $INIT_FILE, never to the output)"
  ensure_private_dir "$ENV_HOME"
  tmp="$(umask 077; mktemp "$ENV_HOME/openbao-init.XXXXXX")"
  if ! kubectl -n "$NS" exec "$POD" -- bao operator init -key-shares=1 -key-threshold=1 -format=json > "$tmp" \
     || ! jq -e '.root_token and (.unseal_keys_b64 | length == 1)' "$tmp" >/dev/null; then
    rm -f "$tmp"
    die "bao operator init failed"
  fi
  chmod 600 "$tmp"
  mv "$tmp" "$INIT_FILE"
else
  log "OpenBao already initialized"
fi
[ -f "$INIT_FILE" ] || die "OpenBao is initialized but $INIT_FILE is missing: the keys are lost. Recreate the environment (make down && make up)."
chmod 600 "$INIT_FILE"

# --- Unseal ----------------------------------------------------------------------------
was_sealed=0
if [ "$(bao_status | jq -r '.sealed')" = true ]; then
  log "Unsealing OpenBao"
  jq -j '.unseal_keys_b64[0]' "$INIT_FILE" | bao write -format=json sys/unseal key=- >/dev/null
  [ "$(bao_status | jq -r '.sealed')" = false ] || die "unseal failed"
  was_sealed=1
fi
log "OpenBao unsealed"

# While OpenBao was sealed, ESO kept failing and backed off exponentially (up to
# ~16 min), ignoring refreshInterval. Once the store validates again, ask ESO to
# resync every ExternalSecret now (its documented force-sync annotation). This is an
# operational nudge like the unseal itself, not configuration: Argo CD ignores it.
resync_external_secrets() {
  kubectl get crd externalsecrets.external-secrets.io >/dev/null 2>&1 || return 0
  store_ready() { kubectl get clustersecretstore platform-secrets -o json 2>/dev/null | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' >/dev/null; }
  # A second make up does not force it either (OpenBao is no longer sealed): say how.
  # With this environment's kubeconfig, or it would run on whatever cluster the shell points at.
  local by_hand="ExternalSecrets may take ~16 min to resync on their own (lesson 0005). To force it: KUBECONFIG='$KUBECONFIG_FILE' kubectl annotate externalsecrets --all -A --overwrite \"force-sync=\$(date +%s)\""
  for _ in $(seq 24); do store_ready && break; sleep 5; done
  store_ready || { warn "ClusterSecretStore not Ready yet. $by_hand"; return 0; }
  log "Resyncing ExternalSecrets after the unseal"
  # After a VM stop, ESO's validating webhook can be down while its Deployment still shows
  # the old Ready status, so retry the write itself instead of waiting for that (lesson 0060).
  local err deadline=$((SECONDS + 180))
  until err="$(kubectl annotate externalsecrets --all -A --overwrite "force-sync=$(date +%s)" 2>&1 >/dev/null)"; do
    if ((SECONDS >= deadline)); then
      warn "could not force the resync: $(tail -n 1 <<<"$err")"
      warn "$by_hand"
      return 0
    fi
    sleep 5
  done
}
[ "$was_sealed" = 1 ] && resync_external_secrets
[ "$MODE" = unseal ] && exit 0

# --- Configure (idempotent) ---------------------------------------------------------------
log "Configuring: KV v2, Kubernetes auth, policies, ESO role"
mounts="$(bao_root 'bao secrets list -format=json' </dev/null)"
if ! jq -e 'has("secret/")' <<<"$mounts" >/dev/null; then
  bao_root 'bao secrets enable -path=secret -version=2 kv' </dev/null >/dev/null
fi

auths="$(bao_root 'bao auth list -format=json' </dev/null)"
if ! jq -e 'has("kubernetes/")' <<<"$auths" >/dev/null; then
  bao_root 'bao auth enable kubernetes' </dev/null >/dev/null
fi
# In-cluster: OpenBao validates tokens with its own service account (authDelegator).
bao_root 'bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443' </dev/null >/dev/null

# Policies: every platform/openbao/policies/<name>.hcl becomes policy <name>. Templated
# policies name the kubernetes auth mount by its accessor (KUBERNETES_ACCESSOR).
k8s_accessor="$(bao_root 'bao auth list -format=json' </dev/null | jq -r '."kubernetes/".accessor')"
[ -n "$k8s_accessor" ] && [ "$k8s_accessor" != null ] || die "no accessor for the kubernetes auth mount"
for policy in "$REPO_ROOT"/platform/openbao/policies/*.hcl; do
  name="$(basename "$policy" .hcl)"
  sed "s/KUBERNETES_ACCESSOR/$k8s_accessor/g" "$policy" | bao_root "bao policy write $name -" >/dev/null
done

# One role per ClusterSecretStore (phase 1 plan D7), each with only its own policy:
#   external-secrets          → store platform-secrets → platform_*: ESO's own account.
#   external-secrets-services → store service-secrets  → services_<namespace>_* and
#     services_shared_*: the `default` account of the namespace asking (phase 2 plan D13).
#     Any namespace may authenticate (this OpenBao has no namespace selector), and the
#     templated policy limits each one to its own path; the store itself only serves
#     namespaces labelled kruzer.io/service.
bao_root "bao write auth/kubernetes/role/external-secrets \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets \
  policies=external-secrets \
  token_ttl=15m token_max_ttl=1h" </dev/null >/dev/null
bao_root "bao write auth/kubernetes/role/external-secrets-services \
  bound_service_account_names=default \
  bound_service_account_namespaces='*' \
  policies=external-secrets-services \
  token_ttl=15m token_max_ttl=1h" </dev/null >/dev/null

# --- Load from the Mac (plan §7, D14): the Mac is the source of truth -------------------
# Every key whose values are all on the Mac is written when its content differs (by hash).
# Values are generated on the Mac (scripts/secrets-generate.sh), never here.
openbao_load

# --- Keys before D16 (2026-12-23): platform/<ns>/<name> and services/<ns>/<name> ---------
# Deleted only once no ExternalSecret names a key with / and every one is Ready on the
# flat keys, so the switch never leaves a Secret without its source.
legacy_paths() {   # legacy_paths <folder/>: every secret under it, recursively
  local entry entries
  entries="$(bao_root "bao kv list -mount=secret -format=json $1 2>/dev/null" </dev/null | jq -r '.[]?')" || entries=""
  while IFS= read -r entry; do   # read, not for ... in: no globbing on an entry like *
    [ -n "$entry" ] || continue
    # Entries reach a root shell below: only plain path parts (lesson 0035).
    [[ $entry =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/?$ ]] || { warn "Old key left alone, not a plain name, under $1"; continue; }
    case "$entry" in
      */) legacy_paths "$1$entry" ;;
      *)  printf '%s%s\n' "$1" "$entry" ;;
    esac
  done <<<"$entries"
}
prune_legacy() {
  local es old p
  old="$(legacy_paths platform/; legacy_paths services/)"
  [ -n "$old" ] || return 0
  es="$(kubectl get externalsecrets -A -o json 2>/dev/null)" || { warn "Old keys kept: cannot list ExternalSecrets"; return 0; }
  if jq -e '[.items[].spec | (.data[]?.remoteRef.key), (.dataFrom[]?.extract.key)] | any(. != null and contains("/"))' <<<"$es" >/dev/null; then
    log "Old keys kept ($(grep -c . <<<"$old")): some ExternalSecrets still read them"
    return 0
  fi
  if jq -e '.items | any(all(.status.conditions[]?; .type != "Ready" or .status != "True"))' <<<"$es" >/dev/null; then
    log "Old keys kept ($(grep -c . <<<"$old")): not every ExternalSecret is Ready on the flat keys yet"
    return 0
  fi
  for p in $old; do
    bao_root "bao kv metadata delete -mount=secret $p >/dev/null" </dev/null
  done
  log "Deleted $(grep -c . <<<"$old") old keys (before D16); every ExternalSecret reads the flat ones"
}
prune_legacy

log "OpenBao ready (root token and unseal key: $INIT_FILE)"
