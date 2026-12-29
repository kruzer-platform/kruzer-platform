#!/usr/bin/env bash
# Infra layer, provider "gke": destroys the cluster module (cluster, nodes, disks, VPC, static IP,
# Workload Identity grants) and the contract. The foundation stays: backups, budget and the
# secrets outlive any cluster (plan §4, D3). make infra-destroy removes it too.
# The load balancers and disks GKE made for the cluster go first. SKIP_RELEASE=1 skips that, for
# a cluster whose API no longer answers: then look for leftovers in the project by hand.
# shellcheck source=infra/gke/terraform.sh
source "$(dirname "$0")/terraform.sh"

found="$(gcloud container clusters list --project "$PROJECT" --filter="name=$CLUSTER" --format='value(name)')" \
  || die "could not list the clusters of $PROJECT"
if [ -n "$found" ] && [ "${SKIP_RELEASE:-}" = 1 ]; then
  warn "SKIP_RELEASE=1: the load balancers and disks GKE made are not deleted. Look for them in $PROJECT afterwards"
elif [ -n "$found" ]; then
  write_kubeconfig
  release_cloud_resources
fi

tf_run cluster destroy

# Cluster-bound material: useless without the cluster.
for f in "$KUBECONFIG_FILE" "$CLUSTER_FILE"; do
  [ -e "$f" ] && rm -f "$f" && log "Removed $f"
done
[ -n "${KRUZER_DESTROYING:-}" ] || log "Done. Kept: the foundation (make infra-destroy ENV=$ENV CONFIRM=$ENV removes it) and $ENV_HOME/"
