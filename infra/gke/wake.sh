#!/usr/bin/env bash
# Infra layer, provider "gke": brings every node pool back to its nodeCount in
# clusters/<env>/infra.yaml and waits for the nodes and the system pods (plan §9).
# shellcheck source=infra/gke/gke.sh
source "$(dirname "$0")/gke.sh"

pools="$(node_pools)"

while read -r pool count; do
  log "Resizing node pool $pool to $count"
  out="$(gcloud container clusters resize "$CLUSTER" --node-pool "$pool" --num-nodes "$count" \
    --zone "$ZONE" --project "$PROJECT" --quiet 2>&1)" || die "resize of node pool $pool failed: $out"
done <<<"$pools"
write_kubeconfig
wait_cluster_ready
log "Awake: $CLUSTER"
