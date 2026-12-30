#!/usr/bin/env bash
# Acceptance checks of the running environment (plan §12). Run with `make verify`.
# Grows task by task: every task that touches the cluster adds its checks here.
# Prints ✔/✘ per check and exits non-zero if any check fails. Never prints secrets.
#
# Spec acceptance criteria (specs/phase-0/spec.md) → where they are checked:
#   1  make up from a clean machine        → process test (T19: make down && make up, then this script)
#   2  make down destroys, make up recreates → process test (T19)
#   3  make up is idempotent                → process test (T16: state snapshot before/after a second run)
#   4  every app Synced and Healthy         → "GitOps"
#   5  Argo CD manages itself               → "GitOps" (owns its resources, automated sync); live change tested in T7
#   6  a Git change reaches the cluster     → "GitOps" (automated sync + self-heal on every app),
#                                             "Observability" (Grafana runs the value in Git); live change tested in T15
#   7  External Secrets example works       → "External Secrets end to end"
#   8  Grafana via ingress, login, data     → "Observability"
#   9  gitleaks clean, CI green             → "Repository and security"
#   10 no sensitive value in the repo       → "Repository and security"
#   11 every version pinned                 → "Repository and security" (running images) + make lint (sources)
#   12 README is enough                     → process test (T19)
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq curl
set +e   # a failing check must not stop the others

export KUBECONFIG="$KUBECONFIG_FILE"
PROVIDER="$(cluster_cfg '.provider')"
DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
# HTTPS where the contract says the platform serves it (gke).
SCHEME="$(platform_scheme)" || exit 1
PORT=80; [ "$SCHEME" = http ] || PORT=443
[ "$PROVIDER" != gke ] || [ "$SCHEME" = https ] || die "the contract of a gke environment must have tls: true (make infra-up ENV=$ENV)"
REPO_SLUG="$(platform_repo_slug)"
REVISION="$(values_cfg '.repo.revision')"

failed=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; failed=1; }
warn_check() { printf '  \033[33m!\033[0m %s\n' "$1"; }

# check <description> <function> [tries]: retries every 5s. The function's output is
# discarded, so check functions use plain grep, never grep -q: with pipefail, grep -q
# exiting early can SIGPIPE the command before it and fail the check at random.
check() {
  local desc=$1 fn=$2 tries=${3:-1} i
  for ((i = 1; i <= tries; i++)); do
    if "$fn" >/dev/null 2>&1; then pass "$desc"; return; fi
    ((i < tries)) && sleep 5
  done
  fail "$desc"
}

# GET <scheme>://<name>.<domain><path>; prints the status code. When the environment
# has an ingress IP, --resolve skips DNS so a local DNS problem can't hide the
# cluster's real state (DNS is checked separately).
http_code() {
  local name=$1 path=$2 resolve=()
  [ -n "$INGRESS_IP" ] && resolve=(--resolve "$name.$DOMAIN:$PORT:$INGRESS_IP")
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 ${resolve[@]+"${resolve[@]}"} "$SCHEME://$name.$DOMAIN$path"
}

app_status() { kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}'; }

# Whether this environment backs up its databases (ADR 0030): two sections ask.
backups_on() { [ "$(values_cfg '.components.cnpgBarmanPlugin.enabled' 2>/dev/null)" = true ]; }

# --- Infra contract (T5) ------------------------------------------------------
contract_files()  { [ "$(file_mode "$KUBECONFIG_FILE")" = 600 ] && [ -f "$CLUSTER_FILE" ]; }
api_ready()       { kubectl get --raw /readyz; }
nodes_ready()     { ! kubectl get nodes --no-headers | awk '{print $2}' | grep -v '^Ready$'; }
k8s_minor()       { kubectl version -o json | jq -e '.serverVersion.minor | startswith("36")'; }
cilium_ready()    { kubectl -n kube-system rollout status ds/cilium --timeout=5s; }
no_rke2_traefik() { ! kubectl -n kube-system get deploy,ds -o name | grep 'rke2-traefik'; }
system_pods_ok()  { [ -z "$(kubectl get pods -A --no-headers --field-selector=status.phase!=Running,status.phase!=Succeeded)" ]; }

echo "Infra ($PROVIDER, env=$ENV)"
check "contract present (kubeconfig 600 + cluster.yaml)" contract_files
check "Kubernetes API ready" api_ready
check "all nodes Ready" nodes_ready
check "Kubernetes 1.36 (supported by EKS)" k8s_minor
check "CNI Cilium running" cilium_ready
if [ "$PROVIDER" = rke2-local ]; then
  check "RKE2's bundled Traefik is disabled" no_rke2_traefik
fi
check "all pods Running or Completed" system_pods_ok 24   # tolerates a rollout in progress

# --- GitOps: Argo CD (T6, T7) -----------------------------------------------------
deploy_key_ro()   { gh api "repos/$REPO_SLUG/keys" --jq ".[] | select(.key == \"$(cut -d' ' -f1,2 "$KRUZER_HOME/deploy-key.pub")\") | .read_only" | grep -x true; }
repo_secret()     { kubectl -n argocd get secret repo-kruzer-platform -o jsonpath='{.metadata.labels.argocd\.argoproj\.io/secret-type}' | grep -x repository; }
repo_connected()  { kubectl -n argocd get application root -o jsonpath='{.status.sync.revision}' | grep -E '^[0-9a-f]{40}$'; }
root_at_head()    {
  local head
  head="$(git -C "$REPO_ROOT" ls-remote origin "refs/heads/$REVISION" | cut -f1)"
  [ -n "$head" ] && [ "$(kubectl -n argocd get application root -o jsonpath='{.status.sync.revision}')" = "$head" ]
}
all_apps_ok()     {
  local s
  s="$(kubectl -n argocd get applications -o json | jq -r '.items[] | "\(.status.sync.status)/\(.status.health.status)"')"
  [ -n "$s" ] && ! grep -qv '^Synced/Healthy$' <<<"$s"
}
argocd_self()     {
  [ "$(app_status argocd)" = Synced/Healthy ] &&
  kubectl -n argocd get deploy argocd-server -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/tracking-id}' | grep '^argocd:'
}

echo "GitOps (Argo CD)"
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  check "deploy key registered on GitHub, read-only" deploy_key_ro
else
  warn_check "deploy key on GitHub not checked (gh not authenticated)"
fi
check "repository secret present" repo_secret
check "Argo CD reads the repo" repo_connected
# Argo CD polls Git every ~2 min plus up to 1 min of jitter: allow 5 min after a push.
check "root app is at the latest commit of $REVISION" root_at_head 60
# Retries: right after a change to platform/argocd/values.yaml, Argo CD is syncing itself.
check "Argo CD manages itself (argocd app owns its resources)" argocd_self 24
check "every Application Synced and Healthy" all_apps_ok 36
# Criteria 5 and 6 rely on this: Git changes are applied and drift is reverted without commands.
apps_automated() {
  kubectl -n argocd get applications -o json | jq -e '[.items[]
    | select(.spec.syncPolicy.automated.prune != true or .spec.syncPolicy.automated.selfHeal != true)] | length == 0'
}
check "every Application syncs automatically (prune + self-heal)" apps_automated

# --- Reserved namespaces (GKE plan §7) ---------------------------------------------
# Every namespace on the cluster without the service label is reserved for the platform, so
# no service's AppProject allows it: platform/services/values.yaml (reservedNamespaces,
# platformComponents) plus the environment's systemNamespaces, matched as globs as
# platform/service-project does. One that is not (a provider's new system namespace, a
# platform app's new namespace) could receive a service's deployment. The patterns are data
# from medium files: only plain names and '*'.
# Prints the unreserved namespaces; fails if it cannot read them.
unreserved_namespaces() {
  local base sys reserved names ns pat matched out=""
  base="$(yq -r '(.reservedNamespaces + .platformComponents)[]' "$REPO_ROOT/platform/services/values.yaml")" || return 1
  sys="$(yq -r '(.systemNamespaces // [])[]' "$PLATFORM_VALUES")" || return 1
  reserved="$(printf '%s\n%s\n' "$base" "$sys" | grep -v '^$')" || return 1
  ! grep -vxE '[a-z0-9*]([a-z0-9*-]*[a-z0-9*])?' <<<"$reserved" >/dev/null || return 1
  names="$(kubectl get namespaces -l '!kruzer.io/service' -o json | jq -r '.items[].metadata.name')" || return 1
  [ -n "$names" ] || return 1
  while IFS= read -r ns; do
    matched=0
    while IFS= read -r pat; do
      # shellcheck disable=SC2053  # the pattern is a glob on purpose
      [[ "$ns" == $pat ]] && { matched=1; break; }
    done <<<"$reserved"
    [ "$matched" = 1 ] || out="$out $ns"
  done <<<"$names"
  printf '%s' "$out"
}

echo "Platform namespaces"
if unreserved="$(unreserved_namespaces)"; then
  if [ -z "$unreserved" ]; then
    pass "every namespace without the service label is reserved for the platform"
  else
    fail "namespaces without the service label that are not reserved (platform/services/values.yaml):$unreserved"
  fi
else
  fail "could not compare the cluster's namespaces with the reserved ones (platform/services/values.yaml, systemNamespaces)"
fi

# --- Ingress (T8) ----------------------------------------------------------------
ingress_address() {
  local want=${INGRESS_IP:-.} addrs
  addrs="$(kubectl get ingress -A -o json | jq -r '.items[] | (.status.loadBalancer.ingress // [] | map(.ip // .hostname) | join(","))')"
  [ -n "$addrs" ] && ! grep -qvE "$want" <<<"$addrs"
}
argocd_ui()     { [ "$(http_code argocd /)" = 200 ]; }
traefik_ready() { kubectl -n traefik rollout status deploy/traefik --timeout=5s; }
default_class() { kubectl get ingressclass traefik -o jsonpath='{.metadata.annotations.ingressclass\.kubernetes\.io/is-default-class}' | grep -x true; }

echo "Ingress (Traefik)"
check "Traefik running" traefik_ready 3   # one 5 s attempt failed once with Traefik healthy (GKE plan §17)
check "IngressClass traefik is the default" default_class
check "every Ingress has an address${INGRESS_IP:+ ($INGRESS_IP)}" ingress_address 12
check "Argo CD UI → 200 ($SCHEME://argocd.$DOMAIN/)" argocd_ui 6

# --- What is public and what is not (GKE plan §6, §14) ------------------------------
# Only where the platform serves TLS and has a public entrypoint. The hosts are the ones the
# cluster's Ingresses really have; hooks.<domain> is the only one meant to be public.
# "<host> <path>" per line: a service has nothing on /, so it is asked for its /healthz.
if [ "$SCHEME" = https ]; then
  exp_hosts="$({ kubectl get namespaces -l kruzer.io/service -o json; kubectl get ingress -A -o json; } | jq -rs --arg d ".$DOMAIN" '
    [.[0].items[].metadata.name] as $svc
    | [.[1].items[] | (if IN(.metadata.namespace; $svc[]) then "/healthz" else "/" end) as $p
       | .spec.rules[]?.host // empty | select(endswith($d) and . != "hooks" + $d) | "\(.) \($p)"] | unique | .[]')"
  exp_each() {   # exp_each <function>: runs it on every host and path; fails with no host
    local h p
    [ -n "$exp_hosts" ] || return 1
    while read -r h p; do "$1" "$h" "$p" || return 1; done <<<"$exp_hosts"
  }
  # curl checks the chain and the name (no -k): any HTTP answer will do.
  exp_cert_of() { curl -s -o /dev/null --max-time 10 "https://$1/"; }
  exp_redirect_of() {
    local out
    out="$(curl -s -o /dev/null --max-time 10 -w '%{http_code} %{redirect_url}' "http://$1/")"
    [[ "$out" =~ ^30[18]\ https://$1(:443)?/ ]]
  }
  # The public entrypoint knows no UI. The load balancer only takes GitHub's addresses, so
  # this asks Traefik's own ports through a tunnel. The control: the same host does answer on
  # websecure, so a 404 is about the entrypoint.
  exp_code() { curl -sk -o /dev/null --max-time 10 -w '%{http_code}' --resolve "$1:$3:127.0.0.1" "https://$1:$3$2"; }
  exp_public_404_of() { [ "$(exp_code "$1" "$2" "$exp_pub")" = 404 ] && [[ "$(exp_code "$1" "$2" "$exp_ui")" =~ ^(2|3|401) ]]; }
  exp_public_404() (   # a subshell: its EXIT trap closes the tunnel, also on Ctrl-C
    rc=1 pid=""
    ports="$(kubectl -n traefik get deploy traefik -o json | jq -r '[.spec.template.spec.containers[0].ports[] | {(.name): .containerPort}] | add | "\(.webhooks) \(.websecure)"')"
    [[ "$ports" =~ ^[0-9]+\ [0-9]+$ ]] || return 1
    log="$(mktemp "${TMPDIR:-/tmp}/kruzer-forward.XXXXXX")" || return 1
    trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null; rm -f "$log"' EXIT
    kubectl -n traefik port-forward deploy/traefik ":${ports% *}" ":${ports#* }" >"$log" 2>&1 &
    pid=$!
    for _ in $(seq 20); do [ "$(grep -c '^Forwarding from 127' "$log")" = 2 ] && break; sleep 0.5; done
    exp_pub="$(sed -n "s/^Forwarding from 127.0.0.1:\([0-9]*\) -> ${ports% *}\$/\1/p" "$log")"
    exp_ui="$(sed -n "s/^Forwarding from 127.0.0.1:\([0-9]*\) -> ${ports#* }\$/\1/p" "$log")"
    [ -n "$exp_pub" ] && [ -n "$exp_ui" ] && exp_each exp_public_404_of && rc=0
    exit "$rc"
  )
  # The probe asks one path per host; the configuration covers the rest. No Ingress names the
  # public entrypoint (Traefik reads the annotation's name in any case, lesson 0046), all use
  # Traefik's class, and there is no IngressRoute. hooks.<domain> will be the exact exception
  # (phase 2, T14).
  exp_public_config() {
    local routes
    routes="$(kubectl get ingressroutes.traefik.io,ingressroutetcps.traefik.io,ingressrouteudps.traefik.io -A -o name)" || return 1
    [ -z "$routes" ] && kubectl get ingress -A -o json | jq -e '(.items | length > 0) and all(.items[];
      .spec.ingressClassName == "traefik" and (.metadata.annotations // {} | has("kubernetes.io/ingress.class") | not)
      and ([.metadata.annotations // {} | to_entries[] | select(.key | ascii_downcase | endswith("/router.entrypoints"))
        | select(.value | ascii_downcase | contains("webhooks"))] == []))'
  }
  # One public load balancer in the cluster: Traefik's, on the reserved IP, port 443, with
  # source ranges (infra/<provider>/verify.sh compares them with GitHub's).
  exp_public_lb() {
    kubectl get services -A -o json | jq -e --arg ip "$(cluster_cfg '.publicIP')" '
      [.items[] | select(.spec.type == "LoadBalancer" and .spec.loadBalancerClass != "tailscale")]
      | length == 1 and (.[0] | .metadata.namespace == "traefik" and .metadata.name == "traefik"
        and [.spec.ports[] | {port, protocol}] == [{port: 443, protocol: "TCP"}]
        and (.spec.loadBalancerSourceRanges // [] | length > 0)
        and [.status.loadBalancer.ingress[]?.ip] == [$ip])'
  }
  exp_cert()     { exp_each exp_cert_of; }
  exp_redirect() { exp_each exp_redirect_of; }
  echo "Exposure"
  check "every UI has a valid HTTPS certificate" exp_cert 6
  check "http:// redirects to https:// on every UI" exp_redirect 6
  check "no UI answers on the public entrypoint (404)" exp_public_404 3
  check "no route names the public entrypoint: Ingresses of class traefik, no IngressRoute" exp_public_config 3
  check "the only public load balancer Service is Traefik's, on port 443 and with source ranges" exp_public_lb 3
fi

# --- Storage (T9) -----------------------------------------------------------------
default_sc_count() { kubectl get storageclass -o json | jq '[.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true")] | length'; }
one_default_sc()   { [ "$(default_sc_count)" = 1 ]; }
local_path_default() {
  kubectl get storageclass local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' | grep -x true
}

echo "Storage"
check "exactly one default StorageClass" one_default_sc
if [ "$(values_cfg '.components.localPath.enabled')" = true ]; then
  check "local-path is the default StorageClass" local_path_default
fi

# --- Secrets backend: OpenBao (T10, T11) -------------------------------------------
if [ "$(values_cfg '.components.openbao.enabled')" = true ]; then
  # bao status exits 2 while sealed; the JSON is still valid.
  bao_status()   { kubectl -n openbao exec openbao-0 -- bao status -format=json 2>/dev/null || true; }
  bao_pvc()      { [ "$(kubectl -n openbao get pvc data-openbao-0 -o jsonpath='{.status.phase}')" = Bound ]; }
  bao_running()  { [ "$(kubectl -n openbao get pod openbao-0 -o jsonpath='{.status.phase}')" = Running ]; }
  bao_storage()  { bao_status | jq -e '.storage_type == "pebbledb"'; }

  init_file="$ENV_HOME/openbao-init.json"
  bao_init_file() { [ -f "$init_file" ] && [ "$(file_mode "$init_file")" = 600 ]; }
  bao_unsealed()  { bao_status | jq -e '.initialized == true and .sealed == false'; }
  bao_ui()        { [ "$(http_code bao /ui/)" = 200 ]; }
  # Configuration, read with the root token passed through stdin (never printed).
  bao_root_q()    { { jq -r '.root_token' "$init_file"; } | kubectl -n openbao exec -i openbao-0 -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"; }
  bao_kv2()       { bao_root_q 'bao secrets list -format=json' | jq -e '."secret/".options.version == "2"'; }
  bao_k8s_auth()  { bao_root_q 'bao auth list -format=json' | jq -e 'has("kubernetes/")'; }
  bao_policy()    { bao_root_q 'bao policy read external-secrets' | grep 'secret/data/platform_\*'; }
  bao_role()      { bao_root_q 'bao read -format=json auth/kubernetes/role/external-secrets' | jq -e '.data.policies | index("external-secrets")'; }
  # Every catalog key of this environment holds exactly the Mac's values (GKE plan §7, D14),
  # compared by hash; values are never shown. A key whose value is not on the Mac yet (a
  # provided value never loaded) is reported by name.
  bao_matches_mac() {
    local key want have bad=""
    # Keys go into a command run with the root token: check them first (lesson 0035).
    [ -z "$(catalog_problems)" ] || { echo "invalid catalog" >&2; return 1; }
    for key in $(catalog_keys); do
      [ -z "$(key_missing_names "$key")" ] || { bad="$bad $key(not on the Mac)"; continue; }
      want="$(key_payload "$key" | shasum -a 256 | cut -d' ' -f1)"
      have="$(bao_root_q "bao kv get -mount=secret -format=json $key 2>/dev/null" | jq -cjS '.data.data // empty' | shasum -a 256 | cut -d' ' -f1)"
      [ "$want" = "$have" ] || bad="$bad $key"
    done
    [ -z "$bad" ] || { echo "differs from the Mac:$bad" >&2; return 1; }
  }
  # Only flat keys (D16): the paths before 2026-12-23 are gone.
  bao_flat_only() { [ "$(bao_root_q 'bao kv list -mount=secret -format=json' | jq '[.[] | select(endswith("/"))] | length')" = 0 ]; }

  echo "Secrets backend (OpenBao)"
  check "data volume Bound (local-path provisions)" bao_pvc
  check "openbao-0 Running" bao_running 6
  check "persistent storage, not dev mode (pebbledb)" bao_storage
  check "init material in $init_file (600)" bao_init_file
  check "initialized and unsealed" bao_unsealed 6
  check "UI → 200 (http://bao.$DOMAIN/ui/)" bao_ui 6
  check "KV v2 mounted at secret/" bao_kv2
  check "Kubernetes auth enabled" bao_k8s_auth
  check "policy external-secrets (read-only on platform_*) loaded from Git" bao_policy
  check "role external-secrets bound to the policy" bao_role
  check "every catalog key equals the Mac's values (by hash, not shown)" bao_matches_mac
  check "only flat keys under secret/ (D16: no platform/ or services/ folders)" bao_flat_only
fi

# --- External Secrets Operator (T12) ----------------------------------------------
if [ "$(values_cfg '.components.externalSecrets.enabled')" = true ]; then
  eso_crds()     { for c in externalsecrets clustersecretstores secretstores; do kubectl get crd "$c.external-secrets.io" || return 1; done; }
  eso_ready()    { for d in external-secrets external-secrets-webhook external-secrets-cert-controller; do kubectl -n external-secrets rollout status "deploy/$d" --timeout=5s || return 1; done; }
  eso_sa()       { kubectl -n external-secrets get serviceaccount external-secrets; }
  eso_webhook()  { kubectl get validatingwebhookconfiguration -o json | jq -e '[.items[] | select(.metadata.name | test("externalsecret|secretstore")) | .webhooks[].clientConfig.caBundle // empty] | length > 0'; }
  eso_app_ok()   { [ "$(app_status external-secrets)" = Synced/Healthy ]; }

  echo "External Secrets Operator"
  check "CRDs installed (ExternalSecret, ClusterSecretStore, SecretStore)" eso_crds
  check "controller, webhook and cert-controller ready" eso_ready 6
  check "service account external-secrets/external-secrets" eso_sa
  check "webhook CA injected by the cert-controller" eso_webhook 6
  check "app Synced and Healthy (CA injection is not drift)" eso_app_ok 12
fi

# --- CloudNativePG operator (phase 1, T5) ------------------------------------------
if [ "$(values_cfg '.components.cloudnativePg.enabled')" = true ]; then
  cnpg_crds()   { for c in clusters poolers backups scheduledbackups; do kubectl get crd "$c.postgresql.cnpg.io" || return 1; done; }
  cnpg_ready()  { kubectl -n cnpg-system rollout status deploy/cnpg-cloudnative-pg --timeout=5s; }
  cnpg_webhook() { kubectl get mutatingwebhookconfiguration cnpg-mutating-webhook-configuration -o json | jq -e '[.webhooks[].clientConfig.caBundle // empty] | length > 0'; }
  cnpg_app_ok() { [ "$(app_status cloudnative-pg)" = Synced/Healthy ]; }

  # Where the environment turns the budgets off (GKE plan §9): with one, make sleep's drain of a
  # single-instance database waits for up to an hour.
  cnpg_no_pdb() {
    kubectl get clusters.postgresql.cnpg.io -A -o json | jq -e '(.items | length > 0) and all(.items[]; .spec.enablePDB == false)' >/dev/null || return 1
    kubectl get poddisruptionbudgets -A -o json | jq -e '[.items[] | select(.metadata.ownerReferences[]? | .kind == "Cluster" and (.apiVersion | startswith("postgresql.cnpg.io/")))] == []'
  }

  echo "CloudNativePG operator"
  check "CRDs installed (Cluster, Pooler, Backup, ScheduledBackup)" cnpg_crds
  check "operator ready" cnpg_ready 12
  check "webhook CA injected by the operator" cnpg_webhook 6
  check "app Synced and Healthy (CA injection is not drift)" cnpg_app_ok 12
  [ "$(values_cfg '.components.cloudnativePg.enablePDB' 2>/dev/null)" != false ] || check "no database has a PodDisruptionBudget (make sleep can drain the nodes)" cnpg_no_pdb 12
fi

# --- Backups of the databases (GKE T9, ADR 0030) -------------------------------------
# What the cluster shows. The backups themselves are read from the bucket: infra/<provider>/verify.sh.
if backups_on; then
  BK_DBS="litellm/litellm-db/litellm-secrets backstage/portal-db/backstage-secrets"   # <namespace>/<database>/<a Secret it must not read>
  bk_can() { kubectl auth can-i "$@" 2>/dev/null; }   # prints yes or no; no also exits 1
  # A database that archives and is not in BK_DBS would go unchecked.
  bk_all() {
    [ "$(kubectl get clusters.postgresql.cnpg.io -A -o json | jq -r '.items[] | select(any(.spec.plugins[]?; .name == "barman-cloud.cloudnative-pg.io")) | "\(.metadata.namespace)/\(.metadata.name)"' | sort)" = \
      "$(tr ' ' '\n' <<<"$BK_DBS" | cut -d/ -f1,2 | sort)" ]
  }
  bk_plugin() { kubectl -n cnpg-system rollout status deploy/barman-cloud --timeout=5s && [ "$(app_status cnpg-barman-plugin)" = Synced/Healthy ]; }
  # Asked to the API server, not read from the Roles. The yes of the first line is the control:
  # a database reads the Secret of its own password.
  bk_secrets() {
    local d ns db other as v sa=system:serviceaccount:cnpg-system:plugin-barman-cloud
    for d in $BK_DBS; do
      IFS=/ read -r ns db other <<<"$d"
      as="system:serviceaccount:$ns:$db"
      kubectl -n "$ns" get "secret/$other" -o name || return 1
      kubectl -n "$ns" get role "$db-barman-cloud" -o name || return 1
      [ "$(bk_can get "secret/$db-credentials" -n "$ns" --as="$as")" = yes ] || return 1
      [ "$(bk_can get "objectstores.barmancloud.cnpg.io/$db" -n "$ns" --as="$as")" = yes ] || return 1
      [ "$(bk_can get "secret/$other" -n "$ns" --as="$as")" = no ] || return 1
      for v in get list watch; do
        [ "$(bk_can "$v" secrets -n "$ns" --as="$as")" = no ] && [ "$(bk_can "$v" secrets -n "$ns" --as="$sa")" = no ] || return 1
      done
    done
    [ "$(bk_can list objectstores.barmancloud.cnpg.io -A --as="$sa")" = yes ] || return 1
    for v in get list watch create delete; do [ "$(bk_can "$v" secrets -A --as="$sa")" = no ] || return 1; done
  }
  # By trying: closes the current WAL segment, with an empty record in it, and waits up to 60 s for
  # Postgres to count it as archived. Its counters alone are not enough: without a way to the
  # bucket Barman hangs, and no failure is counted for a long time. Meanwhile the WAL stays on the
  # volume and fills it.
  bk_archived() {   # bk_archived <namespace> <database>
    local wal i
    bk_sql() { kubectl -n "$1" exec "$2-1" -c postgres -- psql -tAc "$3"; }
    bk_sql "$1" "$2" "select pg_logical_emit_message(true, 'kruzer-verify', '')" || return 1
    wal="$(bk_sql "$1" "$2" "select pg_walfile_name(pg_switch_wal())")" || return 1
    [[ "$wal" =~ ^[0-9A-F]{24}$ ]] || return 1
    for ((i = 0; i < 12; i++)); do
      [ "$(bk_sql "$1" "$2" "select coalesce(last_archived_wal, '') >= '$wal' from pg_stat_archiver")" = t ] && return 0
      sleep 5
    done
    return 1
  }
  echo "Backups of the databases"
  check "the Barman Cloud plugin is ready" bk_plugin 12
  check "the databases with a backup are the ones checked here" bk_all
  check "neither the plugin nor a database reads other Secrets" bk_secrets 2
  for bk_db in $BK_DBS; do
    IFS=/ read -r bk_ns bk_name _ <<<"$bk_db"
    bk_try() { bk_archived "$bk_ns" "$bk_name"; }
    check "$bk_name sends its WAL to the bucket (a segment closed now is archived)" bk_try
  done
fi

# --- ClusterSecretStore (T13) -----------------------------------------------------
if [ "$(values_cfg '.components.secretStores.enabled')" = true ]; then
  backend="$(values_cfg '.components.secretStores.backend')"
  store_ready()   { kubectl get clustersecretstore "$1" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  platform_ready() { store_ready platform-secrets; }
  services_ready() { store_ready service-secrets; }
  shared_ready()   { store_ready shared-secrets; }
  store_backend() { [ "$(kubectl get clustersecretstores -o json | jq -r --arg b "$backend" '[.items[] | select(.metadata.labels["kruzer.io/secrets-backend"] == $b)] | length')" = 3 ]; }
  only_stores()   { [ "$(kubectl get clustersecretstores -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | sort | tr '\n' ' ')" = "platform-secrets service-secrets shared-secrets " ]; }

  # Isolation (D7): a throwaway namespace labelled as a service may use service-secrets: a
  # throwaway value at services_<namespace>_example must reach a Secret there. Not
  # platform-secrets: admission refuses the ExternalSecret (service-external-secrets, ADR 0029,
  # tried under "Services"), and behind it the store's namespace condition, compared here.
  # shared-secrets (ADR 0027) reads services_shared_* there and nothing else: a platform_* key
  # and another namespace's key, both existing, are refused by the backend.
  # The namespace and the throwaway value are deleted afterwards.
  ISO_NS=kruzer-verify-isolation
  # Its own key: service-secrets reads only services_<namespace>_* (phase 2 plan D13, D16).
  # On OpenBao the value is written here; on Secret Manager it is the catalog's
  # verify-isolation, because a new secret's IAM binding takes minutes to work.
  ISO_PATH=services_${ISO_NS}_example
  # Another namespace's secret it must never read (the sandboxes' LiteLLM key).
  ISO_OTHER=services_agent-runs_litellm-create-pr
  iso_value_put() {
    [ "$(values_cfg '.components.openbao.enabled')" = true ] || return 0
    printf 'verify-%s' "$(openssl rand -hex 4)" | bao_root "bao kv put -mount=secret $ISO_PATH message=- >/dev/null"
  }
  iso_value_delete() {
    [ "$(values_cfg '.components.openbao.enabled')" = true ] || return 0
    bao_root "bao kv metadata delete -mount=secret $ISO_PATH" </dev/null >/dev/null 2>&1 || true
  }
  iso_setup() {
    iso_value_put
    kubectl create namespace "$ISO_NS" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/service=verify -o yaml | kubectl apply -f - >/dev/null
    for store in service-secrets other shared shared-platform shared-other; do
      case "$store" in
        service-secrets)  ref="$ISO_PATH"; prop=message; via=service-secrets ;;
        other)            ref="$ISO_OTHER"; prop=key; via=service-secrets ;;
        shared)           ref="services_shared_ghcr-pull"; prop=token; via=shared-secrets ;;
        shared-platform)  ref="platform_demo_example"; prop=message; via=shared-secrets ;;
        shared-other)     ref="$ISO_OTHER"; prop=key; via=shared-secrets ;;
      esac
      kubectl apply -f - >/dev/null <<EOF
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: { name: via-$store, namespace: $ISO_NS }
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: $via }
  target: { name: via-$store }
  data:
    - secretKey: value
      remoteRef: { key: $ref, property: $prop }
EOF
    done
  }
  es_not_ready() { kubectl -n "$ISO_NS" get externalsecret "via-$1" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "False"'; }
  platform_store_closed() {
    kubectl get clustersecretstore platform-secrets -o json \
      | jq -e '.spec.conditions == [{namespaceSelector: {matchExpressions: [{key: "kruzer.io/service", operator: "DoesNotExist"}]}}]'
  }
  iso_services_allowed() { [ -n "$(kubectl -n "$ISO_NS" get secret via-service-secrets -o jsonpath='{.data.value}')" ]; }
  iso_shared_allowed()   { [ -n "$(kubectl -n "$ISO_NS" get secret via-shared -o jsonpath='{.data.value}')" ]; }
  # The backend itself said no (403), not a typo: no Secret, and its words in ESO's log
  # (lesson 0006). Secret Manager says the same of a secret that does not exist, so the keys
  # are existing ones (on gcpsm, infra/gke/verify.sh checks every catalog key exists).
  case "$backend" in
    openbao) DENIED="permission denied" ;;
    *)       DENIED="PermissionDenied" ;;
  esac
  backend_denied() {   # backend_denied <name>: the ExternalSecret via-<name>
    es_not_ready "$1" || return 1
    ! kubectl -n "$ISO_NS" get secret "via-$1" >/dev/null 2>&1 || return 1
    kubectl -n external-secrets logs deploy/external-secrets --since=5m \
      | grep "\"via-$1\"" | grep "$ISO_NS" | grep "$DENIED" >/dev/null
  }
  # A SecretStore without credentials reads as ESO itself, whose account must read nothing
  # (ADR 0029). In a namespace without the service label: with it, admission refuses the store.
  OWN_NS=kruzer-verify-own-store
  OWN_ES="own-$RANDOM$RANDOM"   # new on every run: the log lines of the last one do not count
  own_setup() {
    kubectl create namespace "$OWN_NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    kubectl apply -f - >/dev/null <<EOF
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata: { name: own, namespace: $OWN_NS }
spec: { provider: { gcpsm: { projectID: $(cluster_cfg '.gcp.project') } } }
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: { name: $OWN_ES, namespace: $OWN_NS }
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: SecretStore, name: own }
  target: { name: $OWN_ES }
  data: [{ secretKey: value, remoteRef: { key: platform_demo_example, property: message } }]
EOF
  }
  own_denied() {
    kubectl -n "$OWN_NS" get externalsecret "$OWN_ES" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "False"' || return 1
    ! kubectl -n "$OWN_NS" get secret "$OWN_ES" >/dev/null 2>&1 || return 1
    kubectl -n external-secrets logs deploy/external-secrets --since=5m | grep "$OWN_ES" | grep "$DENIED" >/dev/null
  }
  iso_other_denied()           { backend_denied other; }
  iso_shared_platform_denied() { backend_denied shared-platform; }
  iso_shared_other_denied()    { backend_denied shared-other; }

  # The readers of platform-secrets and shared-secrets on gcpsm (ADR 0027, 0029): the live store
  # names the account of platform/secret-stores/values.yaml, its token is not mounted and no
  # pod runs as it.
  SS_VALUES="$REPO_ROOT/platform/secret-stores/values.yaml"
  reader_of() {   # reader_of <store>: the reader the functions below look at
    READER_STORE="$1"
    READER="$(yq -r ".serviceAccounts.\"$1\".name" "$SS_VALUES")"
    READER_NS="$(yq -r ".serviceAccounts.\"$1\".namespace" "$SS_VALUES")"
  }
  reader_plain() { [[ $READER =~ $PLAIN_NAME_RE && $READER_NS =~ $PLAIN_NAME_RE ]]; }   # arguments to kubectl (lesson 0035)
  reader_unused() {
    reader_plain || return 1
    kubectl get clustersecretstore "$READER_STORE" -o json | jq -e --arg n "$READER" --arg ns "$READER_NS" \
      '.spec.provider.gcpsm.auth.workloadIdentity.serviceAccountRef | .name == $n and .namespace == $ns' >/dev/null || return 1
    kubectl -n "$READER_NS" get serviceaccount "$READER" -o json | jq -e '.automountServiceAccountToken == false' >/dev/null || return 1
    kubectl -n "$READER_NS" get pods -o json | jq -e --arg n "$READER" '[.items[] | select(.spec.serviceAccountName == $n)] | length == 0' >/dev/null
  }
  # Who could act as the reader: every subject whose RBAC, cluster-wide or in the reader's
  # namespace, allows minting its token (serviceaccounts/token, a token Secret), running a pod
  # as it (pods, or a workload's template), acting as ESO, which mints its tokens (ESO's own
  # token, changing or entering its pod, the kubelet through nodes/proxy), or impersonating or
  # escalating. Prints "Kind:namespace/name" per subject outside the allowlist;
  # fails if it cannot read RBAC or misses ESO's own grant (the positive control).
  # RBAC only: people and GCP accounts with GKE's IAM roles are not in it.
  reader_extra_grants() {
    local subjects
    reader_plain || return 1
    # shellcheck disable=SC2016  # $sa, $ns… are jq variables
    subjects="$(kubectl get clusterroles,roles,clusterrolebindings,rolebindings -A -o json | jq -r --arg sa "$READER" --arg ns "$READER_NS" '
      def has_any($xs): any(.[]?; . as $x | $xs | index($x));
      def grants:
        (.apiGroups // []) as $g | (.resources // []) as $r | (.verbs // []) as $v | (.resourceNames // []) as $n
        | (($g | has_any(["", "*"])) and (
             (($r | has_any(["*", "*/*", "*/token", "serviceaccounts/*", "serviceaccounts/token"])) and ($v | has_any(["create", "*"]))
               and (($n | length) == 0 or ($n | index($sa)) or ($n | index("external-secrets"))))
             or (($r | has_any(["*", "secrets"])) and ($v | has_any(["create", "*"])))
             or (($r | has_any(["*", "pods"])) and ($v | has_any(["create", "update", "patch", "*"])))
             or (($r | has_any(["*", "*/*", "*/proxy", "nodes/*", "nodes/proxy"])) and ($v | has_any(["get", "create", "*"])))
             or (($r | has_any(["*", "*/*", "pods/*", "*/exec", "*/attach", "*/ephemeralcontainers", "pods/exec", "pods/attach", "pods/ephemeralcontainers"]))
               and ($v | has_any(["create", "get", "update", "patch", "*"])))
             or (($r | has_any(["*", "replicationcontrollers"])) and ($v | has_any(["create", "update", "patch", "*"])))))
          or (($g | has_any(["apps", "batch", "*"])) and ($v | has_any(["create", "update", "patch", "*"]))
             and ($r | has_any(["*", "deployments", "daemonsets", "statefulsets", "replicasets", "jobs", "cronjobs"])))
          or ($v | has_any(["impersonate", "bind", "escalate"]));
      ([.items[] | select(.kind == "ClusterRole" or .kind == "Role")
        | {key: "\(.kind)/\(.metadata.namespace // "")/\(.metadata.name)", value: any(.rules[]?; grants)}] | from_entries) as $roles
      | [.items[] | select(.kind == "ClusterRoleBinding" or (.kind == "RoleBinding" and .metadata.namespace == $ns))
        | . as $b | select($roles["\(.roleRef.kind)/\(if .roleRef.kind == "Role" then $b.metadata.namespace else "" end)/\(.roleRef.name)"])
        | .subjects[]? | "\(.kind):\(.namespace // "")/\(.name)"] | unique | .[]')" || return 1
    grep -xF 'ServiceAccount:external-secrets/external-secrets' <<<"$subjects" >/dev/null || return 1
    # Allowed: ESO (it reads through the store); Kubernetes' and GKE's own control plane;
    # the platform operators whose job is creating workloads or Secrets in any namespace.
    # A new operator with such a grant fails the check until it is added here, on purpose.
    awk '
      /^ServiceAccount:external-secrets\/external-secrets$/ { next }
      /^Group:\/system:masters$/ || /^ServiceAccount:kube-system\// { next }
      /^User:[^\/]*\/system:(kube-controller-manager|cloud-controller-manager|cluster-autoscaler|gke-common-webhooks|gke-volume-populator-controller|kubestore-collector|metrics-server-nanny)$/ { next }
      /^User:[^\/]*\/kube-apiserver$/ { next }   # it talks to the kubelets
      /^ServiceAccount:argocd\/argocd-(application-controller|server)$/ { next }
      /^ServiceAccount:cert-manager\/cert-manager$/ { next }
      /^ServiceAccount:monitoring\/monitoring-kube-prometheus-operator$/ { next }
      /^ServiceAccount:cnpg-system\/cnpg-cloudnative-pg$/ { next }
      { printf " %s", $0 }' <<<"$subjects"
  }

  echo "ClusterSecretStores (platform-secrets, service-secrets, shared-secrets)"
  check "platform-secrets Ready (ESO authenticates to $backend)" platform_ready 12
  check "service-secrets Ready (ESO authenticates to $backend)" services_ready 12
  check "shared-secrets Ready (ESO authenticates to $backend)" shared_ready 12
  check "the three use the env backend ($backend)" store_backend
  check "they are the only ClusterSecretStores (ExternalSecrets never name a backend)" only_stores
  iso_setup
  check "a service namespace can use service-secrets (a value at $ISO_PATH reaches a Secret)" iso_services_allowed 24
  check "platform-secrets is closed to service namespaces (the store's condition)" platform_store_closed
  check "a service namespace reads services_shared_* through shared-secrets (ghcr-pull)" iso_shared_allowed 24
  check "a service namespace cannot read another's secrets ($ISO_OTHER: no Secret, $backend: $DENIED)" iso_other_denied 12
  check "shared-secrets refuses a platform_* key (no Secret, $backend: $DENIED)" iso_shared_platform_denied 12
  check "shared-secrets refuses another service's key ($ISO_OTHER: no Secret, $backend: $DENIED)" iso_shared_other_denied 12
  if [ "$backend" = gcpsm ]; then
    own_setup
    check "ESO's own account reads nothing (a SecretStore without credentials: no Secret, $DENIED)" own_denied 12
    kubectl delete namespace "$OWN_NS" --wait=false >/dev/null 2>&1 || true
    for store in platform-secrets shared-secrets; do
      reader_of "$store"
      check "$store reads as $READER_NS/$READER: token not mounted, no pod runs as it" reader_unused
      if extra="$(reader_extra_grants)"; then
        if [ -z "$extra" ]; then
          pass "only ESO, the control plane and the platform's operators could act as $READER (RBAC)"
        else
          fail "RBAC lets others act as $READER_NS/$READER (create pods, tokens or Secrets there):$extra"
        fi
      else
        fail "could not read who may act as $READER_NS/$READER (RBAC)"
      fi
    done
  fi
  kubectl delete namespace "$ISO_NS" --wait=false >/dev/null 2>&1 || true
  iso_value_delete
fi

# --- Image pull secret ghcr-pull (phase 1, T7; plan D6, D7) ---------------------------
# Two throwaway namespaces labelled registry-pull=true, one of them also a service: each
# must get ghcr-pull through its own store, and GHCR must accept the credential inside.
# The token goes from the Secret to curl through stdin (-K -): never printed.
if [ "$(values_cfg '.components.registryPull.enabled')" = true ]; then
  RP_PLATFORM=kruzer-verify-pull-platform
  RP_SERVICE=kruzer-verify-pull-service
  REGISTRY="$(values_cfg '.registry')"
  rp_setup() {
    kubectl create namespace "$RP_PLATFORM" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/registry-pull=true -o yaml | kubectl apply -f - >/dev/null
    kubectl create namespace "$RP_SERVICE" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/registry-pull=true kruzer.io/service=verify -o yaml | kubectl apply -f - >/dev/null
  }
  ces_ready() {
    for c in ghcr-pull-platform ghcr-pull-services; do
      kubectl get clusterexternalsecret "$c" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' || return 1
    done
  }
  pull_secret_type() { [ "$(kubectl -n "$1" get secret ghcr-pull -o jsonpath='{.type}')" = kubernetes.io/dockerconfigjson ]; }
  pull_secret_works() {
    local pw
    pw="$(kubectl -n "$1" get secret ghcr-pull -o json | jq -r '.data[".dockerconfigjson"]' | base64 -d | jq -r --arg r "$REGISTRY" '.auths[$r].password')"
    [ -n "$pw" ] || return 1
    printf 'user = "kruzer:%s"\n' "$pw" \
      | curl -sf --max-time 10 -K - "https://$REGISTRY/token?service=$REGISTRY&scope=repository:$REPO_SLUG:pull" | jq -e '.token | length > 0'
  }
  # Every service namespace that asks for it (one is planted above) has ghcr-pull Ready,
  # through shared-secrets.
  rp_services_ready() {
    local names ns
    names="$(kubectl get namespaces -l kruzer.io/service,kruzer.io/registry-pull=true -o json \
      | jq -r '.items[] | select(.status.phase == "Active") | .metadata.name')" || return 1
    [ -n "$names" ] || return 1
    while IFS= read -r ns; do
      kubectl -n "$ns" get externalsecret ghcr-pull -o json | jq -e '.spec.secretStoreRef.name == "shared-secrets"
        and any(.status.conditions[]?; .type == "Ready" and .status == "True")' >/dev/null || return 1
    done <<<"$names"
  }
  rp_platform_type() { pull_secret_type "$RP_PLATFORM"; }
  rp_service_type()  { pull_secret_type "$RP_SERVICE"; }
  rp_platform_ok()   { pull_secret_works "$RP_PLATFORM"; }
  rp_service_ok()    { pull_secret_works "$RP_SERVICE"; }

  echo "Image pull secret ghcr-pull"
  check "ClusterExternalSecrets ghcr-pull-platform and ghcr-pull-services Ready" ces_ready 12
  rp_setup
  check "a platform namespace gets ghcr-pull (dockerconfigjson, through platform-secrets)" rp_platform_type 24
  check "a service namespace gets ghcr-pull (dockerconfigjson, through shared-secrets)" rp_service_type 24
  check "ghcr-pull is Ready in every service namespace, through shared-secrets" rp_services_ready 12
  check "$REGISTRY accepts the credential from the platform namespace" rp_platform_ok 6
  check "$REGISTRY accepts the credential from the service namespace too" rp_service_ok 6
  kubectl delete namespace "$RP_PLATFORM" "$RP_SERVICE" --wait=false >/dev/null 2>&1 || true
fi

# --- The portal: Backstage + its Postgres (phase 1, T10 and T12; criterion 11) --------
if [ "$(values_cfg '.components.backstage.enabled // false')" = true ]; then
  BS_NS=backstage
  BS_IMAGE="$(values_cfg '.registry')/$(values_cfg '.github.owner')/$(values_cfg '.components.backstage.image.repository'):$(values_cfg '.components.backstage.image.tag')"
  bs_app_ok()   { [ "$(app_status backstage)" = Synced/Healthy ]; }
  bs_db_ok()    { kubectl -n "$BS_NS" get cluster portal-db -o json | jq -e '.status.phase == "Cluster in healthy state"'; }
  bs_secrets()  {
    for es in portal-db-credentials backstage-secrets; do
      kubectl -n "$BS_NS" get externalsecret "$es" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' || return 1
    done
  }
  bs_ready()    { kubectl -n "$BS_NS" rollout status deploy/backstage --timeout=5s; }
  bs_image()    { [ "$(kubectl -n "$BS_NS" get deploy backstage -o jsonpath='{.spec.template.spec.containers[0].image}')" = "$BS_IMAGE" ]; }
  bs_health()   { [ "$(http_code portal /healthcheck)" = 200 ]; }
  # Over plain HTTP the CSP must not ask the browser to upgrade requests to HTTPS: with
  # it, every script fails on the self-signed certificate and the page is black.
  bs_csp_http() {
    local resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:$PORT:$INGRESS_IP")
    ! curl -sI --max-time 10 ${resolve[@]+"${resolve[@]}"} "$SCHEME://portal.$DOMAIN/" | grep -i '^content-security-policy' | grep 'upgrade-insecure-requests' >/dev/null
  }
  # The read-only Argo CD token (T10): it lists applications and may not sync one.
  # It goes from the Secret into curl's config through stdin, never on a command line.
  argocd_with_token() {
    local method=$1 path=$2 resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "argocd.$DOMAIN:$PORT:$INGRESS_IP")
    kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath='{.data.ARGOCD_TOKEN}' | base64 -d \
      | bearer_config \
      | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -K - -X "$method" ${resolve[@]+"${resolve[@]}"} \
          -H 'Content-Type: application/json' ${3:+-d "$3"} "$SCHEME://argocd.$DOMAIN/api/v1$path"
  }
  bs_token_reads()   { [ "$(argocd_with_token GET /applications)" = 200 ]; }
  # A well-formed sync request (JSON body, dry run), so the only possible rejection is
  # the permission one: without a body Argo CD answers 415 before checking permissions.
  bs_token_no_sync() { [ "$(argocd_with_token POST /applications/backstage/sync '{"dryRun": true}')" = 403 ]; }

  # Criterion 11: data in the portal's Postgres survives a restart of the Backstage pod.
  # A marker row is written, the pod is deleted, and the row must still be there.
  psql_portal() { kubectl -n "$BS_NS" exec portal-db-1 -c postgres -- psql -d backstage -tAc "$1"; }
  BS_MARK="verify-$(openssl rand -hex 4)"
  bs_persist() {
    psql_portal "CREATE TABLE IF NOT EXISTS kruzer_verify (id text PRIMARY KEY, at timestamptz DEFAULT now()); INSERT INTO kruzer_verify (id) VALUES ('$BS_MARK');" >/dev/null || return 1
    kubectl -n "$BS_NS" delete pod -l app.kubernetes.io/component=backstage --wait=true >/dev/null || return 1
    kubectl -n "$BS_NS" rollout status deploy/backstage --timeout=180s >/dev/null || return 1
    [ "$(psql_portal "SELECT count(*) FROM kruzer_verify WHERE id = '$BS_MARK'")" = 1 ] || return 1
    psql_portal "DELETE FROM kruzer_verify WHERE id = '$BS_MARK'" >/dev/null
  }

  # Sign-in (T16, moved from T12): GitHub with the OAuth App of the values, and the
  # callback on this environment's portal hostname (plan D3).
  bs_signin() {
    local loc resolve=() cb
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:$PORT:$INGRESS_IP")
    loc="$(curl -s -o /dev/null -w '%{redirect_url}' --max-time 10 ${resolve[@]+"${resolve[@]}"} "$SCHEME://portal.$DOMAIN/api/auth/github/start?env=production")"
    cb="$(jq -rn --arg u "$SCHEME://portal.$DOMAIN/api/auth/github/handler/frame" '$u|@uri')"
    [[ "$loc" == https://github.com/login/oauth/authorize?* ]] &&
      [[ "$loc" == *"client_id=$(values_cfg '.github.oauthClientId')"* ]] &&
      [[ "$loc" == *"redirect_uri=$cb"* ]]
  }
  # The portal's API with the static MCP token (plan D8), read from the Secret through
  # stdin: never printed, never on a command line.
  portal_api() {
    local resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:$PORT:$INGRESS_IP")
    kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath='{.data.MCP_TOKEN}' | base64 -d \
      | bearer_config \
      | curl -sf --max-time 60 -K - ${resolve[@]+"${resolve[@]}"} "$SCHEME://portal.$DOMAIN/api$1"
  }
  bs_components() {
    local names
    names="$(portal_api '/catalog/entities/by-query?filter=kind=component' | jq -r '[.items[].metadata.name] | sort | join(" ")')"
    [[ " $names " == *" kruzer-platform "* && " $names " == *" kruzer-portal "* ]]
  }
  bs_user() { portal_api '/catalog/entities/by-name/user/default/devjuank' | jq -e '.metadata.name == "devjuank"'; }
  # TechDocs are built on demand: trigger the build, then the metadata and the site's
  # home page (index.html, where the portal opens the docs) must be served.
  bs_techdocs() {
    local c
    for c in kruzer-platform kruzer-portal; do
      portal_api "/techdocs/sync/default/component/$c" >/dev/null || true
      portal_api "/techdocs/metadata/techdocs/default/component/$c" | jq -e --arg c "$c" '.site_name == $c' || return 1
      portal_api "/techdocs/static/docs/default/component/$c/index.html" | grep "<title>" >/dev/null || return 1
    done
  }
  bs_links() {
    portal_api '/catalog/entities/by-name/component/default/kruzer-portal' \
      | jq -e --arg u "$SCHEME://argocd.$DOMAIN/applications/argocd/backstage" '[.metadata.links[]?.url] | index($u) != null'
  }

  # The platform MCP (plan §8, §12): JSON-RPC over HTTP with a static token, through
  # stdin. Stateless calls: the server answers tools/* without a session. MCP_KEY picks
  # the token (ADR 0011): MCP_TOKEN (Claude Code), MCP_AGENTS_TOKEN, MCP_RUNTIME_TOKEN.
  # MCP_SERVER picks the server: empty is the default one (every tool), /agents the sandboxes'.
  mcp_rpc() {
    local resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:$PORT:$INGRESS_IP")
    kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath="{.data.${MCP_KEY:-MCP_TOKEN}}" | base64 -d \
      | bearer_config \
      | curl -sf --max-time 120 -K - ${resolve[@]+"${resolve[@]}"} -X POST \
          -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
          -d "$1" "$SCHEME://portal.$DOMAIN/api/mcp-actions/v1${MCP_SERVER:-}" \
      | sed 's/^data: //' | grep '^{'
  }
  # A tool's result as JSON (structured content, or the text content).
  mcp_tool() {
    mcp_rpc "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: $n, arguments: $a}}')" \
      | jq -e '.result | select(.isError != true) | .structuredContent // (.content[0].text | fromjson)'
  }
  mcp_tools() {
    [ "$(mcp_rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | jq -r '[.result.tools[].name] | sort | join(" ")')" \
      = "create_service find_service get_deploy_status get_service_docs list_templates search_knowledge" ]
  }
  # search_knowledge (phase 2 D11, criterion 13): the platform's lessons and ADRs.
  mcp_knowledge() {
    mcp_tool search_knowledge '{"query":"yq -i"}' | jq -e '.results[0].path | startswith("docs/lessons/0004-")' &&
      mcp_tool search_knowledge '{"query":"secrets","limit":10}' | jq -e '[.results[].path | select(startswith("docs/decisions/0006-"))] | length == 1'
  }
  create_dry() { mcp_tool create_service '{"name":"verify-token-check","description":"make verify: token check"}' | jq -e '.dryRun == true'; }
  # The agents' server (phase 2 plan D18): only the read-only tools, for listing and for calling.
  # The call must fail because the server does not have the tool, not for another reason: the
  # same token does run it at the default server, which only the sandboxes' network closes
  # (tried from a sandbox below, "Agents' sandboxes").
  mcp_agents_tools() {
    [ "$(MCP_KEY=MCP_AGENTS_TOKEN MCP_SERVER=/agents mcp_rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | jq -r '[.result.tools[].name] | sort | join(" ")')" \
      = "find_service get_deploy_status get_service_docs list_templates search_knowledge" ]
  }
  mcp_agents_read() { MCP_KEY=MCP_AGENTS_TOKEN MCP_SERVER=/agents mcp_find; }
  mcp_agents_no_create() {
    MCP_SERVER=/agents create_refused '{"name":"verify-token-check","description":"make verify: token check"}' 'Action "create_service" not found'
  }
  # For every caller (kruzer-portal #13): create_service refuses the template's hidden
  # parameters (org, approver) and line breaks, here with the agents' token at the default
  # server. The error must be that refusal, not any failure. Dry runs: nothing is created.
  create_refused() {  # <arguments JSON> <expected error, regex>
    MCP_KEY=MCP_AGENTS_TOKEN mcp_rpc "$(jq -nc --argjson a "$1" '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_service", arguments: $a}}')" \
      | jq -e --arg re "$2" '(.result.isError == true or .error != null)
          and ((.result.content[0].text // .error.message // "") | test($re; "i"))' >/dev/null
  }
  mcp_hidden_refused() {
    create_refused '{"name":"verify-token-check","description":"make verify: hidden","parameters":{"org":"someone-else"}}' 'not by the caller' &&
      create_refused '{"name":"verify-token-check","description":"make verify: hidden","parameters":{"approver":"someone-else"}}' 'not by the caller' &&
      create_refused '{"name":"verify-token-check","description":"make verify:\nline break"}' 'line breaks'
  }
  mcp_runtime_create()  { MCP_KEY=MCP_RUNTIME_TOKEN create_dry; }
  # The sandboxes' copy of mcp-agents is the portal's (compared by hash, never printed).
  mcp_agents_copy() {
    [ "$(kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath='{.data.MCP_AGENTS_TOKEN}' | base64 -d | shasum -a 256)" \
      = "$(kubectl -n agent-runs get secret mcp-agents -o jsonpath='{.data.token}' | base64 -d | shasum -a 256)" ] &&
      [ -n "$(kubectl -n agent-runs get secret mcp-agents -o jsonpath='{.data.token}')" ]
  }
  mcp_find() {
    mcp_tool find_service '{"query":"kruzer-portal"}' \
      | jq -e --arg r "https://github.com/$(values_cfg '.github.owner')/kruzer-portal" '[.services[].repo] | index($r) != null'
  }
  mcp_deploy() {
    mcp_tool get_deploy_status '{"name":"kruzer-portal"}' \
      | jq -e '.application == "backstage" and (.environments[0] | .sync == "Synced" and .health == "Healthy")'
  }
  # Claude Code's headersHelper (make mcp-setup) produces the header from the cluster.
  mcp_helper() { "$REPO_ROOT/scripts/mcp-headers.sh" | jq -e '.Authorization | startswith("Bearer ") and length > 20'; }

  echo "Portal (Backstage)"
  check "app Synced and Healthy" bs_app_ok 24
  check "Postgres portal-db healthy (CloudNativePG)" bs_db_ok 24
  check "secrets synced from the backend (portal-db-credentials, backstage-secrets)" bs_secrets 12
  check "Backstage ready" bs_ready 24
  check "runs the image pinned in values.yaml ($BS_IMAGE)" bs_image
  check "portal answers through the ingress ($SCHEME://portal.$DOMAIN/healthcheck)" bs_health 24
  [ "$SCHEME" != http ] || check "the portal's CSP does not upgrade HTTP requests to HTTPS (no TLS here)" bs_csp_http 24
  check "Argo CD token of the portal can read applications" bs_token_reads 6
  check "Argo CD token of the portal cannot sync (read-only)" bs_token_no_sync 6
  check "Postgres data survives a restart of the Backstage pod (criterion 11)" bs_persist
  check "platform MCP lists exactly its 6 tools" mcp_tools 12
  check "MCP search_knowledge: \"yq -i\" finds lesson 0004 first, \"secrets\" finds ADR 0006 (criterion 13)" mcp_knowledge 12
  check "MCP find_service finds kruzer-portal's repo" mcp_find 6
  check "MCP get_deploy_status: the portal is Synced and Healthy" mcp_deploy 6
  check "MCP headersHelper for Claude Code (scripts/mcp-headers.sh) produces the header" mcp_helper
  check "the agents' MCP server lists exactly its 5 read-only tools (plan D18)" mcp_agents_tools 6
  check "the agents' MCP server with their token (mcp-agents): find_service works" mcp_agents_read 6
  check "the agents' MCP server does not run create_service, even as a dry run" mcp_agents_no_create 6
  check "MCP create_service refuses the template's hidden parameters (org, approver) and line breaks" mcp_hidden_refused 6
  check "MCP with the runtime's token (mcp-runtime): create_service dry run works" mcp_runtime_create 6
  [ "$(values_cfg '.components.agents.enabled // false')" != true ] || check "the sandboxes' mcp-agents token is the portal's (agent-runs/mcp-agents, by hash)" mcp_agents_copy 12
  check "sign-in redirects to GitHub with the OAuth App and this portal's callback (criterion 2)" bs_signin 12
  check "catalog has kruzer-platform and kruzer-portal (GitHub discovery; criterion 3)" bs_components 60
  check "catalog has the user devjuank (catalog/org.yaml)" bs_user 12
  check "TechDocs of kruzer-platform and kruzer-portal build and serve (criterion 3)" bs_techdocs 12
  check "kruzer-portal has its Argo CD link (catalog module, environment URLs)" bs_links 24
fi

# --- External Secrets end to end (T14, acceptance criterion 7) ----------------------
# Writes a new random value to the demo path in the backend and checks that it reaches
# the Kubernetes Secret. Values are compared by hash and never printed.
if [ "$(values_cfg '.components.secretsDemo.enabled')" = true ] && [ "$(values_cfg '.components.openbao.enabled')" = true ]; then
  sha()          { shasum -a 256 | cut -d' ' -f1; }
  es_synced()    { kubectl -n kruzer-demo get externalsecret example -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  demo_secret()  { kubectl -n kruzer-demo get secret example -o jsonpath='{.data.message}' | base64 -d; }
  demo_exists()  { [ -n "$(demo_secret)" ]; }
  demo_matches() { [ "$(demo_secret | sha)" = "$expected_sha" ]; }

  echo "External Secrets end to end (OpenBao → Secret)"
  check "ExternalSecret kruzer-demo/example synced" es_synced 36   # ESO backs off after a sealed backend
  check "Secret kruzer-demo/example exists" demo_exists 6
  new_value="verify-$(openssl rand -hex 12)"
  expected_sha="$(printf '%s' "$new_value" | sha)"
  # Like bao_root_q, but forwards the caller's stdin after the token line.
  bao_root_in() { { jq -r '.root_token' "$init_file"; cat; } | kubectl -n openbao exec -i openbao-0 -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"; }
  if printf '%s' "$new_value" | bao_root_in 'bao kv put -mount=secret platform_demo_example message=-' >/dev/null 2>&1; then
    unset new_value
    check "a new value in OpenBao reaches the Secret (≤ 2 min, compared by hash)" demo_matches 24
  else
    fail "could not write a new value to OpenBao"
  fi
  # The Mac is the source of truth: put its value back, so OpenBao matches it again.
  expected_sha="$(sha < "$(secret_file demo-message)")"
  openbao_load platform_demo_example >/dev/null
  check "the Mac's demo value is back in OpenBao and reaches the Secret" demo_matches 24
fi

# --- Observability: Prometheus, Grafana, Alertmanager (T15, criteria 6 and 8) -------
if [ "$(values_cfg '.components.monitoring.enabled')" = true ]; then
  # Grafana API as admin. The password goes from the Secret to curl through stdin
  # (-K -): never printed, never on a command line.
  grafana_api() {
    local path=$1 resolve=() pw
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "grafana.$DOMAIN:$PORT:$INGRESS_IP")
    pw="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
    printf 'user = "admin:%s"\n' "$pw" | curl -sf --max-time 10 -K - ${resolve[@]+"${resolve[@]}"} "$SCHEME://grafana.$DOMAIN$path"
  }
  grafana_secret() { kubectl -n monitoring get externalsecret grafana-admin -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  grafana_login()  { grafana_api /api/user | jq -e '.login == "admin"'; }
  grafana_dash()   { [ "$(grafana_api '/api/search?type=dash-db' | jq 'length')" -gt 10 ]; }
  grafana_data()   { grafana_api '/api/datasources/proxy/uid/prometheus/api/v1/query?query=up' | jq -e '.data.result | length > 0'; }
  # Criterion 6: what Git says is what the running Grafana uses.
  grafana_git()    {
    local want
    want="$(yq -r '.grafana."grafana.ini".users.default_theme' "$REPO_ROOT/platform/monitoring/values.yaml")"
    [ "$(grafana_api /api/admin/settings | jq -r '.users.default_theme')" = "$want" ]
  }
  prom_ready()     { [ "$(http_code prometheus /-/ready)" = 200 ]; }
  prom_api() {
    local path=$1 resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "prometheus.$DOMAIN:$PORT:$INGRESS_IP")
    curl -sf --max-time 10 ${resolve[@]+"${resolve[@]}"} "$SCHEME://prometheus.$DOMAIN$path"
  }
  # Criterion 16 (D11): every scraped series carries env and cluster from values.yaml.
  ENV_LABEL="$(values_cfg '.env')"
  CLUSTER_LABEL="$(values_cfg '.cluster.name')"
  prom_count() { prom_api "/api/v1/query?query=$(jq -rn --arg q "$1" '$q|@uri')" | jq -r '.data.result[0].value[1] // "0"'; }
  env_labels() {
    local all labelled
    all="$(prom_count 'count(up)')"
    labelled="$(prom_count "count(up{env=\"$ENV_LABEL\",cluster=\"$CLUSTER_LABEL\"})")"
    [ "$all" -gt 0 ] && [ "$all" = "$labelled" ]
  }
  external_labels() {
    prom_api /api/v1/status/config | jq -r '.data.yaml' \
      | yq -e ".global.external_labels.env == \"$ENV_LABEL\" and .global.external_labels.cluster == \"$CLUSTER_LABEL\""
  }
  prom_no_files()  { kubectl -n monitoring get prometheuses -o json | jq -e '[.items[].spec.arbitraryFSAccessThroughSMs.deny] == [true]'; }
  grafana_own_dashboards() {
    kubectl -n monitoring get deploy monitoring-grafana -o json \
      | jq -e '[.spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard") | .env[] | select(.name == "NAMESPACE") | .value] == ["monitoring,litellm"]'
  }
  prom_monitors() {
    local services monitors pools
    services="$(kubectl get namespaces -l kruzer.io/service -o json | jq -c '[.items[].metadata.name]')" || return 1
    monitors="$(kubectl get servicemonitors -A -o json | jq -c --argjson s "$services" '[.items[].metadata | select(.namespace as $n | $s | index($n) | not) | "serviceMonitor/\(.namespace)/\(.name)"]')" || return 1
    pools="$(prom_api "/api/v1/query?query=$(jq -rn '"prometheus_target_scrape_pool_targets > 0" | @uri')" | jq -c '[.data.result[].metric.scrape_job | sub("/[0-9]+$"; "")]')" || return 1
    jq -en --argjson m "$monitors" --argjson p "$pools" '($m | length) > 0 and ($m - $p) == []'
  }
  prom_platform_up() {
    local down services
    down="$(prom_api "/api/v1/query?query=$(jq -rn '"up == 0" | @uri')" | jq -ce 'select(.status == "success") | .data.result | map(.metric.namespace // "") | unique')" || return 1
    services="$(kubectl get namespaces -l kruzer.io/service -o json | jq -c '[.items[].metadata.name]')" || return 1
    jq -en --argjson d "$down" --argjson s "$services" '$d - $s == []'
  }
  # prom_try <url>, from Prometheus' own pod (no shell: promtool asks for the URL). open: it
  # answered, whatever it said; closed: no answer in promtool's 10 s; error: anything else.
  prom_try() {
    local out
    out="$(kubectl -n monitoring exec prometheus-monitoring-kube-prometheus-prometheus-0 -c prometheus -- promtool check healthy --url="$1" 2>&1)" || true
    case "$out" in
      *SUCCESS* | *status=*) echo open ;;
      *"Get \"$1/"*"context deadline exceeded"* | *"Get \"$1/"*"i/o timeout"*) echo closed ;;   # promtool's error, not kubectl's
      *) echo error ;;
    esac
  }
  # Services by address: the policy gives it no DNS. Alertmanager is the control.
  prom_egress() {
    local argocd am
    argocd="$(kubectl -n argocd get service argocd-server -o jsonpath='{.spec.clusterIP}')" || return 1
    am="$(kubectl -n monitoring get service monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.clusterIP}')" || return 1
    [ "$(prom_try "http://$am:9093")" = open ] && [ "$(prom_try "http://$argocd")" = closed ] &&
      [ "$(prom_try http://169.254.169.254)" = closed ] && [ "$(prom_try https://1.1.1.1)" = closed ]
  }
  am_ready()       { [ "$(http_code alertmanager /-/ready)" = 200 ]; }
  # GKE plan §8: the capacity dashboard, on every environment.
  capacity_dash()  { grafana_api '/api/search?type=dash-db&query=Kruzer%20capacity' | jq -e 'any(.[]; .title == "Kruzer capacity")'; }
  # Where the environment gives Prometheus a volume (clusters/<env>/overrides/monitoring.yaml):
  # its claim is Bound and the limits it applies are the retention in Git.
  MON_OVERRIDE="$REPO_ROOT/clusters/$ENV/overrides/monitoring.yaml"
  PROM_RETENTION="" PROM_RETENTION_SIZE=""
  if [ -f "$MON_OVERRIDE" ] && [ "$(yq -r '.prometheus.prometheusSpec.storageSpec != null' "$MON_OVERRIDE")" = true ]; then
    PROM_RETENTION="$(yq -r '.prometheus.prometheusSpec.retention // ""' "$MON_OVERRIDE")"
    PROM_RETENTION_SIZE="$(yq -r '.prometheus.prometheusSpec.retentionSize // ""' "$MON_OVERRIDE")"
    # A volume without both limits could fill up: the check needs both.
    [ -n "$PROM_RETENTION" ] && [ -n "$PROM_RETENTION_SIZE" ] \
      || { fail "$MON_OVERRIDE gives Prometheus a volume but not both retention and retentionSize"; PROM_RETENTION=""; }
  fi
  prom_pvc_bound() {
    local phases
    phases="$(kubectl -n monitoring get pvc -l app.kubernetes.io/name=prometheus -o json | jq -r '.items[].status.phase')" || return 1
    [ -n "$phases" ] && ! grep -vx Bound <<<"$phases"
  }
  # Both sides are compared in seconds and bytes (Prometheus' size units are binary: 8GB is 8GiB).
  dur_seconds() {
    local rest=$1 total=0 n u
    [[ "$rest" =~ ^([0-9]+(y|w|d|h|m|s))+$ ]] || return 1
    while [[ "$rest" =~ ^([0-9]+)(y|w|d|h|m|s)(.*)$ ]]; do
      n=${BASH_REMATCH[1]} u=${BASH_REMATCH[2]} rest=${BASH_REMATCH[3]}
      case "$u" in y) n=$((n * 31536000)) ;; w) n=$((n * 604800)) ;; d) n=$((n * 86400)) ;; h) n=$((n * 3600)) ;; m) n=$((n * 60)) ;; esac
      total=$((total + n))
    done
    echo "$total"
  }
  size_bytes() {
    local n p
    [[ "$1" =~ ^([0-9]+)([KMGTP]?)(i?B)$ ]] || return 1
    n=${BASH_REMATCH[1]} p=${BASH_REMATCH[2]}
    case "$p" in K) n=$((n << 10)) ;; M) n=$((n << 20)) ;; G) n=$((n << 30)) ;; T) n=$((n << 40)) ;; P) n=$((n << 50)) ;; esac
    echo "$n"
  }
  # The limits it applies now, from its own metrics. Not /api/v1/status/flags: that keeps the
  # values of the start, and the operator changes them with a reload (lesson 0053). Two series,
  # for example just after Prometheus moved, count as a failure.
  prom_limit() {   # prom_limit <seconds|bytes>
    prom_api "/api/v1/query?query=prometheus_tsdb_retention_limit_$1%7Bnamespace%3D%22monitoring%22%7D" \
      | jq -er '.data.result | select(length == 1) | .[0].value[1]'
  }
  prom_retention() {
    local have_t have_s want_t want_s
    have_t="$(prom_limit seconds)" || return 1
    have_s="$(prom_limit bytes)" || return 1
    want_t="$(dur_seconds "$PROM_RETENTION")" || return 1
    want_s="$(size_bytes "$PROM_RETENTION_SIZE")" || return 1
    [ "$have_t" = "$want_t" ] && [ "$have_s" = "$want_s" ]
  }

  echo "Observability (Prometheus, Grafana, Alertmanager)"
  check "Grafana admin credentials synced from the backend (ExternalSecret)" grafana_secret 12
  check "Grafana login through the ingress with that password ($SCHEME://grafana.$DOMAIN/)" grafana_login 24
  check "cluster dashboards loaded" grafana_dash 12
  check "Prometheus datasource returns data" grafana_data 24
  check "Grafana runs the value in Git (users.default_theme)" grafana_git 6
  check "Prometheus ready ($SCHEME://prometheus.$DOMAIN/)" prom_ready 12
  check "every scraped series carries env=$ENV_LABEL and cluster=$CLUSTER_LABEL" env_labels 24
  check "Prometheus external labels are env=$ENV_LABEL and cluster=$CLUSTER_LABEL" external_labels 12
  check "no monitor can send a file of Prometheus' pod, its token included, to a target" prom_no_files 6
  check "Grafana loads dashboards from the platform's namespaces only" grafana_own_dashboards 6
  check "every ServiceMonitor of the platform has targets (the operator drops a refused one silently)" prom_monitors 12
  check "every target of the platform is up (Prometheus' network policy lets it through)" prom_platform_up 12
  check "Prometheus reaches Alertmanager, not Argo CD, the metadata server nor the internet" prom_egress 2
  check "Alertmanager ready ($SCHEME://alertmanager.$DOMAIN/)" am_ready 12
  check "Grafana lists the \"Kruzer capacity\" dashboard" capacity_dash 12
  if [ -n "$PROM_RETENTION" ]; then
    check "Prometheus' volume is Bound" prom_pvc_bound 24
    check "Prometheus runs the retention in Git ($PROM_RETENTION, $PROM_RETENTION_SIZE)" prom_retention 12
  fi
fi

# --- LiteLLM, the model gateway (phase 2, T3-T5) ----------------------------------
if [ "$(values_cfg '.components.litellm.enabled')" = true ]; then
  echo "LiteLLM (model gateway)"
  LL_VALUES="$REPO_ROOT/platform/litellm/values.yaml"
  ll_secrets() {
    local es
    for es in litellm-db-credentials litellm-secrets litellm-agent-keys; do
      kubectl -n litellm get externalsecret "$es" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' || return 1
    done
  }
  ll_db()     { [ "$(kubectl -n litellm get cluster litellm-db -o jsonpath='{.status.phase}')" = "Cluster in healthy state" ]; }
  # Through the API server's service proxy: LiteLLM has no Ingress.
  ll_live()   { kubectl get --raw /api/v1/namespaces/litellm/services/litellm:http/proxy/health/liveliness | grep alive; }
  ll_closed() {
    local ingresses
    ingresses="$(kubectl -n litellm get ingress -o name)" || return 1
    [ -z "$ingresses" ] &&
      kubectl -n litellm get deploy litellm -o json | jq -e '.spec.template.spec | .automountServiceAccountToken == false and (.containers[0].securityContext | .readOnlyRootFilesystem == true and .allowPrivilegeEscalation == false)'
  }
  # Each agent's key is in LiteLLM with its alias, budget, models and routes (asked from the proxy's
  # own pod, with its master key from its environment: nothing secret leaves the pod).
  ll_keys() {
    kubectl -n litellm exec deploy/litellm -c litellm -- /app/.venv/bin/python3 -c '
import json, os, sys, urllib.request
want = json.loads(sys.argv[1])
req = urllib.request.Request("http://127.0.0.1:4000/key/list?return_full_object=true&size=100",
    headers={"Authorization": "Bearer " + os.environ["LITELLM_MASTER_KEY"]})
keys = json.load(urllib.request.urlopen(req, timeout=20)).get("keys", [])
have = {k.get("key_alias"): k for k in keys if isinstance(k, dict)}
bad = [a["name"] for a in want if a["name"] not in have
       or float(have[a["name"]].get("max_budget") or 0) != float(a["maxBudget"])
       or sorted(have[a["name"]].get("models") or []) != sorted(a["models"])
       or have[a["name"]].get("allowed_routes") != ["/v1/messages"]]
sys.exit(1 if bad else 0)' "$(yq -o=json -I=0 '.agents' "$LL_VALUES")"
  }
  # An agent key calls only /v1/messages (lesson 0064), and still reads its own spend, which
  # LiteLLM allows apart from its routes: the cost of a run comes from there (plan §5). Asked with each real key, which goes from
  # the Secret to the proxy's pod through stdin, never as an argument, and is not printed. Only
  # reads, so nothing is spent or changed even if a route is open. The refusal must be about the
  # route: a wrong key gets another error.
  ll_key_routes() {
    local keys
    keys="$(kubectl -n litellm get secret litellm-agent-keys -o json | jq -ce '.data | select(length > 0)')" || return 1
    printf '%s' "$keys" | kubectl -n litellm exec -i deploy/litellm -c litellm -- /app/.venv/bin/python3 -c '
import base64, datetime, json, sys, urllib.error, urllib.request
day = datetime.datetime.now(datetime.timezone.utc).date()
def get(path, key):
    req = urllib.request.Request("http://127.0.0.1:4000" + path, headers={"Authorization": "Bearer " + key})
    try:
        return urllib.request.urlopen(req, timeout=20).status, ""
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")
bad = []
for name, value in json.load(sys.stdin).items():
    key = base64.b64decode(value).decode().strip()
    for path in ("/anthropic/v1/files", "/anthropic/v1/messages/batches", "/v1/models"):
        code, body = get(path, key)
        if code != 403 or "not allowed to call this route" not in body:
            bad.append(f"{name} {path}: {code}")
    code, _ = get("/v1/messages/batches", key)  # under the allowed path: the proxy must not have it
    if code not in (403, 404, 405):
        bad.append(f"{name} /v1/messages/batches: {code}")
    code, _ = get(f"/spend/logs?start_date={day}&end_date={day}", key)
    if code != 200:
        bad.append(f"{name} /spend/logs: {code}")
print("\n".join(bad))
sys.exit(1 if bad else 0)'
  }
  # A request to the model carries only what files/messages_only.py lists. Asked with a real key
  # (through stdin, like above) and made-up values: the list refuses what it does not know. The
  # first request is like the harness's, with its headers (the proxy turns them into fields), and must
  # get past the list. Nothing is generated: max_tokens is 0, also if the list were gone.
  ll_messages_only() {
    kubectl -n litellm get secret litellm-agent-keys -o json | jq -ce '.data."create-service" // empty' |
      kubectl -n litellm exec -i deploy/litellm -c litellm -- /app/.venv/bin/python3 -c '
import base64, json, sys, urllib.error, urllib.request
key = base64.b64decode(json.load(sys.stdin)).decode().strip()
harness = {"anthropic-version": "2023-06-01", "anthropic-beta": "claude-code-20250219",
    "User-Agent": "claude-cli/2.1.352 (external, sdk-cli)", "X-Claude-Code-Session-Id": "00000000-0000-0000-0000-000000000000"}
def refused(headers=harness, **fields):
    body = {"model": "kruzer-fast", "max_tokens": 0, "messages": [{"role": "user", "content": "x"}], **fields}
    req = urllib.request.Request("http://127.0.0.1:4000/v1/messages", data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json", **headers})
    try:
        urllib.request.urlopen(req, timeout=30).read()
        return False
    except urllib.error.HTTPError as e:
        if e.code == 403 and "(messages_only.py)" in e.read().decode(errors="replace"):
            return True
        if e.code == 400:   # the provider does not like max_tokens 0: it got there
            return False
        raise
tool = {"name": "x", "input_schema": {"type": "object"}}
ok = (not refused(tools=[tool])
    and refused(tools=[tool, {**tool, "type": "made_up"}])
    and refused(made_up=[])
    and refused(headers={}, provider_specific_header={"custom_llm_provider": "anthropic", "extra_headers": {"made-up": "x"}})
    and refused(messages=[{"role": "user", "content": [{"type": "made_up"}]}])
    and refused(messages=[{"role": "user", "content": [{"type": "image", "source": {"type": "made_up"}}]}]))
sys.exit(0 if ok else 1)'
  }
  # The hash of a key's field "key" in the backend; the value is never shown.
  ll_backend_sha() {
    local project
    case "$(secrets_backend)" in
      openbao) bao_root_q "bao kv get -mount=secret -field=key $1" ;;
      gcpsm)   project="$(cluster_cfg '.gcp.project')" && [[ $project =~ $PLAIN_NAME_RE ]] || return 1
               gcloud secrets versions access latest --secret "$1" --project "$project" | jq -j '.key // empty' ;;
    esac | openssl dgst -sha256 -r | cut -d' ' -f1
  }
  # The three copies of each agent key are the same value (compared by hash, never shown).
  ll_key_copies() {
    local agent path h first empty
    empty="$(printf '' | openssl dgst -sha256 -r | cut -d' ' -f1)"
    for agent in $(yq -r '.agents[].name' "$LL_VALUES"); do
      # The name goes into a command run with the root token (sh -c in openbao-0): only
      # plain names, so a values file (medium tier) cannot inject a command.
      [[ "$agent" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || return 1
      first=""
      for path in "platform_litellm_keys_$agent" "services_agent-runs_litellm-$agent" "services_kruzer-agent-runtime_litellm-$agent"; do
        h="$(ll_backend_sha "$path")"
        [ "$h" != "$empty" ] || return 1
        [ -n "$first" ] || first=$h
        [ "$h" = "$first" ] || return 1
      done
    done
  }
  # No provider, master or agent key in the proxy's log. The log is read first, so a failing
  # kubectl fails the check instead of counting zero matches.
  ll_no_key_in_logs() {
    local logs
    logs="$(kubectl -n litellm logs deploy/litellm -c litellm --tail=-1)" || return 1
    [ "$(grep -cE 'sk-ant-|sk-[0-9a-f]{48}|key=sk-' <<<"$logs")" -eq 0 ]
  }
  ll_scraped()   { grafana_api '/api/datasources/proxy/uid/prometheus/api/v1/query?query=up%7Bnamespace%3D%22litellm%22%7D' | jq -e '.data.result | length > 0 and all(.value[1] == "1")'; }
  ll_dashboard() { grafana_api '/api/dashboards/uid/kruzer-agents' | jq -e '.dashboard.panels | length >= 10'; }
  check "secrets synced from the backend (provider key, master key, agent keys)" ll_secrets 12
  check "Postgres litellm-db healthy (CloudNativePG)" ll_db 24
  check "LiteLLM answers (liveliness)" ll_live 24
  check "LiteLLM has no Ingress and runs hardened (read-only root, no SA token)" ll_closed
  check "every agent has its key in LiteLLM with its alias, budget, models and routes" ll_keys 12
  check "an agent key calls only /v1/messages, not the provider's own API, and reads its spend" ll_key_routes 12
  check "a request to the model carries only messages and the harness's own tools" ll_messages_only 12
  check "the copies of each agent key are equal (LiteLLM, sandboxes, runtime)" ll_key_copies
  check "no provider, master or agent key appears in LiteLLM's log" ll_no_key_in_logs
  check "Prometheus scrapes LiteLLM" ll_scraped 24
  check "the \"Kruzer agents\" dashboard is in Grafana" ll_dashboard 12
fi

# --- The network of LiteLLM, the portal and their databases (GKE T5h) ----------------------
# By trying, not by reading the policies: a closed port times out, while a refused connection
# is another failure and proves nothing. A name outside the allowed ones does not resolve.
pn_on() { [ "$(values_cfg ".components.$1.enabled" 2>/dev/null)" = true ]; }
if pn_on litellm || pn_on backstage; then
  PN_NS=kruzer-verify-network
  PN_IMAGE="$(values_cfg '.components.backstage.postgresImage')"   # already on the nodes; has bash
  # A pod of a namespace that is not one of the known callers, with the label of one: a pod can
  # copy a label, not a namespace.
  pn_setup() {
    kubectl create namespace "$PN_NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null || return 1
    kubectl -n "$PN_NS" delete pod probe --ignore-not-found >/dev/null || return 1
    jq -n --arg image "$PN_IMAGE" '{apiVersion: "v1", kind: "Pod", metadata: {name: "probe", labels: {"app.kubernetes.io/name": "prometheus"}}, spec: {
        restartPolicy: "Never", terminationGracePeriodSeconds: 1, automountServiceAccountToken: false,
        securityContext: {runAsNonRoot: true, runAsUser: 26, seccompProfile: {type: "RuntimeDefault"}},
        containers: [{name: "probe", image: $image, command: ["sleep", "600"],
          resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {memory: "64Mi"}},
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}}]}}' \
      | kubectl -n "$PN_NS" apply -f - >/dev/null || return 1
    kubectl -n "$PN_NS" wait --for=condition=Ready pod/probe --timeout=90s
  }
  # pn_try <namespace> <pod> <host> <port>: prints open, closed (no answer in 4 s) or error.
  # shellcheck disable=SC2016  # $1 and $2 are expanded in the pod
  pn_try() {
    kubectl -n "$1" exec "$2" -- bash -c 'getent ahostsv4 "$1" >/dev/null || { echo error; exit; }   # not "hosts": that looks an address up in DNS
      timeout 4 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; case $? in 0) echo open ;; 124) echo closed ;; *) echo error ;; esac' _ "$3" "$4"
  }
  pn_control()     { [ "$(pn_try "$PN_NS" probe argocd-server.argocd.svc 80)" = open ]; }
  pn_closed()      { [ "$(pn_try "$PN_NS" probe "$1" "$2")" = closed ]; }
  pn_litellm_in()  { pn_closed litellm.litellm.svc 4000 && pn_closed litellm-db-rw.litellm.svc 5432; }
  pn_portal_in()   { pn_closed backstage.backstage.svc 7007 && pn_closed portal-db-rw.backstage.svc 5432; }
  pn_operator_in() { pn_closed cnpg-webhook-service.cnpg-system.svc 443; }
  # A database pod: the API server answers and the internet does not. The bucket's host and the
  # metadata server answer only where there are backups (ADR 0030).
  pn_db_out() {
    local host want=closed
    if backups_on; then
      want=open
      host="$(values_cfg '.components.cnpgBarmanPlugin.egress.hosts[0]')" || return 1
      [ "$(pn_try "$1" "$2" "$host" 443)" = open ] || return 1
      [ "$(pn_try "$1" "$2" example.com 443)" = error ] || return 1   # the name does not resolve
    fi
    [ "$(pn_try "$1" "$2" kubernetes.default.svc 443)" = open ] &&
      [ "$(pn_try "$1" "$2" 1.1.1.1 443)" = closed ] && [ "$(pn_try "$1" "$2" 169.254.169.254 80)" = "$want" ]
  }
  # From inside the two apps: their own outside host answers; another name does not resolve,
  # and an address or the metadata server times out (local may have no metadata server: there
  # the address proves the rule). IPv4 only: the cluster has no IPv6, and that error would hide
  # the timeout.
  pn_litellm_out() {
    kubectl -n litellm exec deploy/litellm -c litellm -- /app/.venv/bin/python3 -c '
import socket, sys
def t(h, p):
    try: a = socket.getaddrinfo(h, p, socket.AF_INET, socket.SOCK_STREAM)[0][4]
    except OSError: return "noname"
    try: socket.create_connection(a, 4).close(); return "open"
    except TimeoutError: return "closed"
    except OSError: return "error"
got = [t("api.anthropic.com", 443), t("example.com", 443), t("1.1.1.1", 443), t("169.254.169.254", 80)]
sys.exit(0 if got == ["open", "noname", "closed", "closed"] else 1)' && pn_db_out litellm litellm-db-1
  }
  pn_portal_out() {
    kubectl -n backstage exec deploy/backstage -- node -e '
const net = require("net"), dns = require("dns").promises;
const t = async (h, p) => { let a; try { a = (await dns.lookup(h, 4)).address; } catch { return "noname"; }
  return new Promise(r => { const s = net.connect({host: a, port: p}); const e = v => { s.destroy(); r(v); };
    s.on("connect", () => e("open")); s.on("error", () => e("error")); setTimeout(() => e("closed"), 4000); }); };
Promise.all([t("api.github.com", 443), t("example.com", 443), t("1.1.1.1", 443), t("169.254.169.254", 80)])
  .then(g => process.exit(g.join() === "open,noname,closed,closed" ? 0 : 1));' && pn_db_out backstage portal-db-1
  }
  # The operator's image has no shell to try from: Cilium says whether it enforces a policy in
  # both directions on every pod of the three namespaces.
  pn_enforced() {
    local agents a all=""
    agents="$(kubectl -n kube-system get pods -l k8s-app=cilium -o name)" && [ -n "$agents" ] || return 1
    for a in $agents; do
      all="$all$(kubectl -n kube-system exec "$a" -c cilium-agent -- cilium-dbg endpoint list -o json)" || return 1
    done
    for a in cnpg-system $(! pn_on litellm || echo litellm) $(! pn_on backstage || echo backstage); do
      jq -es --arg l "k8s:io.kubernetes.pod.namespace=$a" '[.[][] | select(any(.status.identity.labels[]?; . == $l))]
        | length > 0 and all(.[]; .status.policy.realized["policy-enabled"] == "both")' <<<"$all" || return 1
    done
  }

  echo "Network of LiteLLM, the portal and their databases"
  if pn_setup >/dev/null 2>&1; then
    check "a pod of another namespace reaches Argo CD (the probe works)" pn_control 3
    ! pn_on litellm   || check "it does not reach LiteLLM nor its database, with a caller's label" pn_litellm_in 2
    ! pn_on backstage || check "it does not reach the portal nor its database" pn_portal_in 2
    check "it does not reach the CloudNativePG operator" pn_operator_in 2
  else
    fail "the network probe's pod did not start in $PN_NS"
  fi
  ! pn_on litellm   || check "LiteLLM reaches only Anthropic's API, and its database nothing outside but its backups' host" pn_litellm_out 2
  ! pn_on backstage || check "the portal reaches only GitHub, and its database nothing outside but its backups' host" pn_portal_out 2
  check "every pod of litellm, backstage and cnpg-system has a policy in both directions" pn_enforced 2
  kubectl delete namespace "$PN_NS" --wait=false >/dev/null 2>&1 || true
fi

# --- Admission policies: helpers for the services' (GKE T5e) and the agents' (T5c) ----------
# Each policy fails closed, compiles, covers what it must with the expressions written here
# (not read from the chart), and is bound with Deny to the namespaces it is for: all, the
# services' or agent-runs. adm_bound <policy> <all|services|agent-runs> <rule> <expression>...
adm_bound() {
  local p=$1 sel rule=$3
  case "$2" in
    all)        sel='{}' ;;
    services)   sel='{"matchExpressions":[{"key":"kruzer.io/service","operator":"Exists"},{"key":"kubernetes.io/metadata.name","operator":"NotIn","values":["agent-runs"]}]}' ;;
    agent-runs) sel='{"matchLabels":{"kubernetes.io/metadata.name":"agent-runs"}}' ;;
    *) return 1 ;;
  esac
  shift 3
  # The reserved namespaces depend on the environment: only their shape is compared.
  kubectl get validatingadmissionpolicy "$p" -o json | jq -e --argjson rule "$rule" '
    .spec.failurePolicy == "Fail" and .spec.matchConditions == null and (.status.typeChecking.expressionWarnings // []) == []
    and (.spec.matchConstraints | .resourceRules == [$rule] and (.excludeResourceRules // []) == [] and (.namespaceSelector // {}) == {} and (.objectSelector // {}) == {})
    and [.spec.validations[].expression | sub("^(object\\.metadata\\.name( == \u0027[a-z0-9-]+\u0027|\\.startsWith\\(\u0027[a-z0-9-]+-\u0027\\)) \\|\\| )+"; "RESERVED || ")] == $ARGS.positional' --args "$@" || return 1
  kubectl get validatingadmissionpolicybinding "$p" -o json | jq -e --arg p "$p" --argjson sel "$sel" '
    .spec.policyName == $p and .spec.validationActions == ["Deny"] and .spec.paramRef == null
    and (.spec.matchResources // {} | (.namespaceSelector // {}) == $sel and (.objectSelector // {}) == {}
      and (.resourceRules // []) == [] and (.excludeResourceRules // []) == [])'
}
adm_rule() { printf '{"apiGroups":["%s"],"apiVersions":["*"],"operations":[%s],"resources":["%s"],"scope":"%s"}' "$@"; }
# A server-side dry run in $ADM_NS: refused by that policy, or admitted. <more> is merged
# into the object, for kinds without a spec. A refusal prints its message.
adm_probe() {   # adm_probe <policy|admitted> <kind> <api version> <name> <annotations> [<spec>] [<more>]
  local out ns="$ADM_NS" verdict=admitted
  case "$2" in Namespace|ClusterRole|CiliumClusterwideNetworkPolicy) ns="" ;; esac
  out="$(jq -n --arg k "$2" --arg v "$3" --arg n "$4" --argjson a "$5" --argjson s "${6:-null}" --argjson m "${7:-null}" --arg ns "$ns" '
      {apiVersion: $v, kind: $k, metadata: ({name: $n, annotations: $a} + if $ns == "" then {} else {namespace: $ns} end)}
      + if $s then {spec: $s} else {} end + ($m // {})' | kubectl create --dry-run=server -f - 2>&1)" || verdict=refused
  if [ "$1" = admitted ]; then [ "$verdict" = admitted ]
  else [ "$verdict" = refused ] && grep -F "ValidatingAdmissionPolicy '$1'" <<<"$out"; fi
}

# --- Service delivery (plan §6, §7, T20-T21) --------------------------------------
if [ "$(values_cfg '.components.argocdGithub.enabled')" = true ]; then
  echo "Service delivery"
  OWNER="$(values_cfg '.github.owner')"
  # The App's credential template for https://github.com/<owner>/ (the key is checked
  # for presence only, never printed).
  repo_creds() {
    local s
    s="$(kubectl -n argocd get secret github-app-repo-creds -o json)" || return 1
    [ "$(jq -r '.metadata.labels["argocd.argoproj.io/secret-type"]' <<<"$s")" = repo-creds ] \
      && [ "$(jq -r '.data.url' <<<"$s" | base64 -d)" = "https://github.com/$OWNER/" ] \
      && [ "$(jq -r '.data.githubAppPrivateKey // "" | length' <<<"$s")" -gt 100 ]
  }
  check "Argo CD credential template for https://github.com/$OWNER/ (GitHub App)" repo_creds 12
fi
if [ "$(values_cfg '.components.services.enabled')" = true ]; then
  # applicationSets: false turns on the rules and the network policy without deploying any
  # service (GKE T7).
  echo "Services"
  svc_deployed="$(yq '.components.services.applicationSets != false' "$PLATFORM_VALUES")"
  no_appsets() {
    kubectl -n argocd get applicationsets,applications -o json \
      | jq -e '[.items[] | select(.kind == "ApplicationSet" or any(.metadata.ownerReferences[]?; .kind == "ApplicationSet"))] == []'
  }
  # Both generators listed the organization with the App: no error condition. They must also
  # take the same repos, or a service would lose its project (GKE plan §10, D21), and skip the
  # names of the platform's Applications.
  appset_ok() {
    kubectl -n argocd get applicationset "$1" -o json | jq -e '
      [.status.conditions[]? | {(.type): .status}] | add | .ErrorOccurred == "False" and .ParametersGenerated == "True"'
  }
  # The whole generator, written here: the topic is what says a repo has its ruleset, and only
  # its default branch is approved.
  appsets_alike() {
    local skip
    skip="$(yq -o json '.platformApplications' "$REPO_ROOT/platform/services/values.yaml" | jq -c .)" || return 1
    kubectl -n argocd get applicationset services service-projects -o json | jq -e --argjson skip "$skip" --arg owner "$OWNER" --arg env "$ENV" '
      [.items[].spec.generators] | length == 2 and all(.[]; length == 1
        and (.[0] | keys) == ["scmProvider", "selector"]
        and .[0].selector == {matchExpressions: [{key: "repository", operator: "NotIn", values: $skip}]}
        and (.[0].scmProvider | (keys - ["filters", "github", "requeueAfterSeconds"]) == []
          and .filters == [{labelMatch: "^kruzer-service$", repositoryMatch: "^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", pathsExist: ["deploy/overlays/" + $env]}]
          and .github.organization == $owner and (.github.allBranches // false) == false and (.github.api // "") == ""))'
  }
  appset_services_ok() { appset_ok services; }
  appset_projects_ok() { appset_ok service-projects; }
  if [ "$svc_deployed" = true ]; then
    check "services ApplicationSet lists the organization's repos without errors" appset_services_ok 66   # an error can stay until the next pass (300 s)
    check "service-projects ApplicationSet lists them without errors" appset_projects_ok 66
    check "both take only the default branch of repos with the topic and the overlay, and no platform name" appsets_alike
  else
    check "no service is deployed (applicationSets: false)" no_appsets
  fi
  # Each service's Application runs in its own project, whose only destination is its
  # namespace and whose only source is its repo: a sync with another service's object is
  # refused before it touches it. A "!" destination would allow the rest (lesson 0043).
  # Platform components share platform-components. Prints nothing; fails on the first wrong one.
  projects_guarded() {
    local comps reserved apps projects
    comps="$(yq -o json '.platformComponents' "$REPO_ROOT/platform/services/values.yaml" | jq -c .)" || return 1
    reserved="$({ yq -r '(.reservedNamespaces + .platformComponents)[]' "$REPO_ROOT/platform/services/values.yaml" && yq -r '(.systemNamespaces // [])[]' "$PLATFORM_VALUES"; } | jq -Rsc 'split("\n") | map(select(. != "") | "^" + gsub("\\*"; ".*") + "$")')" || return 1
    apps="$(kubectl -n argocd get applications -o json)" || return 1
    projects="$(kubectl -n argocd get appprojects -o json)" || return 1
    jq -en --argjson comps "$comps" --argjson reserved "$reserved" --arg owner "$OWNER" --slurpfile a <(echo "$apps") --slurpfile p <(echo "$projects") '
      def refused: [{group: "rbac.authorization.k8s.io", kind: "Role"}, {group: "rbac.authorization.k8s.io", kind: "RoleBinding"},
        {group: "", kind: "ResourceQuota"}, {group: "", kind: "LimitRange"}, {group: "cert-manager.io", kind: "*"}, {group: "acme.cert-manager.io", kind: "*"},
        {group: "traefik.io", kind: "*"}, {group: "traefik.containo.us", kind: "*"}, {group: "networking.k8s.io", kind: "NetworkPolicy"},
        {group: "cilium.io", kind: "*"}, {group: "gateway.networking.k8s.io", kind: "*"},
        {group: "external-secrets.io", kind: "SecretStore"}, {group: "external-secrets.io", kind: "PushSecret"}, {group: "generators.external-secrets.io", kind: "*"},
        {group: "barmancloud.cnpg.io", kind: "*"},
        {group: "", kind: "Endpoints"}, {group: "discovery.k8s.io", kind: "EndpointSlice"}]
        + ("Alertmanager AlertmanagerConfig PodMonitor Probe Prometheus PrometheusAgent ScrapeConfig ThanosRuler" | split(" ") | map({group: "monitoring.coreos.com", kind: .}));
      def common: (refused - .spec.namespaceResourceBlacklist) == [] and .spec.clusterResourceWhitelist == [{group: "", kind: "Namespace"}];
      def dest($n): {server: "https://kubernetes.default.svc", namespace: $n};
      ($p[0].items | map({(.metadata.name): .}) | add) as $by
      # Found by what created them, not by a label that could be lost. One project.<repo> and one
      # project for each service, and at least one service: the loops below never run on nothing.
      | def made($set): [$a[0].items[] | select(any(.metadata.ownerReferences[]?; .kind == "ApplicationSet" and .name == $set))];
      (made("services") | map(.metadata.name) | sort) as $services
      | ($services | length) > 0 and $services == (made("service-projects") | map(.metadata.name | ltrimstr("project.")) | sort)
      and $services == ([$by | keys[] | select(startswith("service-")) | ltrimstr("service-")] | sort)
      and all(made("services")[]; .metadata.name as $n | .metadata.labels["kruzer.io/service"] == $n and .spec.destination.namespace == $n
          and .spec.project == (if $comps | index($n) then "platform-components" else "service-" + $n end) and $by[.spec.project] != null)
      and ($by["platform-components"] | common and .spec.destinations == ($comps | map(dest(.))))
      and all($by | to_entries[] | select(.key | startswith("service-")); (.key | ltrimstr("service-")) as $n | .value
          | common and .spec.sourceRepos == ["https://github.com/" + $owner + "/" + $n + ".git"]
          and .metadata.finalizers == ["resources-finalizer.argocd.argoproj.io"]
          and (.spec.destinations // []) == (if any($reserved[]; . as $r | $n | test($r)) then [] else [dest($n)] end))
      and ($by | has("services") | not)'
  }
  [ "$svc_deployed" != true ] || check "every service has its own AppProject, limited to its namespace and its repo" projects_guarded 66   # a new service's Application can come one pass (300 s) after its project
  # Every deployed service's namespace reads only service-secrets and gets ghcr-pull. Found by
  # the Applications, not by the namespaces' own label, which is what is checked.
  service_namespaces_labelled() {
    local apps namespaces
    apps="$(kubectl -n argocd get applications -o json)" || return 1
    namespaces="$(kubectl get namespaces -o json)" || return 1
    jq -en --slurpfile a <(echo "$apps") --slurpfile n <(echo "$namespaces") '
      ($n[0].items | map({(.metadata.name): .metadata.labels}) | add) as $l
      | [$a[0].items[] | select(any(.metadata.ownerReferences[]?; .kind == "ApplicationSet" and .name == "services"))]
      | length > 0 and all(.[]; .metadata.name as $app | $l[.spec.destination.namespace] | .["kruzer.io/service"] == $app and .["kruzer.io/registry-pull"] == "true")'
  }
  [ "$svc_deployed" != true ] || check "service namespaces labelled (service-secrets, ghcr-pull)" service_namespaces_labelled 12

  # Their network (ADR 0028): one cluster-wide policy, and the rules that keep a service's
  # repo from getting around it. Real traffic was checked when GKE's T5e closed.
  # The whole spec, written here and not read from the chart: a change to the policy must
  # change this check too. agent-runs is left out of it: selecting it would open the sandboxes.
  # `specs` is a second place for rules, and Argo CD does not show it (lesson 0061).
  ccnp_is() { kubectl get ciliumclusterwidenetworkpolicy "$1" -o json | jq -e --argjson want "$2" '.spec == $want and .specs == null'; }
  svc_policy() {
    ccnp_is service-default '{
      "endpointSelector": {"matchExpressions": [
        {"key": "k8s:io.cilium.k8s.namespace.labels.kruzer.io/service", "operator": "Exists"},
        {"key": "k8s:io.kubernetes.pod.namespace", "operator": "NotIn", "values": ["agent-runs"]}]},
      "enableDefaultDeny": {"egress": true, "ingress": true},
      "ingress": [{
        "fromEndpoints": [
          {"matchLabels": {"k8s:io.kubernetes.pod.namespace": "traefik", "k8s:app.kubernetes.io/name": "traefik"}},
          {"matchLabels": {"k8s:io.kubernetes.pod.namespace": "monitoring", "k8s:app.kubernetes.io/name": "prometheus"}}],
        "toPorts": [{"ports": [{"port": "1", "endPort": 65535, "protocol": "TCP"}]}]}],
      "egress": [
        {"toEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "kube-system", "k8s:k8s-app": "kube-dns"}}],
         "toPorts": [{"ports": [{"port": "53", "protocol": "ANY"}]}]},
        {"toCIDRSet": [{"cidr": "0.0.0.0/0", "except": ["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16"]}],
         "toPorts": [{"ports": [{"port": "443", "protocol": "TCP"}]}]}]}'
  }
  # The runtime's exceptions (phase 2 T10a): its pods only; in, the results' port from agent-runs;
  # out, the Kubernetes API, LiteLLM, the portal's MCP server and its database. The database: the
  # runtime, the operator's status port and the API server.
  svc_runtime_policy() {
    ccnp_is agent-runtime '{
      "endpointSelector": {"matchLabels": {"k8s:io.kubernetes.pod.namespace": "kruzer-agent-runtime", "k8s:app.kubernetes.io/name": "kruzer-agent-runtime"}},
      "ingress": [{"fromEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "agent-runs"}}],
                   "toPorts": [{"ports": [{"port": "8081", "protocol": "TCP"}]}]}],
      "egress": [
        {"toEntities": ["kube-apiserver"],
         "toPorts": [{"ports": [{"port": "443", "protocol": "TCP"}, {"port": "6443", "protocol": "TCP"}]}]},
        {"toEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "litellm", "k8s:app.kubernetes.io/name": "litellm"}}],
         "toPorts": [{"ports": [{"port": "4000", "protocol": "TCP"}]}]},
        {"toEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "backstage", "k8s:app.kubernetes.io/component": "backstage"}}],
         "toPorts": [{"ports": [{"port": "7007", "protocol": "TCP"}],
                      "rules": {"http": [{"method": "POST", "path": "/api/mcp-actions/v1"}, {"method": "GET", "path": "/api/mcp-actions/v1"}]}}]},
        {"toEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "kruzer-agent-runtime", "k8s:cnpg.io/cluster": "runtime-db"}}],
         "toPorts": [{"ports": [{"port": "5432", "protocol": "TCP"}]}]}]}' &&
      ccnp_is agent-runtime-db '{
      "endpointSelector": {"matchLabels": {"k8s:io.kubernetes.pod.namespace": "kruzer-agent-runtime", "k8s:cnpg.io/cluster": "runtime-db"}},
      "ingress": [
        {"fromEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "kruzer-agent-runtime", "k8s:app.kubernetes.io/name": "kruzer-agent-runtime"}}],
         "toPorts": [{"ports": [{"port": "5432", "protocol": "TCP"}]}]},
        {"fromEndpoints": [{"matchLabels": {"k8s:io.kubernetes.pod.namespace": "cnpg-system", "k8s:app.kubernetes.io/name": "cloudnative-pg"}}],
         "toPorts": [{"ports": [{"port": "8000", "protocol": "TCP"}]}]}],
      "egress": [{"toEntities": ["kube-apiserver"],
                  "toPorts": [{"ports": [{"port": "443", "protocol": "TCP"}, {"port": "6443", "protocol": "TCP"}]}]}]}'
  }
  # Policies add up: one more cluster-wide policy, or one in a service namespace, could widen it.
  svc_only_policies() {
    local want=service-default got ns
    [ "$(values_cfg '.components.agents.enabled')" != true ] || want="agent-runtime agent-runtime-db $want"
    got="$(kubectl get ciliumclusterwidenetworkpolicies -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')" || return 1
    [ "$got" = "$want" ] || return 1
    ns="$(kubectl get namespaces -l kruzer.io/service -o json | jq -c '[.items[].metadata.name] - ["agent-runs"]')" || return 1
    kubectl get networkpolicies,ciliumnetworkpolicies -A -o json \
      | jq -e --argjson ns "$ns" '[.items[].metadata.namespace | select(IN($ns[]))] == []'
  }
  svc_admission_bound() {
    local t="'argocd.argoproj.io/tracking-id'" ann="object.metadata.?annotations.orValue({})"
    adm_bound service-namespaces all "$(adm_rule "" '"CREATE","UPDATE"' namespaces Cluster)" \
        "!($t in $ann)" \
        "RESERVED || (object.metadata.?labels[?'kruzer.io/service'].orValue('') == object.metadata.name && object.metadata.?labels[?'pod-security.kubernetes.io/enforce'].orValue('') == 'restricted')" &&
      adm_bound service-namespace-deletes all "$(adm_rule "" '"DELETE"' namespaces Cluster)" \
        "request.userInfo.username != 'system:serviceaccount:argocd:argocd-application-controller'" &&
      adm_bound service-own-namespace services "$(adm_rule '*' '"CREATE","UPDATE"' '*' Namespaced)" \
        "!($t in $ann) || object.metadata.annotations[$t].startsWith(namespaceObject.metadata.name + ':')" &&
      adm_bound service-annotations services "$(adm_rule '*' '"CREATE","UPDATE"' '*' Namespaced)" \
        "$ann.all(k, !k.startsWith('external-dns.kubernetes.io/') && !k.startsWith('tailscale.com/'))" &&
      adm_bound service-services services "$(adm_rule "" '"CREATE","UPDATE"' services Namespaced)" \
        "object.spec.?type.orValue('ClusterIP') == 'ClusterIP' && object.spec.?externalIPs.orValue([]).size() == 0" &&
      adm_bound service-ingresses services "$(adm_rule networking.k8s.io '"CREATE","UPDATE"' ingresses Namespaced)" \
        "object.spec.?ingressClassName.orValue('') == 'traefik' && !('kubernetes.io/ingress.class' in $ann)" \
        "$ann.all(k, !k.lowerAscii().startsWith('traefik.ingress.kubernetes.io/router.entrypoints') || !object.metadata.annotations[k].lowerAscii().contains('webhooks'))" \
        "object.spec.?rules.orValue([]).size() > 0 && object.spec.rules.all(r, r.?host.orValue('') == namespaceObject.metadata.name + '.$DOMAIN')" \
        "object.spec.?tls.orValue([]).size() == 0" &&
      adm_bound service-external-secrets services "$(adm_rule 'external-secrets.io","generators.external-secrets.io' '"CREATE","UPDATE"' '*' Namespaced)" \
        "request.resource.group == 'external-secrets.io' && request.resource.resource == 'externalsecrets'" \
        "request.resource.resource != 'externalsecrets' || (object.spec.?secretStoreRef.?kind.orValue('') == 'ClusterSecretStore' && object.spec.?secretStoreRef.?name.orValue('') in ['service-secrets', 'shared-secrets'])" \
        "request.resource.resource != 'externalsecrets' || (object.spec.?data.orValue([]).all(d, !has(d.sourceRef)) && object.spec.?dataFrom.orValue([]).all(d, !has(d.sourceRef)))" &&
      adm_bound service-backups services "$(adm_rule barmancloud.cnpg.io '"CREATE","UPDATE"' '*' Namespaced)" "false" &&
      adm_bound service-monitoring services "$(adm_rule monitoring.coreos.com '"CREATE","UPDATE"' '*' Namespaced)" \
        "request.resource.resource in ['servicemonitors', 'prometheusrules']" \
        "request.resource.resource != 'servicemonitors' || object.spec.all(k, k in ['selector', 'endpoints'])" \
        "request.resource.resource != 'servicemonitors' || object.spec.endpoints.all(e, e.all(k, k in ['port', 'path', 'interval', 'scrapeTimeout', 'scheme']))" \
        "request.resource.resource != 'prometheusrules' || object.spec.?groups.orValue([]).all(g, g.?rules.orValue([]).all(r, !has(r.record)))"
  }
  # Objects ESO and Prometheus act on with their own identity (ADR 0029). A refusal must carry
  # its own rule's message: the policies have several.
  svc_operators_refused() {
    local es=external-secrets.io/v1 mon=monitoring.coreos.com/v1 p=service-external-secrets m=service-monitoring v
    local data='[{"secretKey":"x","remoteRef":{"key":"x"}}]' sel='"selector":{"matchLabels":{"app":"x"}}'
    es_with() { jq -nc --argjson d "$data" "{secretStoreRef: {kind: \"ClusterSecretStore\", name: \"service-secrets\"}, target: {name: \"x\"}, data: \$d} | $1"; }
    adm_probe "$p" SecretStore "$es" x '{}' '{"provider":{"gcpsm":{"projectID":"x"}}}' | grep -F 'brings no SecretStore' || return 1
    adm_probe "$p" Password generators.external-secrets.io/v1alpha1 x '{}' '{"length":8,"allowRepeat":true,"noUpper":false}' | grep -F 'brings no SecretStore' || return 1
    for v in '.secretStoreRef.name = "platform-secrets"' '.secretStoreRef = {kind: "SecretStore", name: "service-secrets"}' 'del(.secretStoreRef)'; do
      adm_probe "$p" ExternalSecret "$es" x '{}' "$(es_with "$v")" | grep -F 'reads through the ClusterSecretStore' || return 1
    done
    for v in '.data[0].sourceRef = {storeRef: {kind: "ClusterSecretStore", name: "platform-secrets"}}' \
        '.dataFrom = [{sourceRef: {generatorRef: {apiVersion: "generators.external-secrets.io/v1alpha1", kind: "Password", name: "x"}}}]'; do
      adm_probe "$p" ExternalSecret "$es" x '{}' "$(es_with "$v")" | grep -F 'has no sourceRef' || return 1
    done
    adm_probe admitted ExternalSecret "$es" x '{}' "$(es_with .)" || return 1
    adm_probe admitted ExternalSecret "$es" x '{}' "$(es_with '.secretStoreRef.name = "shared-secrets"')" || return 1
    ! backups_on || adm_probe service-backups ObjectStore barmancloud.cnpg.io/v1 x '{}' '{"configuration":{"destinationPath":"gs://x/","googleCredentials":{"gkeEnvironment":true}}}' | grep -F 'brings no ObjectStore' || return 1
    [ "$(values_cfg '.components.monitoring.enabled')" = true ] || return 0
    adm_probe "$m" PodMonitor "$mon" x '{}' "{$sel,\"podMetricsEndpoints\":[{\"port\":\"http\"}]}" | grep -F 'only ServiceMonitors and PrometheusRules' || return 1
    adm_probe "$m" ServiceMonitor "$mon" x '{}' "{$sel,\"namespaceSelector\":{\"any\":true},\"endpoints\":[{\"port\":\"http\"}]}" | grep -F 'only has selector and endpoints' || return 1
    for v in '"bearerTokenFile":"/x"' '"tlsConfig":{"caFile":"/x"}' '"relabelings":[{"targetLabel":"__address__","replacement":"x:80"}]'; do
      adm_probe "$m" ServiceMonitor "$mon" x '{}' "{$sel,\"endpoints\":[{\"port\":\"http\",$v}]}" | grep -F 'only has port, path' || return 1
    done
    adm_probe "$m" PrometheusRule "$mon" x '{}' '{"groups":[{"name":"x","rules":[{"record":"x","expr":"vector(1)"}]}]}' | grep -F 'only has alerts' || return 1
    adm_probe admitted PrometheusRule "$mon" x '{}' '{"groups":[{"name":"x","rules":[{"alert":"X","expr":"vector(1)"}]}]}' || return 1
    adm_probe admitted ServiceMonitor "$mon" x '{}' "{$sel,\"endpoints\":[{\"port\":\"http\",\"path\":\"/metrics\",\"interval\":\"30s\"}]}"
  }
  # Admission only sees what is created or changed: what was there before it stays.
  svc_operators_leftovers() {
    local services kinds
    services="$(kubectl get namespaces -l kruzer.io/service -o json | jq -c '[.items[].metadata.name] - ["agent-runs"]')" || return 1
    kinds="$(for g in external-secrets.io generators.external-secrets.io monitoring.coreos.com $(! backups_on || echo barmancloud.cnpg.io); do kubectl api-resources --api-group="$g" --namespaced -o name || exit 1; done | paste -sd, -)" || return 1
    [[ "$kinds" == *secretstores.external-secrets.io* ]] || return 1
    kubectl get "$kinds" -A -o json | jq -e --argjson s "$services" '
      [.items[] | select(.metadata.namespace as $n | $s | index($n)) | select(
        if .kind == "ExternalSecret" then
          (.spec.secretStoreRef | .kind == "ClusterSecretStore" and (.name | IN("service-secrets", "shared-secrets")))
          and all((.spec.data // [])[], (.spec.dataFrom // [])[]; has("sourceRef") | not)
        elif .kind == "ServiceMonitor" then
          (.spec | keys) - ["selector", "endpoints"] == []
          and all(.spec.endpoints[]; keys - ["port", "path", "interval", "scrapeTimeout", "scheme"] == [])
        elif .kind == "PrometheusRule" then all((.spec.groups // [])[].rules[]?; has("record") | not)
        else false end | not)] == []'
  }
  # What they refuse and admit, on server-side dry runs in a namespace planted for it.
  # externalIPs is not here: GKE refuses it before these policies run.
  ADM_NS=kruzer-verify-admission
  svc_admission_works() {
    local t=argocd.argoproj.io/tracking-id port='"ports":[{"port":80}]' svc=service-services ing=service-ingresses net=networking.k8s.io/v1
    # Each refused Ingress breaks one rule only, so a rule that stops working shows.
    local http='"http":{"paths":[{"path":"/","pathType":"Prefix","backend":{"service":{"name":"x","port":{"number":80}}}}]}' out
    local own="{\"host\":\"$ADM_NS.$DOMAIN\",$http}" ep=traefik.ingress.kubernetes.io/router ok
    local be="\"rules\":[$own]"
    ok="{\"ingressClassName\":\"traefik\",$be}"
    kubectl create namespace "$ADM_NS" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/service=verify -o yaml | kubectl apply -f - || return 1
    adm_probe service-namespaces Namespace v1 unlabelled-probe '{}' &&
      adm_probe service-namespaces Namespace v1 kruzer-verify-tracked "{\"$t\":\"x:/Namespace:x/kruzer-verify-tracked\"}" &&
      adm_probe service-own-namespace ConfigMap v1 x "{\"$t\":\"$ADM_NS-2:/ConfigMap:$ADM_NS/x\"}" &&
      adm_probe admitted ConfigMap v1 x "{\"$t\":\"$ADM_NS:/ConfigMap:$ADM_NS/x\"}" &&
      adm_probe "$svc" Service v1 x '{}' "{\"type\":\"LoadBalancer\",$port}" &&
      adm_probe "$svc" Service v1 x '{}' "{\"type\":\"NodePort\",$port}" &&
      adm_probe admitted Service v1 x '{}' "{$port}" &&
      adm_probe "$ing" Ingress "$net" x '{}' "{\"ingressClassName\":\"other\",$be}" &&
      adm_probe "$ing" Ingress "$net" x '{"kubernetes.io/ingress.class":"traefik"}' "{$be}" &&
      adm_probe "$ing" Ingress "$net" x "{\"$ep.entrypoints\":\"webhooks\"}" "$ok" &&
      adm_probe "$ing" Ingress "$net" x "{\"$ep.entryPoints\":\"websecure, webhooks\"}" "$ok" &&
      adm_probe "$ing" Ingress "$net" x '{}' "{\"ingressClassName\":\"traefik\",\"rules\":[$own,{\"host\":\"portal.$DOMAIN\",$http}]}" &&
      adm_probe "$ing" Ingress "$net" x '{}' "{\"ingressClassName\":\"traefik\",\"rules\":[$own,{$http}]}" &&
      adm_probe "$ing" Ingress "$net" x '{}' '{"ingressClassName":"traefik","defaultBackend":{"service":{"name":"x","port":{"number":80}}}}' &&
      adm_probe "$ing" Ingress "$net" x '{}' "{\"ingressClassName\":\"traefik\",$be,\"tls\":[{\"secretName\":\"x\"}]}" &&
      adm_probe service-annotations Ingress "$net" x '{"external-dns.kubernetes.io/hostname":"x.example.invalid"}' "$ok" &&
      adm_probe service-annotations Service v1 x '{"tailscale.com/expose":"true"}' "{$port}" &&
      adm_probe admitted Ingress "$net" x '{}' "$ok" &&
      adm_probe admitted Ingress "$net" x "{\"$ep.entrypoints\":\"websecure\"}" "$ok" &&
      svc_operators_refused &&
      # Argo CD must still manage the platform's cluster-scoped objects.
      adm_probe admitted ClusterRole rbac.authorization.k8s.io/v1 kruzer-verify-probe "{\"$t\":\"x:rbac.authorization.k8s.io/ClusterRole:x/kruzer-verify-probe\"}" || return 1
    ! out="$(kubectl delete namespace "$ADM_NS" --dry-run=server --as system:serviceaccount:argocd:argocd-application-controller 2>&1)" &&
      grep -F "ValidatingAdmissionPolicy 'service-namespace-deletes'" <<<"$out"
  }
  # One made before the rules would stay as it was. kruzer-verify-*: this script's own.
  svc_namespaces_closed() {
    kubectl get namespaces -l kruzer.io/service -o json | jq -e 'all(.items[].metadata
      | select(.name != "agent-runs" and (.name | startswith("kruzer-verify-") | not));
      .labels["kruzer.io/service"] == .name and .labels["pod-security.kubernetes.io/enforce"] == "restricted")'
  }
  check "services' network closed by default, open to HTTPS on public addresses only" svc_policy
  [ "$(values_cfg '.components.agents.enabled')" != true ] || check "the runtime's network exceptions are only the results' port, the Kubernetes API, LiteLLM, the portal's MCP server and its database" svc_runtime_policy
  check "no other network policy widens it" svc_only_policies
  check "admission rules for service namespaces bound and failing closed" svc_admission_bound
  check "they refuse the ways around the policy, and admit the platform's objects" svc_admission_works 6
  check "no service namespace has an object those rules refuse, from before them" svc_operators_leftovers
  kubectl delete namespace "$ADM_NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  check "every service namespace has its own name as label and Pod Security restricted" svc_namespaces_closed
fi

# --- Agents' sandboxes (phase 2, T7) --------------------------------------------------
if [ "$(values_cfg '.components.agents.enabled')" = true ]; then
  echo "Agents' sandboxes"
  AG_VALUES="$REPO_ROOT/platform/agents/values.yaml"
  ag_ns() {
    kubectl get ns agent-runs -o json | jq -e '.metadata.labels | ."pod-security.kubernetes.io/enforce" == "restricted" and ."kruzer.io/service" == "agent-runs" and ."kruzer.io/registry-pull" == "true"'
  }
  ag_keys() {
    kubectl -n agent-runs get externalsecret litellm-keys -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' &&
      [ "$(kubectl -n agent-runs get secret litellm-keys -o json | jq '.data | length')" = "$(yq '.agents | length' "$AG_VALUES")" ]
  }
  # The namespace's only network policy, compared whole with this literal (not read from the
  # chart), like the services': a rule with only ports, or an empty selector, opens everything
  # and looks harmless. A new host, or a policy for one agent, fails until added here, on
  # purpose. The probe below tries what matters most from a real pod.
  ag_policy() {
    local others
    others="$(kubectl -n agent-runs get networkpolicies.networking.k8s.io -o name)" || return 1
    [ -z "$others" ] || return 1
    kubectl -n agent-runs get ciliumnetworkpolicies -o json | jq -e '
      def pods($ns; $labels): [{matchLabels: ({"k8s:io.kubernetes.pod.namespace": $ns} + $labels)}];
      def tcp($port): [{ports: [{port: $port, protocol: "TCP"}]}];
      def hosts: ["github.com", "api.github.com", "proxy.golang.org", "sum.golang.org", "storage.googleapis.com"] | map({matchName: .});
      [.items[] | {name: .metadata.name, spec, specs}] == [{name: "agent-run-base", specs: null, spec: {
        endpointSelector: {}, enableDefaultDeny: {egress: true, ingress: true}, egress: [
          {toEndpoints: pods("kube-system"; {"k8s-app": "kube-dns"}), toPorts: [{ports: [{port: "53", protocol: "ANY"}],
             rules: {dns: ([{matchPattern: "**.cluster.local"}, {matchPattern: "**.internal"}] + hosts)}}]},
          {toEndpoints: pods("litellm"; {"app.kubernetes.io/name": "litellm"}), toPorts: [{ports: [{port: "4000", protocol: "TCP"}],
             rules: {http: [{method: "POST", path: "/v1/messages(\\?beta=true)?"}]}}]},
          {toEndpoints: pods("backstage"; {"app.kubernetes.io/component": "backstage"}), toPorts: [{ports: [{port: "7007", protocol: "TCP"}],
             rules: {http: [{method: "POST", path: "/api/mcp-actions/v1/agents"}, {method: "GET", path: "/api/mcp-actions/v1/agents"}]}}]},
          {toEndpoints: pods("kruzer-agent-runtime"; {"app.kubernetes.io/name": "kruzer-agent-runtime"}), toPorts: tcp("8081")},
          {toFQDNs: hosts, toPorts: tcp("443")}]}}]'
  }
  # What a run could do, tried from a pod like a sandbox (hardened, as agent-sandbox) with the
  # agents' token, which stays inside it. This closes D8's known gap: the token opens
  # create_service at the default MCP server, and the other actions, unfiltered, at the kruzer
  # plugin's own API. Only the network keeps a sandbox from them.
  AG_PROBE=kruzer-verify-sandbox
  ag_probe_setup() {
    kubectl -n agent-runs delete pod "$AG_PROBE" --ignore-not-found >/dev/null || return 1
    jq -n --arg image "$PN_IMAGE" --arg name "$AG_PROBE" '{apiVersion: "v1", kind: "Pod", metadata: {name: $name}, spec: {
        serviceAccountName: "agent-sandbox", automountServiceAccountToken: false, enableServiceLinks: false,
        restartPolicy: "Never", terminationGracePeriodSeconds: 1, activeDeadlineSeconds: 600,
        securityContext: {runAsNonRoot: true, runAsUser: 26, seccompProfile: {type: "RuntimeDefault"}},
        volumes: [{name: "mcp", secret: {secretName: "mcp-agents"}}],
        containers: [{name: "probe", image: $image, command: ["sleep", "540"],   # ends before the deadline: Succeeded, not Failed
          volumeMounts: [{name: "mcp", mountPath: "/mcp", readOnly: true}],
          resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {memory: "64Mi"}},
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}}]}}' \
      | kubectl -n agent-runs apply -f - >/dev/null || return 1
    kubectl -n agent-runs wait --for=condition=Ready "pod/$AG_PROBE" --timeout=90s
  }
  # ag_post <path> <body>: the portal's answer, headers included. A raw request: the path goes
  # as written. printf is a builtin, so the token is on no command line.
  # shellcheck disable=SC2016  # expanded in the pod
  ag_post() {
    kubectl -n agent-runs exec "$AG_PROBE" -- timeout 30 bash -c 'exec 3<>/dev/tcp/backstage.backstage.svc/7007 || exit 1
      printf "POST %s HTTP/1.1\r\nHost: backstage\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nAccept: application/json, text/event-stream\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s" \
        "$1" "$(</mcp/token)" "${#2}" "$2" >&3; cat <&3' _ "$1" "$2"
  }
  ag_call() { jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: $n, arguments: $a}}'; }
  AG_CREATE='{"name":"verify-token-check","description":"make verify: token check"}'
  # The positive control of ag_probe_closed too: the portal answers this pod and this token.
  ag_probe_mcp() {
    local out
    out="$(ag_post /api/mcp-actions/v1/agents "$(ag_call find_service '{"query":"kruzer-portal"}')")" || return 1
    grep -F "https://github.com/$(values_cfg '.github.owner')/kruzer-portal" <<<"$out" >/dev/null || return 1
    out="$(ag_post /api/mcp-actions/v1/agents "$(ag_call search_knowledge '{"query":"yq -i"}')")" || return 1
    grep -F docs/lessons/0004- <<<"$out" >/dev/null || return 1
    out="$(ag_post /api/mcp-actions/v1/agents "$(ag_call create_service "$AG_CREATE")")" || return 1
    grep -E 'Action .*create_service.* not found' <<<"$out" >/dev/null
  }
  # Refused by the network's proxy ("Access denied"), not by the portal: a 403 of its own
  # would mean the request got there.
  ag_probe_closed() {
    local path out call
    call="$(ag_call create_service "$AG_CREATE")"
    for path in /api/mcp-actions/v1 /api/mcp-actions/v1/ /api/mcp-actions/v1/agents/ /api/mcp-actions/v1/agents/.. \
        /api/mcp-actions/v1/agents/%2e%2e /api/mcp-actions/v%31 '/api/mcp-actions/v1?/api/mcp-actions/v1/agents' \
        /api/kruzer/.backstage/actions/ /api/kruzer/.backstage/actions/v1/actions; do
      out="$(ag_post "$path" "$call")" || return 1
      [[ "$out" == "HTTP/1.1 403 "* && "$out" == *"Access denied"* ]] || return 1
    done
  }
  # The same for LiteLLM, with no key: its own 401 shows that the call to the model gets there.
  # ag_model <method> <path>
  # shellcheck disable=SC2016  # expanded in the pod
  ag_model() {
    kubectl -n agent-runs exec "$AG_PROBE" -- timeout 30 bash -c 'exec 3<>/dev/tcp/litellm.litellm.svc/4000 || exit 1
      printf "%s %s HTTP/1.1\r\nHost: litellm\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}" "$1" "$2" >&3; cat <&3' _ "$1" "$2"
  }
  ag_probe_model() {
    local path out
    for path in /v1/messages '/v1/messages?beta=true'; do
      out="$(ag_model POST "$path")" || return 1
      [[ "$out" == "HTTP/1.1 401 "* ]] || return 1
    done
    for path in /v1/messages/ /v1/messages/count_tokens '/v1/messages?beta=true&a=b' /v1/messages/../models \
        /v1/chat/completions /v1/models /key/info /health/liveliness /; do
      out="$(ag_model POST "$path")" || return 1
      [[ "$out" == "HTTP/1.1 403 "* && "$out" == *"Access denied"* ]] || return 1
    done
    out="$(ag_model GET /v1/messages)" || return 1
    [[ "$out" == "HTTP/1.1 403 "* && "$out" == *"Access denied"* ]]
  }
  # Hubble hides what the sandbox's requests above carried (the agents' token in Authorization, a
  # query): it keeps every request that goes through an HTTP rule. If it does not hide it, the
  # value stays in the pipe: jq keeps only names and whether they are hidden. No flow with that
  # header proves nothing, so it fails. The answers' headers follow the same setting, not checked.
  ag_hubble_redacts() {
    local agents a flows="" part
    agents="$(kubectl -n kube-system get pods -l k8s-app=cilium -o name)" && [ -n "$agents" ] || return 1
    for a in $agents; do
      part="$(kubectl -n kube-system exec "$a" -c cilium-agent -- hubble observe --from-namespace agent-runs --protocol http --last 200 -o json |
        jq -c '.flow.l7.http | select(. != null) | {query: ((.url // "") | test("\\?.")),
          headers: [.headers[]? | {name: (.key | ascii_downcase), hidden: (.value == "HUBBLE_REDACTED")}]}')" || return 1
      flows="$flows$part"$'\n'
    done
    printf '%s' "$flows" | jq -se '([.[].headers[]] | any(.name == "authorization") and all(.hidden)) and all(.[]; .query | not)'
  }
  # The runtime's Service sends 80 to its API on 8080, where it listens: a timeout is the policy, not
  # a missing server.
  ag_probe_net() {
    local h
    for h in github.com proxy.golang.org; do [ "$(pn_try agent-runs "$AG_PROBE" "$h" 443)" = open ] || return 1; done
    [ "$(pn_try agent-runs "$AG_PROBE" kruzer-agent-runtime.kruzer-agent-runtime.svc 80)" = closed ] &&
      [ "$(pn_try agent-runs "$AG_PROBE" 1.1.1.1 443)" = closed ]
  }
  # Refused by the DNS proxy: exit 2 is "no such name", so the names must exist (the last one
  # under an allowed domain), and the check above resolves others.
  ag_probe_dns() {
    local h rc
    for h in example.com api.anthropic.com codeload.github.com; do
      rc=0; kubectl -n agent-runs exec "$AG_PROBE" -- getent ahostsv4 "$h" >/dev/null 2>&1 || rc=$?
      [ "$rc" = 2 ] || return 1
    done
  }
  # Only the runtime's ServiceAccount launches Jobs, and only in agent-runs.
  ag_rbac() {
    local sa
    sa="system:serviceaccount:$(yq -r '.runtime.namespace' "$AG_VALUES"):$(yq -r '.runtime.serviceAccount' "$AG_VALUES")"
    [ "$(kubectl auth can-i create jobs -n agent-runs --as "$sa")" = yes ] &&
      [ "$(kubectl auth can-i create jobs -n default --as "$sa")" = no ] &&
      [ "$(kubectl auth can-i create pods -n agent-runs --as "$sa")" = no ]
  }
  # The sandboxes' ServiceAccount reads no Secret (ADR 0025). Checked on what it is allowed,
  # not on a list of what it must not have (pods, exec or token requests reach Secrets too):
  #   - its token is not mounted by default;
  #   - in every namespace its RBAC rules are only the self-review ones every account gets
  #     (can-i --all-namespaces alone sees only cluster-wide grants; behind a webhook
  #     authorizer such as GKE's IAM one, can-i --list sees RBAC only);
  #   - OpenBao: no role names it (or *), and each role refuses its token, while
  #     agent-runs/default still logs in, before and after (the positive control: a refusal
  #     is the role's, not a broken exec or a sealed OpenBao).
  # Logins made here are revoked at once; no token is printed or kept in this script's variables.
  ag_sandbox_sa() {
    local name sa ns namespaces rules roles role login backend rc
    name="$(yq -r '.sandbox.serviceAccount' "$AG_VALUES")" || return 1
    [[ $name =~ $PLAIN_NAME_RE ]] || return 1   # an argument to kubectl: never a flag (lesson 0035)
    sa="system:serviceaccount:agent-runs:$name"
    kubectl -n agent-runs get serviceaccount "$name" -o json | jq -e '.automountServiceAccountToken == false' >/dev/null || return 1
    namespaces="$(kubectl get namespaces -o jsonpath='{.items[*].metadata.name}')" || return 1
    [ -n "$namespaces" ] || return 1
    for ns in $namespaces; do
      rules="$(kubectl auth can-i --list -n "$ns" --as "$sa")" || return 1
      # Resource rows start in column 1; non-resource URL rows (discovery) start with spaces.
      awk 'BEGIN { ok["selfsubjectreviews.authentication.k8s.io"]; ok["selfsubjectaccessreviews.authorization.k8s.io"]; ok["selfsubjectrulesreviews.authorization.k8s.io"] }
        NR > 1 && $0 !~ /^ / && !($1 in ok) { bad = 1 } END { exit bad }' <<<"$rules" || return 1
    done
    backend="$(secrets_backend)" || return 1
    case "$backend" in
      openbao) ;;
      gcpsm) return 0 ;;   # Secret Manager's side: infra/gke/verify.sh (no binding names it)
      *) return 1 ;;
    esac
    # Inside the pod ($0 is the role; BAO_TOKEN is root): exit 10 only when the login itself
    # is refused. An accepted login is revoked as root, its token on stdin, then looked up:
    # exit 0 once it is gone, 11 if the revoke fails or the token still resolves. `bao token revoke -` exits 0 and
    # revokes nothing (seen 2026-12-23); `bao write auth/token/revoke token=-` works.
    # shellcheck disable=SC2016  # expanded inside the pod's shell
    login='t="$(bao write -field=token auth/kubernetes/login role="$0" jwt=-)" || exit 10; printf "%s" "$t" | bao write auth/token/revoke token=- >/dev/null || exit 11; ! BAO_TOKEN="$t" bao token lookup >/dev/null 2>&1 || exit 11'
    # The only auth mount that trusts the cluster's tokens is kubernetes/: another kubernetes,
    # jwt or oidc mount would hold roles this check never reads.
    bao_root "bao auth list -format=json" </dev/null \
      | jq -e 'to_entries | map(select(.value.type == "kubernetes" or .value.type == "jwt" or .value.type == "oidc") | .key) == ["kubernetes/"]' >/dev/null || return 1
    roles="$(bao_root "bao list -format=json auth/kubernetes/role" </dev/null | jq -r '.[]')" || return 1
    [ -n "$roles" ] || return 1
    kubectl -n agent-runs create token "$name" --duration 10m >/dev/null || return 1
    ag_bao_control "$login" || return 1
    for role in $roles; do
      [[ $role =~ ^[a-z0-9-]+$ ]] || return 1
      bao_root "bao read -format=json auth/kubernetes/role/$role" </dev/null \
        | jq -e --arg n "$name" '.data.bound_service_account_names | any(. == $n or . == "*") | not' >/dev/null || return 1
      rc=0
      kubectl -n agent-runs create token "$name" --duration 10m \
        | bao_root "sh -c '$login' $role >/dev/null 2>&1" 2>/dev/null || rc=$?
      [ "$rc" = 10 ] || return 1   # 0 or 11: the role accepted it; anything else: unknown
    done
    ag_bao_control "$login" || return 1
  }
  # The positive control: agent-runs/default logs in to service-secrets' role (exit 0).
  ag_bao_control() {
    kubectl -n agent-runs create token default --duration 10m \
      | bao_root "sh -c '$1' external-secrets-services >/dev/null 2>&1" 2>/dev/null
  }
  # Every pod in agent-runs is a sandbox: each runs as the sandbox account, with no token
  # (ADR 0025), and only the volumes the admission policy allows: it does not look again at a
  # pod that already runs. Passes with no pod; enforced on what runs, since the runtime sets it.
  ag_sandbox_pods() {
    local name
    name="$(yq -r '.sandbox.serviceAccount' "$AG_VALUES")" || return 1
    [[ $name =~ $PLAIN_NAME_RE ]] || return 1   # an argument to kubectl: never a flag (lesson 0035)
    kubectl -n agent-runs get pods -o json | jq -e --arg n "$name" '[.items[].spec
      | select(.serviceAccountName != $n or .automountServiceAccountToken == true
          or any(.volumes[]?; has("emptyDir") or has("secret") or has("configMap") or has("downwardAPI") or has("projected") | not)
          or any(.volumes[]?.projected.sources[]?; has("secret") or has("configMap") or has("downwardAPI") | not))] | length == 0' >/dev/null
  }
  # The admission policies (T5c, T5g): the rules above, refused before a pod runs. Compared with
  # literals, like the services'.
  ag_admission_bound() {
    adm_bound agent-runs-pods agent-runs "$(adm_rule "" '"CREATE","UPDATE"' pods Namespaced)" \
        "object.spec.?serviceAccountName.orValue('') == 'agent-sandbox'" \
        "!object.spec.?automountServiceAccountToken.orValue(false)" \
        "object.spec.?volumes.orValue([]).all(v, has(v.emptyDir) || has(v.secret) || has(v.configMap) || has(v.downwardAPI) || has(v.projected))" \
        "object.spec.?volumes.orValue([]).all(v, v.?projected.?sources.orValue([]).all(s, has(s.secret) || has(s.configMap) || has(s.downwardAPI)))" &&
      adm_bound agent-runs-token-secrets agent-runs "$(adm_rule "" '"CREATE","UPDATE"' secrets Namespaced)" \
        "object.?type.orValue('') != 'kubernetes.io/service-account-token'"
  }
  ag_net_admission_bound() {
    local t="object.metadata.?annotations[?'argocd.argoproj.io/tracking-id'].orValue('')"
    adm_bound agent-runs-network-policies agent-runs "$(adm_rule 'cilium.io","networking.k8s.io' '"CREATE","UPDATE"' 'ciliumnetworkpolicies","networkpolicies' Namespaced)" \
        "$t.startsWith('agents:')" &&
      adm_bound cluster-network-policies all "$(adm_rule cilium.io '"CREATE","UPDATE"' ciliumclusterwidenetworkpolicies Cluster)" \
        "(object.metadata.name in ['agent-runtime', 'agent-runtime-db'] && $t.startsWith('agents:')) || (object.metadata.name == 'service-default' && $t.startsWith('services:'))"
  }
  # Dry runs too. The cluster-wide names exist: `kubectl create` is refused for that only after
  # the admission rules, so those probes show the refusals, and the live policies the rest.
  ag_net_admission_works() {
    local ADM_NS=agent-runs t=argocd.argoproj.io/tracking-id n=kruzer-verify-probe all='{"endpointSelector":{},"ingress":[{}]}' any='{"podSelector":{}}'
    local cnp=(CiliumNetworkPolicy cilium.io/v2) ccnp=(cluster-network-policies CiliumClusterwideNetworkPolicy cilium.io/v2) net=agent-runs-network-policies
    adm_probe "$net" "${cnp[@]}" "$n" '{}' "$all" &&
      adm_probe "$net" "${cnp[@]}" "$n" "{\"$t\":\"monitoring:cilium.io/CiliumNetworkPolicy:agent-runs/$n\"}" "$all" &&
      adm_probe "$net" NetworkPolicy networking.k8s.io/v1 "$n" "{\"$t\":\"monitoring:networking.k8s.io/NetworkPolicy:agent-runs/$n\"}" "$any" &&
      adm_probe admitted "${cnp[@]}" "$n" "{\"$t\":\"agents:cilium.io/CiliumNetworkPolicy:agent-runs/$n\"}" "$all" &&
      adm_probe "${ccnp[@]}" "$n" '{}' "$all" &&
      adm_probe "${ccnp[@]}" "$n" "{\"$t\":\"agents:cilium.io/CiliumClusterwideNetworkPolicy:agent-runs/$n\"}" "$all" &&
      adm_probe "${ccnp[@]}" agent-runtime "{\"$t\":\"monitoring:cilium.io/CiliumClusterwideNetworkPolicy:monitoring/agent-runtime\"}" "$all" &&
      adm_probe "${ccnp[@]}" service-default "{\"$t\":\"agents:cilium.io/CiliumClusterwideNetworkPolicy:agent-runs/service-default\"}" "$all" || return 1
    # The live ones are admitted as they are (an update that changes nothing).
    for n in agent-runtime agent-runtime-db service-default; do
      kubectl get ciliumclusterwidenetworkpolicy "$n" -o json | kubectl replace --dry-run=server -f - || return 1
    done
    ADM_NS=backstage
    adm_probe admitted "${cnp[@]}" kruzer-verify-probe '{}' "$all"
  }
  # Dry runs: no pod starts. Each refused pod breaks one rule only, and the message must be
  # that rule's; the admitted ones leave automountServiceAccountToken unset.
  ag_admission_works() {
    local ADM_NS=agent-runs pod=(agent-runs-pods Pod v1 kruzer-verify-probe '{}') ok v
    ok='{"serviceAccountName":"agent-sandbox","securityContext":{"runAsNonRoot":true,"runAsUser":65532,"seccompProfile":{"type":"RuntimeDefault"}},
      "containers":[{"name":"x","image":"registry.k8s.io/pause:3.10","securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}'
    ag_with() { jq -c "$1" <<<"$ok"; }
    adm_probe admitted Pod v1 kruzer-verify-probe '{}' "$ok" || return 1
    adm_probe "${pod[@]}" "$(ag_with '.serviceAccountName = "default" | .automountServiceAccountToken = false')" | grep -F 'runs as the ServiceAccount' || return 1
    # Every allowed volume type and projected source.
    adm_probe admitted Pod v1 kruzer-verify-probe '{}' "$(ag_with '.volumes = [{name: "e", emptyDir: {}}, {name: "s", secret: {secretName: "x"}},
      {name: "c", configMap: {name: "x"}}, {name: "d", downwardAPI: {items: [{path: "l", fieldRef: {fieldPath: "metadata.labels"}}]}},
      {name: "p", projected: {sources: [{secret: {name: "x"}}, {configMap: {name: "x"}}, {downwardAPI: {items: [{path: "l", fieldRef: {fieldPath: "metadata.labels"}}]}}]}}]')" || return 1
    # Whole jq filters in single quotes: bash 3.2 (macOS) expands braces in "$(ag_with "...")".
    for v in '.volumes = [{name: "v", csi: {driver: "x.example.com"}}]' \
        '.volumes = [{name: "v", persistentVolumeClaim: {claimName: "x"}}]' \
        '.volumes = [{name: "v", ephemeral: {volumeClaimTemplate: {spec: {accessModes: ["ReadWriteOnce"], resources: {requests: {storage: "1Mi"}}}}}}]'; do
      adm_probe "${pod[@]}" "$(ag_with "$v")" | grep -F 'a volume in agent-runs is emptyDir' || return 1
    done
    # Where the API server has podCertificate or clusterTrustBundle behind a disabled feature
    # gate, it drops the field: that probe then only shows that an empty source is refused.
    for v in '.volumes = [{name: "v", projected: {sources: [{serviceAccountToken: {path: "t"}}]}}]' \
        '.volumes = [{name: "v", projected: {sources: [{podCertificate: {signerName: "example.com/x", keyType: "ED25519", credentialBundlePath: "t"}}]}}]' \
        '.volumes = [{name: "v", projected: {sources: [{clusterTrustBundle: {name: "x", path: "t"}}]}}]'; do
      adm_probe "${pod[@]}" "$(ag_with "$v")" | grep -F 'a projected source in agent-runs is secret' || return 1
    done
    # Kubernetes also adds the token volume here; the automount rule answers first.
    adm_probe "${pod[@]}" "$(ag_with '.automountServiceAccountToken = true')" | grep -F 'does not set automountServiceAccountToken' || return 1
    adm_probe agent-runs-token-secrets Secret v1 kruzer-verify-probe '{"kubernetes.io/service-account.name":"default"}' null '{"type":"kubernetes.io/service-account-token"}' &&
      adm_probe admitted Secret v1 kruzer-verify-probe '{}'
  }
  # One made before the policy would stay. Names only: never the Secrets' data.
  ag_no_token_secret() {
    local out
    kubectl get namespace agent-runs || return 1
    out="$(kubectl -n agent-runs get secrets --field-selector type=kubernetes.io/service-account-token -o name)" || return 1
    [ -z "$out" ]
  }
  # Who may add an ephemeral container to a sandbox (the policies do not cover it): PUT and
  # PATCH on pods/ephemeralcontainers, so update and patch; create is listed for good measure.
  # Prints "Kind:namespace/name" per subject outside the allowlist; fails if it cannot read
  # RBAC or misses system:masters (the positive control). RBAC only, as reader_extra_grants.
  ag_ephemeral_grants() {
    local subjects
    # shellcheck disable=SC2016  # $x, $b… are jq variables
    subjects="$(kubectl get clusterroles,roles,clusterrolebindings,rolebindings -A -o json | jq -r '
      def has_any($xs): any(.[]?; . as $x | $xs | index($x));
      def grants: ((.apiGroups // []) | has_any(["", "*"]))
        and ((.resources // []) | has_any(["*", "*/*", "pods/*", "*/ephemeralcontainers", "pods/ephemeralcontainers"]))
        and ((.verbs // []) | has_any(["create", "update", "patch", "*"]));
      ([.items[] | select(.kind == "ClusterRole" or .kind == "Role")
        | {key: "\(.kind)/\(.metadata.namespace // "")/\(.metadata.name)", value: any(.rules[]?; grants)}] | from_entries) as $roles
      | [.items[] | select(.kind == "ClusterRoleBinding" or (.kind == "RoleBinding" and .metadata.namespace == "agent-runs"))
        | . as $b | select($roles["\(.roleRef.kind)/\(if .roleRef.kind == "Role" then $b.metadata.namespace else "" end)/\(.roleRef.name)"])
        | .subjects[]? | "\(.kind):\(.namespace // "")/\(.name)"] | unique | .[]')" || return 1
    grep -xF 'Group:/system:masters' <<<"$subjects" >/dev/null || return 1
    # Allowed: the cluster admins, Argo CD (it manages every object) and Kubernetes' garbage
    # collector. Anyone else fails the check until added here, on purpose.
    awk '
      /^Group:\/system:masters$/ { next }
      /^ServiceAccount:argocd\/argocd-(application-controller|server)$/ { next }
      /^ServiceAccount:kube-system\/generic-garbage-collector$/ { next }
      { printf " %s", $0 }' <<<"$subjects"
  }
  check "agent-runs enforces Pod Security restricted and is a service namespace (service-secrets, ghcr-pull)" ag_ns
  check "the sandboxes' LiteLLM keys are synced (one per agent)" ag_keys 12
  check "every pod in agent-runs: egress and ingress closed by default, only the listed outside hosts" ag_policy
  if pn_on litellm && pn_on backstage; then
    if ag_probe_setup >/dev/null 2>&1; then
      check "from a sandbox: the agents' MCP server answers, and does not run create_service" ag_probe_mcp 6
      check "from a sandbox: nothing else of the portal, by any path (closes D8's gap: create_service)" ag_probe_closed 2
      check "from a sandbox: only the call to the model reaches LiteLLM" ag_probe_model 6
      check "Hubble hides the headers and queries of the sandboxes' requests" ag_hubble_redacts 3
      check "from a sandbox: GitHub and the Go proxy answer; the runtime's API and other addresses do not" ag_probe_net 2
      check "from a sandbox: DNS refuses a name outside the list" ag_probe_dns 2
    else
      fail "the sandbox probe's pod did not start in agent-runs"
    fi
    kubectl -n agent-runs delete pod "$AG_PROBE" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  fi
  check "only the runtime launches Jobs, and only in agent-runs" ag_rbac
  check "the sandboxes' ServiceAccount reads no Secret (Kubernetes RBAC$([ "$(secrets_backend)" = openbao ] && echo ', OpenBao'))" ag_sandbox_sa
  check "every pod in agent-runs runs as the sandboxes' account, with no token and only the allowed volumes" ag_sandbox_pods
  check "admission rules for agent-runs bound and failing closed" ag_admission_bound
  check "they refuse another account, any volume or projected source not allowed and a token Secret, and admit a sandbox" ag_admission_works 6
  check "agent-runs holds no ServiceAccount token Secret" ag_no_token_secret
  check "admission rules for the sandboxes' network policies bound and failing closed" ag_net_admission_bound
  check "they refuse a policy from any other component, and admit the platform's" ag_net_admission_works 6
  if extra="$(ag_ephemeral_grants)"; then
    if [ -z "$extra" ]; then
      pass "only cluster admins, Argo CD and the garbage collector may add ephemeral containers to a sandbox (RBAC)"
    else
      fail "RBAC lets others add ephemeral containers in agent-runs:$extra"
    fi
  else
    fail "could not read who may add ephemeral containers in agent-runs (RBAC)"
  fi
fi

# --- Repos by kind and per-service secrets (phase 2 plan D13, D14; T6) -------------------
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  echo "Repos by kind and secret scoping"
  OWNER="$(values_cfg '.github.owner')"
  # Every repo of the org that is not archived has a kind (topic) and the ruleset of its
  # kind: platform components need risk-tier; one created from the template (both topics)
  # exactly ci and risk-tier, only from GitHub Actions, and no bypass (ADR 0018); services
  # need 1 code-owner review and no bypass.
  repos_by_kind() {
    local repo repos topics id rs bad=""
    # Read the list first: a failing or empty listing must fail the check, not skip it.
    repos="$(gh repo list "$OWNER" --no-archived --limit 200 --json name --jq '.[].name')" || return 1
    [ -n "$repos" ] || return 1
    for repo in $repos; do
      topics="$(gh api "repos/$OWNER/$repo/topics" --jq '.names | join(",")')" || return 1
      id="$(gh api "repos/$OWNER/$repo/rulesets" --jq '.[] | select(.name == "main") | .id')"
      rs="$( [ -n "$id" ] && gh api "repos/$OWNER/$repo/rulesets/$id")"
      [ -n "$rs" ] || rs='{}'
      case ",$topics," in
        *,kruzer-service,*,kruzer-platform-component,*|*,kruzer-platform-component,*,kruzer-service,*|*,kruzer-service,kruzer-platform-component,*|*,kruzer-platform-component,kruzer-service,*)
          jq -e '.enforcement == "active" and (.bypass_actors | length == 0) and ([.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | "\(.context) \(.integration_id)"] | sort == ["ci 15368", "risk-tier 15368"])' <<<"$rs" >/dev/null || bad="$bad $repo(platform, from template)" ;;
        *,kruzer-platform-component,*)
          jq -e '.enforcement == "active" and ([.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | index("risk-tier"))' <<<"$rs" >/dev/null || bad="$bad $repo(platform)" ;;
        *,kruzer-service,*)
          jq -e '.enforcement == "active" and (.bypass_actors | length == 0) and ([.rules[] | select(.type == "pull_request") | .parameters | select(.required_approving_review_count >= 1 and .require_code_owner_review)] | length == 1) and ([.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "ci" and .integration_id == 15368)] | length == 1)' <<<"$rs" >/dev/null || bad="$bad $repo(service)" ;;
        *) bad="$bad $repo(no-kind)" ;;
      esac
    done
    [ -z "$bad" ] || { echo "wrong or missing ruleset:$bad" >&2; return 1; }
  }
  # The platform components the services ApplicationSet deploys are exactly the repos with
  # both topics (their namespaces are reserved for services).
  components_listed() {
    local want have
    want="$(gh repo list "$OWNER" --no-archived --limit 200 --json name,repositoryTopics \
      --jq '.[] | select([.repositoryTopics[]?.name] | (index("kruzer-service") and index("kruzer-platform-component"))) | .name' | sort)"
    have="$(yq -r '.platformComponents[]' "$REPO_ROOT/platform/services/values.yaml" | sort)"
    # A listed component may not exist yet (created later); every existing one must be listed.
    [ -n "$want" ] || return 0
    [ -z "$(comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))" ]
  }
  # service-secrets authenticates with the requesting namespace's own account. On OpenBao the
  # policy is templated by that namespace; on Secret Manager each secret is bound to one
  # account (infra/gke/verify.sh reads the bindings).
  secrets_scoped() {
    if [ "$(secrets_backend)" = gcpsm ]; then
      kubectl get clustersecretstore service-secrets -o json \
        | jq -e '.spec.provider.gcpsm.auth | keys == ["workloadIdentity"] and (.workloadIdentity.serviceAccountRef | .name == "default" and (has("namespace") | not))' >/dev/null
      return
    fi
    kubectl get clustersecretstore service-secrets -o json \
      | jq -e '.spec.provider.vault.auth.kubernetes.serviceAccountRef | .name == "default" and (has("namespace") | not)' >/dev/null &&
    bao_root_q 'bao read -format=json auth/kubernetes/role/external-secrets-services' \
      | jq -e '.data.bound_service_account_names == ["default"] and .data.bound_service_account_namespaces == ["*"]' >/dev/null &&
    bao_root_q 'bao policy read external-secrets-services' | grep 'metadata.service_account_namespace' >/dev/null
  }
  check "every repo of the org has a kind and the ruleset of its kind" repos_by_kind
  check "the platform components deployed as services are all listed (reserved namespaces)" components_listed
  check "service-secrets is scoped per namespace (each service reads only its own secrets)" secrets_scoped
else
  warn_check "repos by kind not checked (gh not authenticated)"
fi

# --- Repository and security (criteria 9, 10, 11) ----------------------------------
gitleaks_clean() { gitleaks git --redact --no-banner --config "$REPO_ROOT/.gitleaks.toml" --exit-code 1 "$REPO_ROOT"; }
# CI of the commit Argo CD runs (HEAD of the tracked branch). Right after a push it may
# still be running: the retries wait for it.
ci_green() {
  local head
  head="$(git -C "$REPO_ROOT" ls-remote origin "refs/heads/$REVISION" | cut -f1)"
  [ "$(gh run list --repo "$REPO_SLUG" --commit "$head" --workflow ci --json conclusion --jq '.[0].conclusion')" = success ]
}
# Sensitive material lives outside the repo, readable only by the owner.
local_material_private() {
  local f
  for f in "$KUBECONFIG_FILE" "$KRUZER_HOME/deploy-key" ${init_file:+"$init_file"}; do
    [ -f "$f" ] && [ "$(file_mode "$f")" = 600 ] || return 1
    case "$f" in "$REPO_ROOT"/*) return 1 ;; esac
  done
}
no_sensitive_tracked() {
  ! git -C "$REPO_ROOT" ls-files | grep -Ei '(^|/)(kubeconfig[^/]*|[^/]*\.kubeconfig|\.env(\..*)?|[^/]*\.(pem|key|p12|pfx|tfstate)|deploy-key(\.pub)?|openbao-init[^/]*\.json|id_(rsa|ed25519)[^/]*)$'
}
# Every image actually running has a tag or digest, and it is not "latest".
running_images_pinned() {
  ! kubectl get pods -A -o json \
    | jq -r '.items[].spec | (.containers + (.initContainers // []))[].image' | sort -u \
    | awk -F/ '{ last=$NF } last !~ /[:@]/ || last ~ /:latest$/ { print; bad=1 } END { exit !bad }'
}

echo "Repository and security"
check "gitleaks: no secrets in the whole Git history" gitleaks_clean
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  check "CI green for the commit Argo CD runs" ci_green 36
else
  warn_check "CI status not checked (gh not authenticated)"
fi
check "kubeconfig, deploy key and OpenBao init material outside the repo, mode 600" local_material_private
check "no kubeconfig, key, .env, state or init file tracked in Git" no_sensitive_tracked
check "every running image has a pinned tag (no latest)" running_images_pinned

echo "Access from this machine"
if curl -s -o /dev/null --max-time 5 "$SCHEME://argocd.$DOMAIN/"; then
  pass "*.$DOMAIN resolves"
else
  warn_check "*.$DOMAIN doesn't resolve here (not a cluster problem): run 'make dns-check'"
fi

# Provider-specific checks that need its cloud API (plan §4): infra/<provider>/verify.sh.
provider="$(yq -r '.provider // ""' "$INFRA_CONFIG")"
if [[ ! "$provider" =~ ^[a-z0-9-]+$ ]]; then
  fail "provider in $INFRA_CONFIG is not a plain name"
elif [ -x "$REPO_ROOT/infra/$provider/verify.sh" ]; then
  echo "Infra ($provider)"
  "$REPO_ROOT/infra/$provider/verify.sh" || fail "infra/$provider/verify.sh"
fi

echo
if ((failed)); then echo "verify FAILED"; exit 1; fi
echo "verify OK"
