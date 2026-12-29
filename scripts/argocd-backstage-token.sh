#!/usr/bin/env bash
# Issues the API token of Argo CD's read-only local account "backstage" (phase 1 plan §8,
# T10), saves it on the Mac (catalog name argocd-backstage-token, issued: GKE plan §7) and
# loads it into the environment's secrets backend. Idempotent: a token on the Mac that
# this Argo CD still accepts is kept (it never rotates on its own; to rotate it, delete
# the file and run make up). A new cluster rejects the old token, so it gets a new one.
# Called by bootstrap.sh once Argo CD is synced: the account only exists after Argo CD
# applied platform/argocd/values.yaml.
# Never prints the admin password, the session or the token: they go through stdin.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq curl
catalog_require_valid
umask 077

export KUBECONFIG="$KUBECONFIG_FILE"
NAME=argocd-backstage-token
ACCOUNT=backstage
TOKEN_FILE="$(secret_file "$NAME")"

DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
# HTTPS where the platform serves it (the contract's tls): credentials never go over plain
# HTTP there. local has no TLS (plan §1).
tls="$(yq -r '.tls // false' "$CLUSTER_FILE")" || die "cannot read tls from $CLUSTER_FILE"
case "$tls" in
  true)  scheme=https port=443 ;;
  false) scheme=http port=80 ;;
  *)     die "tls in $CLUSTER_FILE must be true or false, not '$tls'" ;;
esac
resolve=()
[ -n "$INGRESS_IP" ] && resolve=(--resolve "argocd.$DOMAIN:$port:$INGRESS_IP")
api="$scheme://argocd.$DOMAIN/api/v1"
API_WAIT=600   # seconds
hint=""
[ "$scheme" = http ] || hint=" (is the tailnet up on this machine? is the cluster awake? certificate: kubectl --kubeconfig $KUBECONFIG_FILE -n traefik get certificate)"

# On a new cluster the address needs the proxy, DNS and, with TLS, the first certificate, which
# Argo CD deploys after this script starts: wait up to 10 min (lesson 0051). Without the wait a
# good token would also look invalid.
api_answers() { curl -sf --max-time 10 -o /dev/null ${resolve[@]+"${resolve[@]}"} "${api%/v1}/version"; }
if ! api_answers; then
  log "Argo CD token for the portal: waiting for ${api%/api/v1} to answer, up to ${API_WAIT} s$hint"
  deadline=$((SECONDS + API_WAIT))
  until api_answers; do
    [ "$SECONDS" -lt "$deadline" ] || die "Argo CD token for the portal: ${api%/api/v1} did not answer in ${API_WAIT} s$hint"
    sleep 5
  done
fi

# True when this Argo CD accepts the token saved on the Mac.
token_valid() {
  [ -s "$TOKEN_FILE" ] || return 1
  bearer_config < "$TOKEN_FILE" \
    | curl -sf --max-time 15 -K - ${resolve[@]+"${resolve[@]}"} "$api/session/userinfo" \
    | jq -e --arg a "$ACCOUNT" '.loggedIn == true and .username == $a' >/dev/null
}
if token_valid; then
  # shellcheck disable=SC2046  # one argument per key (plain names, checked by the catalog)
  secrets_load_keys $(catalog_name_keys "$NAME")
  log "Argo CD token for the portal: the Mac's token is still valid (kept)"
  exit 0
fi

# Argo CD manages itself (wave -3): give it up to 5 min to apply the account.
account_ready() { [ "$(kubectl -n argocd get configmap argocd-cm -o jsonpath='{.data.accounts\.backstage}' 2>/dev/null)" = apiKey ]; }
for _ in $(seq 60); do account_ready && break; sleep 5; done
if ! account_ready; then
  warn "Argo CD token for the portal: account '$ACCOUNT' not configured yet (platform/argocd/values.yaml not synced); skipped"
  exit 0
fi

# Admin session: the password goes from the Secret into the JSON body through stdin.
session="$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d \
  | jq -Rs '{username: "admin", password: .}' \
  | curl -sf --max-time 15 ${resolve[@]+"${resolve[@]}"} -H 'Content-Type: application/json' -d @- "$api/session" \
  | jq -r '.token // empty')" || true
[ -n "$session" ] || die "Argo CD token for the portal: could not open an admin session on $api"

# A token for the read-only account; the session goes in a header read from stdin.
token="$(printf 'header = "Authorization: Bearer %s"\n' "$session" \
  | curl -sf --max-time 15 -K - ${resolve[@]+"${resolve[@]}"} -H 'Content-Type: application/json' \
      -d '{"id": "kruzer-portal"}' "$api/account/$ACCOUNT/token" \
  | jq -r '.token // empty')" || true
unset session
[ -n "$token" ] || die "Argo CD token for the portal: Argo CD returned no token for account '$ACCOUNT'"
# Saved on the Mac first (the source of truth), then loaded.
ensure_private_dir "$(dirname "$TOKEN_FILE")"
tmp="$(mktemp "$(dirname "$TOKEN_FILE")/.$NAME.XXXXXX")"
trap 'rm -f "$tmp"' EXIT   # never leave a partial token in the secrets folder (or a backup)
printf '%s' "$token" > "$tmp"
unset token
chmod 600 "$tmp"
mv "$tmp" "$TOKEN_FILE"
token_valid || die "Argo CD token for the portal: the new token is not accepted"
# shellcheck disable=SC2046
secrets_load_keys $(catalog_name_keys "$NAME")
log "Argo CD token for the portal: issued for account '$ACCOUNT', saved at $TOKEN_FILE and loaded (not shown)"
