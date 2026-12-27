#!/usr/bin/env bash
# End-to-end test of the factory (plan §12, D9, T24; phase 2 T8): creates a real service
# through the platform MCP, checks its merge rule (ADR 0018), waits at the CI's bump PR
# for Juank's approval, follows it to production in this environment, and cleans up.
# Slow (~10 min plus the approval) and with side effects on GitHub, so it is separate from
# `make verify`. Never prints secrets.
#
#   make verify-e2e                       service with /mcp
#   make verify-e2e WITH_MCP=false        service without /mcp
#   KEEP=1 make verify-e2e                skip the cleanup (to look at the service)
#   APPROVAL_WAIT=1800                    seconds to wait for the bump PR's approval
#
# While it waits, it checks the services rule with the agents' App (kruzer-agents): a
# direct push to main is refused, and the App's approval alone does not merge. The App's
# key is read from its file on the Mac (~/.kruzer/shared/secrets/, GKE plan §7).
#
# Cleanup follows ADR 0016: only reversible steps. The kruzer-service topic is removed
# (Argo CD prunes the service), the repo is archived, its namespace and catalog entry
# are removed. Nothing is deleted from GitHub: an admin deletes archived e2e-* repos and
# their images by hand. gh needs no delete_repo scope.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq curl gh openssl

export KUBECONFIG="$KUBECONFIG_FILE"
DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
SCHEME="$(platform_scheme)"
PORT=80; [ "$SCHEME" = http ] || PORT=443
OWNER="$(values_cfg '.github.owner')"
REGISTRY="$(values_cfg '.registry')"
ENV_NAME="$(values_cfg '.env')"
WITH_MCP="${WITH_MCP:-true}"
case "$WITH_MCP" in true|false) ;; *) die "WITH_MCP must be true or false" ;; esac
APPROVAL_WAIT="${APPROVAL_WAIT:-1800}"
# The overlays a bump changes together: the dev environments (GKE plan §10, T8).
DEV_OVERLAYS=(local staging)
AGENTS_APP_ID="$(values_cfg '.github.agentsApp.id')"
AGENTS_APP_INSTALLATION="$(values_cfg '.github.agentsApp.installationId')"
AGENTS_APP_KEY="$(secret_file agents-app-key)"
[ -s "$AGENTS_APP_KEY" ] || die "no local copy of the agents' App key: make secret-load NAME=agents-app-key FILE=<pem>"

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
[ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:$PORT:$INGRESS_IP" --resolve "$NAME.$DOMAIN:$PORT:$INGRESS_IP"
                                 --resolve "prometheus.$DOMAIN:$PORT:$INGRESS_IP")
# The portal's API and MCP with the static token, through stdin (plan D8).
portal() {
  kubectl -n backstage get secret backstage-secrets -o jsonpath='{.data.MCP_TOKEN}' | base64 -d \
    | bearer_config \
    | curl -sf --max-time 300 -K - ${resolve[@]+"${resolve[@]}"} "$@"
}
mcp_tool() {
  portal -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: $n, arguments: $a}}')" \
      "$SCHEME://portal.$DOMAIN/api/mcp-actions/v1" \
    | sed 's/^data: //' | grep '^{' \
    | jq '.result | if .isError then {error: .content[0].text} else (.structuredContent // (.content[0].text | fromjson)) end'
}
running_image_is() {
  [ "$(kubectl -n "$NAME" get deploy "$NAME" -o jsonpath='{.spec.template.spec.containers[0].image}')" = "$REGISTRY/$REPO:$1" ] &&
    [ "$(kubectl -n "$NAME" get deploy "$NAME" -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}/{.status.replicas}')" = 1/1/1 ]
}
ci_success() { [ "$(gh run list --repo "$REPO" --commit "$1" --json conclusion -q '.[0].conclusion')" = success ]; }
ci_finished() { [ "$(gh run list --repo "$REPO" --commit "$1" --json status -q '.[0].status')" = completed ]; }

# The agents' App: a JWT signed with its key, then an installation token narrowed to this
# repo. The token stays in a variable and reaches curl through stdin (never printed, never
# on a command line).
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
agents_token() {
  local now header payload sig jwt
  now="$(date +%s)"
  header="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
  payload="$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$AGENTS_APP_ID" | b64url)"
  sig="$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$AGENTS_APP_KEY" -binary | b64url)"
  jwt="$header.$payload.$sig"
  printf '%s' "$jwt" | bearer_config \
    | curl -sf --max-time 30 -K - -X POST -H 'Accept: application/vnd.github+json' \
        -d "$(jq -nc --arg r "$NAME" '{repositories: [$r], permissions: {contents: "write", pull_requests: "write"}}')" \
        "https://api.github.com/app/installations/$AGENTS_APP_INSTALLATION/access_tokens" \
    | jq -r '.token // empty'
}
# as_agents <method> <api path> [json body]: prints the response body, then the HTTP
# status on its own last line (000 when there was no answer). Never fails: the caller
# reports, so a timeout is a ✘ and not an abort under set -e.
as_agents() {
  local tok
  tok="$(agents_token)" || tok=""
  [ -n "$tok" ] || { printf '\n000\n'; return 0; }
  printf '%s' "$tok" | bearer_config \
    | curl -s --max-time 30 -K - -X "$1" -H 'Accept: application/vnd.github+json' \
        ${3:+-d "$3"} -w '\n%{http_code}\n' "https://api.github.com$2" || printf '\n000\n'
  return 0
}
status_of() { tail -1 <<<"$1"; }
bump_pr() { gh pr list --repo "$REPO" --label deploy-bump --state open --json number,url,headRefOid --jq '.[0] // empty'; }

# A service has two ApplicationSets: its project's and its own (GKE plan §10, D21).
# Removed first: Argo CD reacts to the annotation being added, and one can be left behind.
refresh_appsets() {
  kubectl -n argocd annotate applicationset service-projects services argocd.applicationset.argoproj.io/refresh- >/dev/null 2>&1
  kubectl -n argocd annotate applicationset service-projects services argocd.applicationset.argoproj.io/refresh=true >/dev/null 2>&1
}
# Nothing of the service is left in Argo CD. A failed read is not "gone".
service_gone() {
  local left
  left="$(kubectl -n argocd get applications,appprojects -o json)" || return 1
  jq -e --arg n "$NAME" '[.items[].metadata.name | select(. == $n or . == "project." + $n or . == "service-" + $n)] == []' <<<"$left"
}

# --- Cleanup: reversible steps only, and only on the repo this run created ----------
cleanup() {
  [ "${KEEP:-}" = 1 ] && { log "KEEP=1: $REPO left as is"; return; }
  [[ "$NAME" =~ ^e2e-[0-9]+$ ]] || return
  local created
  created="$(gh repo view "$REPO" --json createdAt -q .createdAt 2>/dev/null)" || return   # never created
  [[ "$created" > "$STARTED" || "$created" == "$STARTED" ]] || { bad "cleanup: $REPO predates this run, left untouched"; return; }
  step "Cleanup (ADR 0016): undeploy, archive, unregister"
  gh repo edit "$REPO" --remove-topic kruzer-service >/dev/null && ok "topic removed"
  refresh_appsets
  wait_for 360 "Argo CD removed the Application, its project and what created it (if a sync is still retrying: argocd app terminate-op $NAME)" service_gone || true   # recorded; go on cleaning
  gh repo archive "$REPO" --yes >/dev/null && ok "repo archived (an admin deletes it by hand)"
  kubectl delete ns "$NAME" --ignore-not-found --wait=true >/dev/null && ok "namespace deleted"
  local uid loc lid
  uid="$(portal "$SCHEME://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" | jq -r '.metadata.uid // empty')"
  loc="$(portal "$SCHEME://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" | jq -r '.metadata.annotations["backstage.io/managed-by-origin-location"] // empty')"
  lid="$(portal "$SCHEME://portal.$DOMAIN/api/catalog/locations" | jq -r --arg t "${loc#url:}" '.[] | select(.data.target == $t) | .data.id')"
  [ -n "$lid" ] && portal -X DELETE "$SCHEME://portal.$DOMAIN/api/catalog/locations/$lid" >/dev/null
  [ -n "$uid" ] && portal -X DELETE "$SCHEME://portal.$DOMAIN/api/catalog/entities/by-uid/$uid" >/dev/null
  ok "catalog entry removed"
}
trap cleanup EXIT

log "verify-e2e: $REPO (withMcp=$WITH_MCP), environment $ENV_NAME"

# --- 1. Dry run through the MCP: nothing is created ---------------------------------
step "create_service dry run (MCP)"
params="$(jq -nc --argjson m "$WITH_MCP" '{withMcp: $m}')"
dry="$(mcp_tool create_service "$(jq -nc --arg n "$NAME" --argjson p "$params" '{name: $n, description: "End-to-end test service (make verify-e2e)", parameters: $p}')")"
if jq -e '.dryRun == true and (.files | index("deploy/base/kustomization.yaml")) and ([$ARGS.positional[] as $o | .files | index("deploy/overlays/\($o)/kustomization.yaml")] | all)' --args "${DEV_OVERLAYS[@]}" <<<"$dry" >/dev/null; then
  ok "dry run renders $(jq '.files | length' <<<"$dry") files, deploy/base and the overlays of ${DEV_OVERLAYS[*]} included"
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
if [ "$(jq -r .visibility <<<"$repo_json")" = PUBLIC ]; then ok "repo is public"; else bad "repo visibility: $(jq -r .visibility <<<"$repo_json")"; fi
if jq -e '[.repositoryTopics[]?.name] | index("kruzer-service")' <<<"$repo_json" >/dev/null; then ok "topic kruzer-service"; else bad "no kruzer-service topic"; fi
# The services rule (ADR 0018), set by the template's kruzer:protect-repo step.
rs_id="$(gh api "repos/$REPO/rulesets" --jq '.[] | select(.name == "main") | .id')"
if [ -n "$rs_id" ] && gh api "repos/$REPO/rulesets/$rs_id" | jq -e '.enforcement == "active" and (.bypass_actors | length == 0)
     and ([.rules[] | select(.type == "pull_request") | .parameters | select(.required_approving_review_count == 1 and .require_code_owner_review and .require_last_push_approval)] | length == 1)
     and ([.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "ci" and .integration_id == 15368)] | length == 1)' >/dev/null; then
  ok "main has the services ruleset (PR, ci, a code owner's review, no bypass)"
else
  bad "main lacks the services ruleset"
fi
codeowners="$(gh api "repos/$REPO/contents/.github/CODEOWNERS" -q .content | base64 -d)" || codeowners=""
if grep -qE '^\* @[A-Za-z0-9-]+$' <<<"$codeowners"; then ok "CODEOWNERS names the approver"; else bad "no CODEOWNERS"; fi
tasks="$(portal "$SCHEME://portal.$DOMAIN/api/scaffolder/v2/tasks?limit=50" | jq '[.tasks[] | select(.spec.templateInfo.entityRef == "template:default/go-service")] | length')"
if [ "${tasks:-0}" -ge 1 ]; then ok "scaffolder task list has $tasks go-service tasks (UI and MCP share it, criterion 9)"; else bad "no go-service task in the scaffolder list"; fi
absent=""
for f in AGENTS.md Makefile Dockerfile catalog-info.yaml .github/workflows/ci.yml .github/CODEOWNERS scripts/check-bump.sh deploy/base/kustomization.yaml $(printf 'deploy/overlays/%s/kustomization.yaml ' "${DEV_OVERLAYS[@]}"); do
  gh api "repos/$REPO/contents/$f" >/dev/null 2>&1 || absent="$absent $f"
done
if [ -z "$absent" ]; then ok "repo has the files every service needs"; else bad "missing in the repo:$absent"; fi
first="$(gh api "repos/$REPO/commits?per_page=1" -q '.[0].sha')"

# --- 3. CI builds the image and opens the bump PR (ADR 0018) -----------------------
step "CI of the first commit (${first:0:7})"
if wait_for 600 "CI finished" ci_finished "$first"; then
  if ci_success "$first"; then ok "CI green"; else bad "CI failed: gh run list --repo $REPO"; fi
fi
if [ "$(registry_manifest_code "$REGISTRY" "$REPO" "$first")" = 200 ]; then ok "image $REGISTRY/$REPO:${first:0:7} in the registry"; else bad "image not in the registry"; fi
has_bump_pr() { [ -n "$(bump_pr)" ]; }
wait_for 180 "the CI opened a bump PR (label deploy-bump)" has_bump_pr || exit 1
pr="$(bump_pr)"; pr_num="$(jq -r .number <<<"$pr")"; pr_url="$(jq -r .url <<<"$pr")"; pr_head="$(jq -r .headRefOid <<<"$pr")"
files="$(gh pr view "$pr_num" --repo "$REPO" --json files --jq '[.files[].path] | sort | join(" ")')"
if [ "$files" = "$(printf 'deploy/overlays/%s/kustomization.yaml\n' "${DEV_OVERLAYS[@]}" | sort | paste -sd ' ' -)" ]; then ok "the bump changes only the overlays of ${DEV_OVERLAYS[*]}"; else bad "the bump changes: $files"; fi
for o in "${DEV_OVERLAYS[@]}"; do
  overlay="$(gh api "repos/$REPO/contents/deploy/overlays/$o/kustomization.yaml?ref=$pr_head" -q .content | base64 -d)" || overlay=""
  if grep -qE "newTag:[[:space:]]*$first\$" <<<"$overlay"; then ok "it sets newTag to ${first:0:7} in $o"; else bad "the bump does not set newTag to $first in $o"; fi
done
if [ "$(gh api "repos/$REPO/commits/$pr_head/status" --jq '[.statuses[] | select(.context == "ci")][0].state')" = success ]; then ok "the CI posted ci = success on it"; else bad "no green ci status on the bump"; fi
if [ "$(gh pr view "$pr_num" --repo "$REPO" --json autoMergeRequest --jq '.autoMergeRequest != null')" = true ]; then ok "auto-merge is on"; else bad "auto-merge is off"; fi

# --- 4. The services rule holds against the agents' App (T6/T7 carried over) ---------
step "The services rule against the agents' App (kruzer-agents)"
readme_sha="$(gh api "repos/$REPO/contents/README.md" -q .sha)"
push_body="$(jq -nc --arg s "$readme_sha" --arg c "$(printf 'pushed by the agents App\n' | base64)" '{message: "docs: direct push (make verify-e2e, must be refused)", content: $c, sha: $s}')"
# Refused by the ruleset itself: a 403 would only show a missing permission.
resp="$(as_agents PUT "/repos/$REPO/contents/README.md" "$push_body")"; code="$(status_of "$resp")"
if [[ "$code" =~ ^(409|422)$ ]] && grep -qi 'rule' <<<"$resp"; then ok "a direct push to main is refused by the ruleset (HTTP $code)"
else bad "a direct push to main answered HTTP $code: $(head -c 200 <<<"$resp" | tr '\n' ' ')"; fi
resp="$(as_agents POST "/repos/$REPO/pulls/$pr_num/reviews" '{"event":"APPROVE","body":"Approved by the agents App only (make verify-e2e): this must not merge."}')"; code="$(status_of "$resp")"
if [ "$code" = 200 ]; then ok "the App approved the bump PR"; else bad "the App could not approve (HTTP $code)"; fi
sleep 20
state="$(gh pr view "$pr_num" --repo "$REPO" --json state,reviewDecision --jq '.state + "/" + .reviewDecision')"
if [ "$state" = OPEN/REVIEW_REQUIRED ]; then ok "the App's approval alone does not merge (still $state)"; else bad "after the App's approval the PR is $state"; fi

# --- 5. Juank approves; the bump merges itself --------------------------------------
step "Waiting for the code owner's approval (up to ${APPROVAL_WAIT}s)"
printf '\n  \033[1mApprove the bump PR to deploy: %s\033[0m\n\n' "$pr_url"
pr_merged() { [ "$(gh pr view "$pr_num" --repo "$REPO" --json state -q .state)" = MERGED ]; }
wait_for "$APPROVAL_WAIT" "bump PR approved and merged by auto-merge" pr_merged || exit 1
APPROVED_AT=$SECONDS

# --- 6. Argo CD deploys it -----------------------------------------------------------
step "Argo CD deploys it"
# The Application is created only once its project exists: refresh again after it. The waits are
# longer than a pass of the generators (300 s), in case a refresh is lost.
refresh_appsets
wait_for 360 "AppProject service-$NAME created" kubectl -n argocd get appproject "service-$NAME"
refresh_appsets
wait_for 360 "Application $NAME created" kubectl -n argocd get application "$NAME"
path="$(kubectl -n argocd get application "$NAME" -o jsonpath='{.spec.source.path}')"
if [ "$path" = "deploy/overlays/$ENV_NAME" ]; then ok "Application path is $path (criterion 17)"; else bad "Application path: $path"; fi
wait_for 420 "Synced and Healthy" bash -c "[ \"\$(kubectl -n argocd get application '$NAME' -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
wait_for 120 "running ${first:0:7}" running_image_is "$first"

# --- 7. It works and is observable ---------------------------------------------------
step "The service answers, is scraped and is in the catalog"
hello_ok() { [ "$(curl -s --max-time 10 ${resolve[@]+"${resolve[@]}"} "$SCHEME://$NAME.$DOMAIN/hello" | jq -r .message)" = "hello, world" ]; }
wait_for 120 "/hello through $SCHEME://$NAME.$DOMAIN" hello_ok
mcp_code="$(curl -s -o /dev/null -w '%{http_code}' ${resolve[@]+"${resolve[@]}"} -X POST "$SCHEME://$NAME.$DOMAIN/mcp")"
if [ "$WITH_MCP" = true ]; then expected="not 404"; [ "$mcp_code" != 404 ] && result=ok || result=bad
else expected=404; [ "$mcp_code" = 404 ] && result=ok || result=bad; fi
"$result" "/mcp answers $mcp_code (expected $expected with withMcp=$WITH_MCP)"
target_up() {
  [ "$(curl -s --max-time 10 ${resolve[@]+"${resolve[@]}"} \
        "$SCHEME://prometheus.$DOMAIN/api/v1/query" --data-urlencode "query=up{namespace=\"$NAME\"}" | jq -r '.data.result[0].value[1]')" = 1 ]
}
wait_for 180 "Prometheus target up" target_up
entity_ok() {
  portal "$SCHEME://portal.$DOMAIN/api/catalog/entities/by-name/component/default/$NAME" \
    | jq -e --arg n "$NAME" '.metadata.annotations["argocd/app-name"] == $n and .metadata.annotations["backstage.io/kubernetes-namespace"] == $n'
}
wait_for 360 "catalog entity with the Argo CD and Kubernetes annotations" entity_ok
deploy_ok() { mcp_tool get_deploy_status "$(jq -nc --arg n "$NAME" '{name: $n}')" | jq -e '.environments[0] | .sync == "Synced" and .health == "Healthy"'; }
wait_for 120 "MCP get_deploy_status: Synced and Healthy" deploy_ok

step "Deployed $((SECONDS - APPROVED_AT))s after the merge was seen (informational; ADR 0018 says ~3 min)"

echo
step "done in $((SECONDS - T0))s"
if ((failed)); then echo "verify-e2e FAILED"; exit 1; fi
echo "verify-e2e OK"
