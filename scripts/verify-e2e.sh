#!/usr/bin/env bash
# End-to-end test of the factory (plan §12, D9, T24): creates a real service through the
# platform MCP, follows it to production in this environment, deploys a second commit,
# and cleans up. Slow (~10 min) and with side effects on GitHub, so it is separate from
# `make verify`. Never prints secrets.
#
#   make verify-e2e                       public service with /mcp
#   make verify-e2e VISIBILITY=private    private service without /mcp
#   KEEP=1 make verify-e2e                skip the cleanup (to look at the service)
#
# Cleanup follows ADR 0016: only reversible steps. The kruzer-service topic is removed
# (Argo CD prunes the service), the repo is archived, its namespace and catalog entry
# are removed. Nothing is deleted from GitHub: an admin deletes archived e2e-* repos and
# their images by hand. gh needs no delete_repo scope.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq curl gh

export KUBECONFIG="$KUBECONFIG_FILE"
DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
OWNER="$(values_cfg '.github.owner')"
REGISTRY="$(values_cfg '.registry')"
ENV_NAME="$(values_cfg '.env')"
VISIBILITY="${VISIBILITY:-public}"
case "$VISIBILITY" in public) WITH_MCP=true ;; private) WITH_MCP=false ;; *) die "VISIBILITY must be public or private" ;; esac

NAME="e2e-$(date +%s)"
REPO="$OWNER/$NAME"
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
T0=$SECONDS
failed=0
step() { printf '\033[36m==>\033[0m [%4ss] %s\n' "$((SECONDS - T0))" "$*"; }
ok()   { printf '  \033[32m✔\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✘\033[0m %s\n' "$*"; failed=1; }
# wait_for <seconds> <description> <command...>: retries every 10 s.
wait_for() {
  local limit=$1 desc=$2 end=$((SECONDS + $1)); shift 2
  until "$@" >/dev/null 2>&1; do
    ((SECONDS >= end)) && { bad "$desc (not within ${limit}s)"; return 1; }
    sleep 10
  done
  ok "$desc"
}

# With an ingress IP, --resolve skips DNS (as make verify does).
resolve=()
[ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:80:$INGRESS_IP" --resolve "$NAME.$DOMAIN:80:$INGRESS_IP"
                                 --resolve "prometheus.$DOMAIN:80:$INGRESS_IP")
# The portal's API and MCP with the static token, through stdin (plan D8).
portal() {
  kubectl -n backstage get secret backstage-secrets -o jsonpath='{.data.MCP_TOKEN}' | base64 -d \
    | xargs -0 printf 'header = "Authorization: Bearer %s"\n' \
    | curl -sf --max-time 300 -K - ${resolve[@]+"${resolve[@]}"} "$@"
}
mcp_tool() {
  portal -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: $n, arguments: $a}}')" \
      "http://portal.$DOMAIN/api/mcp-actions/v1" \
    | sed 's/^data: //' | grep '^{' \
    | jq '.result | if .isError then {error: .content[0].text} else (.structuredContent // (.content[0].text | fromjson)) end'
}
running_image_is() {
  [ "$(kubectl -n "$NAME" get deploy "$NAME" -o jsonpath='{.spec.template.spec.containers[0].image}')" = "$REGISTRY/$REPO:$1" ] &&
    [ "$(kubectl -n "$NAME" get deploy "$NAME" -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}/{.status.replicas}')" = 1/1/1 ]
}
ci_success() { [ "$(gh run list --repo "$REPO" --commit "$1" --json conclusion -q '.[0].conclusion')" = success ]; }
ci_finished() { [ "$(gh run list --repo "$REPO" --commit "$1" --json status -q '.[0].status')" = completed ]; }

# --- Cleanup: reversible steps only, and only on the repo this run created ----------
cleanup() {
  [ "${KEEP:-}" = 1 ] && { log "KEEP=1: $REPO left as is"; return; }
  [[ "$NAME" =~ ^e2e-[0-9]+$ ]] || return
  local created
  created="$(gh repo view "$REPO" --json createdAt -q .createdAt 2>/dev/null)" || return   # never created
  [[ "$created" > "$STARTED" || "$created" == "$STARTED" ]] || { bad "cleanup: $REPO predates this run, left untouched"; return; }
  step "Cleanup (ADR 0016): undeploy, archive, unregister"
  gh repo edit "$REPO" --remove-topic kruzer-service >/dev/null && ok "topic removed"
  kubectl -n argocd annotate applicationset services argocd.applicationset.argoproj.io/refresh=true --overwrite >/dev/null 2>&1
  wait_for 240 "Argo CD removed the Application" bash -c "! kubectl -n argocd get application '$NAME'"
  gh repo archive "$REPO" --yes >/dev/null && ok "repo archived (an admin deletes it by hand)"
  kubectl delete ns "$NAME" --ignore-not-found --wait=true >/dev/null && ok "namespace deleted"
  local uid loc lid
  uid="$(portal "http://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" | jq -r '.metadata.uid // empty')"
  loc="$(portal "http://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" | jq -r '.metadata.annotations["backstage.io/managed-by-origin-location"] // empty')"
  lid="$(portal "http://portal.$DOMAIN/api/catalog/locations" | jq -r --arg t "${loc#url:}" '.[] | select(.data.target == $t) | .data.id')"
  [ -n "$lid" ] && portal -X DELETE "http://portal.$DOMAIN/api/catalog/locations/$lid" >/dev/null
  [ -n "$uid" ] && portal -X DELETE "http://portal.$DOMAIN/api/catalog/entities/by-uid/$uid" >/dev/null
  ok "catalog entry removed"
}
trap cleanup EXIT

log "verify-e2e: $REPO ($VISIBILITY, withMcp=$WITH_MCP), environment $ENV_NAME"

# --- 1. Dry run through the MCP: nothing is created ---------------------------------
step "create_service dry run (MCP)"
params="$(jq -nc --arg v "$VISIBILITY" --argjson m "$WITH_MCP" '{visibility: $v, withMcp: $m}')"
dry="$(mcp_tool create_service "$(jq -nc --arg n "$NAME" --argjson p "$params" '{name: $n, description: "End-to-end test service (make verify-e2e)", parameters: $p}')")"
if jq -e '.dryRun == true and (.files | index("deploy/base/kustomization.yaml")) and (.files | index("deploy/overlays/local/kustomization.yaml"))' <<<"$dry" >/dev/null; then
  ok "dry run renders $(jq '.files | length' <<<"$dry") files, deploy/base and deploy/overlays/local included"
else
  bad "dry run: $(jq -c '.error // .' <<<"$dry" | cut -c1-200)"; exit 1
fi
gh repo view "$REPO" >/dev/null 2>&1 && { bad "the dry run created $REPO"; exit 1; }
ok "the dry run created nothing"

# --- 2. Real run through the MCP: the same scaffolder task as the UI ----------------
step "create_service real run (MCP)"
real="$(mcp_tool create_service "$(jq -nc --arg n "$NAME" --argjson p "$params" '{name: $n, description: "End-to-end test service (make verify-e2e)", parameters: $p, dryRun: false}')")"
[ "$(jq -r .status <<<"$real")" = completed ] || { bad "create_service: $(jq -c '.error // .' <<<"$real" | cut -c1-200)"; exit 1; }
ok "scaffolder task $(jq -r .taskId <<<"$real") completed"
repo_json="$(gh repo view "$REPO" --json visibility,repositoryTopics,defaultBranchRef)"
if [ "$(jq -r .visibility <<<"$repo_json")" = "$(tr '[:lower:]' '[:upper:]' <<<"$VISIBILITY")" ]; then ok "repo is $VISIBILITY"; else bad "repo visibility: $(jq -r .visibility <<<"$repo_json")"; fi
if jq -e '[.repositoryTopics[]?.name] | index("kruzer-service")' <<<"$repo_json" >/dev/null; then ok "topic kruzer-service"; else bad "no kruzer-service topic"; fi
tasks="$(portal "http://portal.$DOMAIN/api/scaffolder/v2/tasks?limit=50" | jq '[.tasks[] | select(.spec.templateInfo.entityRef == "template:default/go-service")] | length')"
if [ "${tasks:-0}" -ge 1 ]; then ok "scaffolder task list has $tasks go-service tasks (UI and MCP share it, criterion 9)"; else bad "no go-service task in the scaffolder list"; fi
absent=""
for f in AGENTS.md Makefile Dockerfile catalog-info.yaml .github/workflows/ci.yml deploy/base/kustomization.yaml "deploy/overlays/$ENV_NAME/kustomization.yaml"; do
  gh api "repos/$REPO/contents/$f" >/dev/null 2>&1 || absent="$absent $f"
done
if [ -z "$absent" ]; then ok "repo has the files every service needs"; else bad "missing in the repo:$absent"; fi
first="$(gh api "repos/$REPO/commits?per_page=1" -q '.[0].sha')"

# --- 3. CI builds the image and bumps the tag ---------------------------------------
step "CI of the first commit (${first:0:7})"
if wait_for 600 "CI finished" ci_finished "$first"; then
  if ci_success "$first"; then ok "CI green"; else bad "CI failed: gh run list --repo $REPO"; fi
fi
wait_for 180 "CI bumped deploy/overlays/$ENV_NAME to ${first:0:7}" bash -c "[ \"\$(gh api 'repos/$REPO/contents/deploy/overlays/$ENV_NAME/kustomization.yaml' -q .content | base64 -d | awk '/newTag:/ {print \$2}')\" = '$first' ]"
if [ "$(registry_manifest_code "$REGISTRY" "$REPO" "$first")" = 200 ]; then ok "image $REGISTRY/$REPO:${first:0:7} in the registry"; else bad "image not in the registry"; fi

# --- 4. Argo CD deploys it -----------------------------------------------------------
step "Argo CD deploys it"
kubectl -n argocd annotate applicationset services argocd.applicationset.argoproj.io/refresh=true --overwrite >/dev/null 2>&1
wait_for 300 "Application $NAME created" kubectl -n argocd get application "$NAME"
path="$(kubectl -n argocd get application "$NAME" -o jsonpath='{.spec.source.path}')"
if [ "$path" = "deploy/overlays/$ENV_NAME" ]; then ok "Application path is $path (criterion 17)"; else bad "Application path: $path"; fi
wait_for 420 "Synced and Healthy" bash -c "[ \"\$(kubectl -n argocd get application '$NAME' -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
wait_for 120 "running ${first:0:7}" running_image_is "$first"

# --- 5. It works and is observable ---------------------------------------------------
step "The service answers, is scraped and is in the catalog"
hello_ok() { [ "$(curl -s --max-time 10 ${resolve[@]+"${resolve[@]}"} "http://$NAME.$DOMAIN/hello" | jq -r .message)" = "hello, world" ]; }
wait_for 120 "/hello through http://$NAME.$DOMAIN" hello_ok
mcp_code="$(curl -s -o /dev/null -w '%{http_code}' ${resolve[@]+"${resolve[@]}"} -X POST "http://$NAME.$DOMAIN/mcp")"
if [ "$WITH_MCP" = true ]; then expected="not 404"; [ "$mcp_code" != 404 ] && result=ok || result=bad
else expected=404; [ "$mcp_code" = 404 ] && result=ok || result=bad; fi
"$result" "/mcp answers $mcp_code (expected $expected with withMcp=$WITH_MCP)"
target_up() {
  [ "$(curl -s --max-time 10 ${resolve[@]+"${resolve[@]}"} \
        "http://prometheus.$DOMAIN/api/v1/query" --data-urlencode "query=up{namespace=\"$NAME\"}" | jq -r '.data.result[0].value[1]')" = 1 ]
}
wait_for 180 "Prometheus target up" target_up
entity_ok() {
  portal "http://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" \
    | jq -e --arg n "$NAME" '.metadata.annotations["argocd/app-name"] == $n and .metadata.annotations["backstage.io/kubernetes-namespace"] == $n'
}
wait_for 360 "catalog entity with the Argo CD and Kubernetes annotations" entity_ok
deploy_ok() { mcp_tool get_deploy_status "$(jq -nc --arg n "$NAME" '{name: $n}')" | jq -e '.environments[0] | .sync == "Synced" and .health == "Healthy"'; }
wait_for 120 "MCP get_deploy_status: Synced and Healthy" deploy_ok

# --- 6. A commit to main deploys the new SHA (criterion 6) ---------------------------
step "A commit to main is deployed"
readme="$(gh api "repos/$REPO/contents/README.md")"
content="$( (jq -r .content <<<"$readme" | base64 -d; printf '\nDeployed by make verify-e2e.\n') | base64 | tr -d '\n')"
second="$(gh api -X PUT "repos/$REPO/contents/README.md" -f message="docs: second commit (make verify-e2e)" \
  -f content="$content" -f sha="$(jq -r .sha <<<"$readme")" -q .commit.sha)"
ok "commit ${second:0:7}"
if wait_for 600 "CI finished" ci_finished "$second"; then
  if ci_success "$second"; then ok "CI green"; else bad "CI failed"; fi
fi
wait_for 180 "tag bumped to ${second:0:7}" bash -c "[ \"\$(gh api 'repos/$REPO/contents/deploy/overlays/$ENV_NAME/kustomization.yaml' -q .content | base64 -d | awk '/newTag:/ {print \$2}')\" = '$second' ]"
wait_for 420 "running ${second:0:7}, with no manual step" running_image_is "$second"

echo
step "done in $((SECONDS - T0))s"
if ((failed)); then echo "verify-e2e FAILED"; exit 1; fi
echo "verify-e2e OK"
