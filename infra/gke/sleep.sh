#!/usr/bin/env bash
# Infra layer, provider "gke": resizes every node pool to 0 (criterion 11, plan §9). The control
# plane is free; PVC disks, the static IP, the load balancer and the buckets keep costing.
# Terraform ignores node_count, so a later make infra-up does not wake it.
# shellcheck source=infra/gke/gke.sh
source "$(dirname "$0")/gke.sh"

pools="$(node_pools)"

while read -r pool _; do
  log "Resizing node pool $pool to 0"
  out="$(gcloud container clusters resize "$CLUSTER" --node-pool "$pool" --num-nodes 0 \
    --zone "$ZONE" --project "$PROJECT" --quiet 2>&1)" || die "resize of node pool $pool failed: $out"
done <<<"$pools"
log "Asleep: make wake ENV=$ENV brings the nodes back"
