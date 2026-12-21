#!/usr/bin/env bash
# Initializes, unseals and configures OpenBao (plan §8, D4, D5). Idempotent.
#   init      → only if not initialized: 1 key share, output to ~/.kruzer/<env>/openbao-init.json (600)
#   unseal    → only if sealed
#   configure → KV v2 at secret/, Kubernetes auth, policies from Git, role for ESO
#   seed      → only paths that don't exist yet (never overwrites a value)
# Usage: openbao-init.sh [unseal]   ("unseal" stops after unsealing)
#
# SECURITY: the unseal key and the root token never appear in output, logs or on a
# command line. They go from the init file through stdin into the pod (the key to
# `bao write sys/unseal key=-`, the token to the BAO_TOKEN variable of a shell).
# Seed values are generated with openssl and piped the same way.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq openssl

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
  # shellcheck disable=SC2016  # the command is printed, not run
  local by_hand='ExternalSecrets may take ~16 min to resync on their own (lesson 0005). To force it: kubectl annotate externalsecrets --all -A --overwrite "force-sync=$(date +%s)"'
  for _ in $(seq 24); do store_ready && break; sleep 5; done
  store_ready || { warn "ClusterSecretStore not Ready yet. $by_hand"; return 0; }
  log "Resyncing ExternalSecrets after the unseal"
  # After a VM stop, ESO's validating webhook can be down while its Deployment still shows
  # the old Ready status, so retry the write itself instead of waiting for that (lesson 0038).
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
#   external-secrets          → store platform-secrets → platform/*: ESO's own account.
#   external-secrets-services → store service-secrets  → services/<namespace>/* and
#     services/shared/*: the `default` account of the namespace asking (phase 2 plan D13).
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

# --- Seed (only missing paths; values never printed) ----------------------------------------
seed() {   # seed <path> <key> <value-generator>; extra fixed fields via SEED_EXTRA
  local path=$1 key=$2 gen=$3
  if bao_root "bao kv metadata get -mount=secret $path" </dev/null >/dev/null 2>&1; then
    log "Seed: secret/$path already exists (kept)"
    return
  fi
  log "Seed: creating secret/$path"
  "$gen" | bao_root "bao kv put -mount=secret $path ${SEED_EXTRA:-} $key=-" >/dev/null
}
random_password() { openssl rand -base64 24 | tr -d '\n'; }
demo_message()    { printf 'hello-from-openbao-%s' "$(openssl rand -hex 4)"; }
random_token()    { openssl rand -hex 32 | tr -d '\n'; }
litellm_key()     { printf 'sk-%s' "$(openssl rand -hex 24)"; }   # LiteLLM keys start with sk-

SEED_EXTRA="admin-user=admin" seed platform/monitoring/grafana-admin admin-password random_password
seed platform/demo/example message demo_message
# The portal (phase 1): its Postgres credentials (CloudNativePG creates the role with
# them) and the static token MCP clients use (plan D8).
SEED_EXTRA="username=backstage" seed platform/backstage/postgres password random_password
seed platform/backstage/mcp-token token random_token
# LiteLLM (phase 2): its Postgres credentials (hex: the password goes inside a URL) and
# the master key (LiteLLM keys must start with sk-).
SEED_EXTRA="username=litellm" seed platform/litellm/postgres password random_token
seed platform/litellm/master-key key litellm_key

# Each agent's virtual key, at every path that needs it (phase 2 plan Q8): LiteLLM's (the
# key-sync Job), the sandboxes' namespace and the runtime's. Generated once and written to
# all of them; a path that is missing later gets a copy, never a new value, so the copies
# never diverge (make verify compares them by hash).
seed_shared() {   # seed_shared <key> <value-generator> <path>...
  local key=$1 gen=$2 path have="" todo=""
  shift 2
  # Plain strings, not arrays: an empty array fails under set -u in bash 3.2 (lesson 0001).
  for path in "$@"; do
    if bao_path_exists "$path"; then [ -n "$have" ] || have=$path; else todo="$todo $path"; fi
  done
  if [ -z "$todo" ]; then log "Seed: secret/$1 and its copies already exist (kept)"; return; fi
  for path in $todo; do
    if [ -n "$have" ]; then
      log "Seed: copying secret/$have to secret/$path"
      bao_root "bao kv get -mount=secret -field=$key $have" </dev/null | bao_root "bao kv put -mount=secret $path $key=-" >/dev/null
    else
      log "Seed: creating secret/$path"
      have=$path
      "$gen" | bao_root "bao kv put -mount=secret $path $key=-" >/dev/null
    fi
  done
}
# Read the list first: a failing yq inside a process substitution would not stop set -e.
agents="$(yq -r '.agents[].name' "$REPO_ROOT/platform/litellm/values.yaml")"
[ -n "$agents" ] || die "no agents in platform/litellm/values.yaml"
for agent in $agents; do
  seed_shared key litellm_key "platform/litellm/keys/$agent" "services/agent-runs/litellm-$agent" "services/kruzer-agent-runtime/litellm-$agent"
done
# The platform MCP's other two static tokens (ADR 0011, phase 2 T8): the portal reads them
# from platform/backstage/*, and each holder from its own namespace's path (plan D13).
# mcp-agents: the sandboxes (meant read-only; plan D8). mcp-runtime: the agent runtime.
seed_shared token random_token platform/backstage/mcp-agents-token services/agent-runs/mcp-token
seed_shared token random_token platform/backstage/mcp-runtime-token services/kruzer-agent-runtime/mcp-token

# --- Provided values (plan §7): re-seed from ~/.kruzer/secrets/ when missing -------------
# OpenBao is recreated with the VM; the local copies made by `make secret-load` survive.
# A value that was never provided is not an error: the components that need it stay
# Degraded until it is loaded, and this says how.
while read -r name paths _; do
  absent=0
  for path in ${paths//,/ }; do bao_path_exists "$path" || absent=1; done
  if [ "$absent" = 0 ]; then
    log "Provided: $name already in OpenBao (kept)"
  elif [ -s "$SECRETS_DIR/$name" ]; then
    log "Provided: re-seeding $name from $SECRETS_DIR/$name"
    openbao_put_provided "$name"
  else
    warn "Provided: $name is not loaded yet. See docs/getting-started.md, then: make secret-load NAME=$name"
  fi
done <<<"$PROVIDED_SECRETS"

log "OpenBao ready (root token and unseal key: $INIT_FILE)"
