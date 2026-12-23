#!/usr/bin/env bash
# Infra layer, provider "gke": destroys the cluster module (cluster, nodes, disks, VPC, static IP,
# Workload Identity grants) and the contract. The foundation stays: backups, budget and the
# secrets outlive any cluster (plan §4, D3). make infra-destroy removes it too.
# shellcheck source=infra/gke/terraform.sh
source "$(dirname "$0")/terraform.sh"

tf_run cluster destroy

# Cluster-bound material: useless without the cluster.
for f in "$KUBECONFIG_FILE" "$CLUSTER_FILE"; do
  [ -e "$f" ] && rm -f "$f" && log "Removed $f"
done
[ -n "${KRUZER_DESTROYING:-}" ] || log "Done. Kept: the foundation (make infra-destroy ENV=$ENV CONFIRM=$ENV removes it) and $ENV_HOME/"
