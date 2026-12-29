#!/usr/bin/env bash
# Shared by every infra/gke/*.sh: reads clusters/<env>/infra.yaml, checks what reaches gcloud,
# kubectl and helm as arguments (plain names only, lesson 0035), and holds the cluster helpers:
# the kubeconfig of the contract and the waits. Source it; do not run it.
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib.sh"
require_tools gcloud gke-gcloud-auth-plugin kubectl helm yq jq

# shellcheck disable=SC2034  # used by the scripts that source this file
GKE_DIR="$REPO_ROOT/infra/gke"
PROJECT="$(infra_cfg '.gcp.project')"
REGION="$(infra_cfg '.gcp.region')"
ZONE="$(infra_cfg '.gcp.zone')"
CLUSTER="$(infra_cfg '.cluster.name')"
[[ "$PROJECT" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || die "gcp.project in $INFRA_CONFIG is not a GCP project ID"
[[ "$REGION" =~ ^[a-z]+-[a-z]+[0-9]+$ ]] || die "gcp.region in $INFRA_CONFIG is not a GCP region"
[[ "$ZONE" =~ ^$REGION-[a-z]$ ]] || die "gcp.zone in $INFRA_CONFIG is not a zone of $REGION"
[[ "$CLUSTER" =~ ^[a-z]([-a-z0-9]{0,38}[a-z0-9])?$ ]] || die "cluster.name in $INFRA_CONFIG is not a GKE cluster name"

# Node pools as "<name> <count>" lines. Call it as pools="$(node_pools)", never in < <(...):
# a die inside a process substitution would not stop the script (lesson 0039). The same goes
# for yq here: its output is read first, so a failure stops the script.
node_pools() {
  local name count list
  list="$(yq -r '.cluster.nodePools[] | [.name, .nodeCount] | @tsv' "$INFRA_CONFIG")"
  [ -n "$list" ] || die "cluster.nodePools in $INFRA_CONFIG is empty"
  while IFS=$'\t' read -r name count; do
    [[ "$name" =~ ^[a-z]([-a-z0-9]{0,38}[a-z0-9])?$ ]] || die "node pool name '$name' in $INFRA_CONFIG is not valid"
    [[ "$count" =~ ^[1-9][0-9]*$ ]] || die "nodeCount of pool '$name' in $INFRA_CONFIG is not a number >= 1"
    printf '%s %s\n' "$name" "$count"
  done <<<"$list"
}

# Nodes the pools ask for now: 0 after make sleep. From their instance groups, not from the
# cluster's currentNodeCount, which is still empty right after the cluster is created (lesson 0052).
nodes_wanted() {
  local urls url n sum=0
  urls="$(gcloud container node-pools list --cluster "$CLUSTER" --zone "$ZONE" --project "$PROJECT" \
    --format='value[delimiter=" "](instanceGroupUrls)')" || die "could not list the node pools of $CLUSTER"
  urls="$(tr ' ;' '\n' <<<"$urls" | sed '/^$/d')"
  [ -n "$urls" ] || die "$CLUSTER has no node pools"
  while read -r url; do
    n="$(gcloud compute instance-groups managed describe "$url" --format='value(targetSize)' </dev/null)" \
      || die "could not read the size of ${url##*/}"
    [[ "$n" =~ ^[0-9]+$ ]] || die "the size of ${url##*/} is not a number: '$n'"
    sum=$((sum + n))
  done <<<"$urls"
  echo "$sum"
}

k() { kubectl --kubeconfig "$KUBECONFIG_FILE" "$@"; }

# Contract, part 1: a kubeconfig for GKE's DNS-based endpoint (plan §4, D4). It holds no static
# credential: gke-gcloud-auth-plugin asks gcloud for a short-lived token. Private, written
# atomically, replaced only when it changed, never printed.
write_kubeconfig() {
  ensure_private_dir "$KRUZER_HOME"
  ensure_private_dir "$ENV_HOME"
  local tmp_dir tmp_kc
  # gcloud writes to $KUBECONFIG, never to ~/.kube/config here. The file must not exist yet:
  # gcloud backs up an existing one (an empty mktemp file left a *.backup on every run).
  tmp_dir="$(umask 077 && mktemp -d "$ENV_HOME/kubeconfig.XXXXXX")"
  tmp_kc="$tmp_dir/config"
  # Removed on any exit, so a failing step leaves no folder behind.
  trap 'rm -f "$tmp_kc"; rmdir "$tmp_dir" 2>/dev/null || true' EXIT
  KUBECONFIG="$tmp_kc" gcloud container clusters get-credentials "$CLUSTER" \
    --zone "$ZONE" --project "$PROJECT" --dns-endpoint >/dev/null 2>&1 \
    || die "gcloud container clusters get-credentials failed for $CLUSTER"
  KRUZER_CTX="kruzer-$ENV" yq -i '(.clusters[].name, .users[].name, .contexts[].name) = strenv(KRUZER_CTX)
      | .contexts[].context.cluster = strenv(KRUZER_CTX)
      | .contexts[].context.user = strenv(KRUZER_CTX)
      | .current-context = strenv(KRUZER_CTX)' "$tmp_kc"
  chmod 600 "$tmp_kc"
  if cmp -s "$tmp_kc" "$KUBECONFIG_FILE"; then rm -f "$tmp_kc"; else mv "$tmp_kc" "$KUBECONFIG_FILE"; fi
  chmod 600 "$KUBECONFIG_FILE"   # also when unchanged: a looser mode left by hand is fixed
  rmdir "$tmp_dir"
  trap - EXIT
}

# Every node of every pool Ready, and every kube-system pod (but Jobs') Running and ready.
wait_cluster_ready() {
  local want=0 name count pools
  pools="$(node_pools)"
  while read -r name count; do want=$((want + count)); done <<<"$pools"
  log "Waiting for $want nodes and the system pods"
  for _ in $(seq 120); do k get --raw /readyz >/dev/null 2>&1 && break; sleep 5; done
  k get --raw /readyz >/dev/null 2>&1 || die "Kubernetes API not ready after 10 min"
  nodes_ready() {
    local n
    n="$(k get nodes -o json 2>/dev/null | jq '[.items[] | select(any(.status.conditions[]; .type == "Ready" and .status == "True"))] | length')"
    [ -n "$n" ] && [ "$n" -eq "$want" ]
  }
  for _ in $(seq 120); do nodes_ready && break; sleep 5; done
  nodes_ready || die "not all $want nodes Ready after 10 min (see: make status ENV=$ENV)"
  system_ready() {
    local n
    n="$(k -n kube-system get pods -o json 2>/dev/null | jq '[.items[]
        | select(.metadata.ownerReferences[0].kind != "Job")
        | select(.status.phase != "Running" or any(.status.containerStatuses[]?; .ready | not))] | length')"
    [ -n "$n" ] && [ "$n" -eq 0 ]
  }
  for _ in $(seq 120); do system_ready && break; sleep 5; done
  system_ready || die "system pods not ready after 10 min (see: make status ENV=$ENV)"
}

# release_until <what> <seconds> <function>: waits until the function prints nothing. A failing
# read is not "nothing left".
release_until() {
  local left end=$((SECONDS + $2))
  while :; do
    if left="$("$3")" && [ -z "$left" ]; then return 0; fi
    [ "$SECONDS" -lt "$end" ] || die "still there after $2 s, $1: ${left:-(could not read them)}. Terraform destroyed nothing, but the release is partly done: run make down ENV=$ENV again, or go back with: kubectl --kubeconfig $KUBECONFIG_FILE uncordon -l kubernetes.io/os=linux, then FORCE=1 make up ENV=$ENV (deleted volumes stay deleted)"
    sleep 5
  done
}
lb_services() { k get services -A -o json | jq -r '.items[] | select(.spec.type == "LoadBalancer") | "\(.metadata.namespace)/\(.metadata.name)"'; }
argocd_controller() { k get pods -n argocd -l app.kubernetes.io/name=argocd-application-controller -o name; }
cloud_disks() { k get pv -o json | jq -r '.items[] | select(.spec.persistentVolumeReclaimPolicy == "Delete") | .metadata.name'; }

# GKE creates forwarding rules, firewall rules and disks for the LoadBalancer Services and the
# volumes. Terraform does not know them: left behind, they cost money and block the VPC's
# destroy. So they go first, through Kubernetes, while its controllers still run.
release_cloud_resources() {
  local list ns name
  # Asleep, Tailscale's operator cannot run to release its Service: stop before touching anything.
  list="$(k get nodes -o name)"
  [ -n "$list" ] || die "$CLUSTER has no nodes (asleep?): run make wake ENV=$ENV first. This run touched nothing"
  list="$(k get services -A -o json | jq -r '.items[] | select(.spec.loadBalancerClass == "tailscale") | .metadata.name')"
  [ -z "$list" ] || k -n tailscale rollout status deploy/operator --timeout=180s >/dev/null \
    || die "Tailscale's operator is not running: it has to release its Service. This run touched nothing. If an earlier make down left the nodes cordoned: kubectl --kubeconfig $KUBECONFIG_FILE uncordon -l kubernetes.io/os=linux"
  list="$(k get pv -o json | jq -r '.items[] | select(.spec.persistentVolumeReclaimPolicy != "Delete") | .metadata.name')"
  [ -z "$list" ] || warn "these volumes keep their disk (reclaim policy), delete it by hand: $(tr '\n' ' ' <<<"$list")"

  # Nothing may bring them back: Argo CD's controller stops, and on cordoned nodes a pod created
  # again stays Pending, so its new claim gets no disk (the classes wait for the first consumer).
  list="$(k get statefulsets -n argocd -l app.kubernetes.io/name=argocd-application-controller -o name)"
  if [ -n "$list" ]; then
    k -n argocd scale "$list" --replicas=0 >/dev/null
    release_until "Argo CD's controller" 120 argocd_controller
  fi
  k cordon -l kubernetes.io/os=linux >/dev/null

  # Tailscale's operator is still running: it removes its device from the tailnet.
  list="$(lb_services)"
  if [ -n "$list" ]; then
    log "Deleting the LoadBalancer Services: $(tr '\n' ' ' <<<"$list")"
    while IFS=/ read -r ns name; do k -n "$ns" delete service "$name" --wait=false --ignore-not-found >/dev/null; done <<<"$list"
    release_until "LoadBalancer Services" 300 lb_services
  fi

  list="$(cloud_disks)"
  if [ -n "$list" ]; then
    log "Deleting the volumes ($(wc -l <<<"$list" | tr -d ' ')) and the pods that use them"
    k delete pvc -A --all --wait=false >/dev/null
    list="$(k get pods -A -o json | jq -r '.items[] | select(any(.spec.volumes[]?; .persistentVolumeClaim)) | "\(.metadata.namespace)/\(.metadata.name)"')"
    [ -z "$list" ] || while IFS=/ read -r ns name; do k -n "$ns" delete pod "$name" --wait=false --ignore-not-found >/dev/null; done <<<"$list"
    release_until "volumes" 300 cloud_disks
  fi
}
