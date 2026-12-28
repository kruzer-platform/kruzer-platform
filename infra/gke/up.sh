#!/usr/bin/env bash
# Infra layer, provider "gke": creates or updates the environment's GCP resources with
# Terraform (plan §4): the foundation (APIs, backup bucket, budget, nodes' identity), then the
# cluster (VPC, zonal GKE, Spot node pools, static IP, Workload Identity grants). Then it
# installs our own Cilium (plan §2), waits for the nodes, and writes the contract:
#   ~/.kruzer/<env>/kubeconfig    DNS endpoint, exec plugin, no static credential (600)
#   ~/.kruzer/<env>/cluster.yaml  non-sensitive cluster facts (domain, tls, publicIP, backup)
# Idempotent: a second run reports "No changes" for both modules and leaves Cilium alone.
# shellcheck source=infra/gke/terraform.sh
source "$(dirname "$0")/terraform.sh"

CILIUM_VERSION="$(infra_cfg '.cilium.chartVersion')"
PODS_CIDR="$(infra_cfg '.cluster.network.podsCidr')"
DOMAIN="$(infra_cfg '.domain')"
[[ "$CILIUM_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "cilium.chartVersion in $INFRA_CONFIG is not an exact version"
[[ "$PODS_CIDR" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || die "cluster.network.podsCidr in $INFRA_CONFIG is not a CIDR"
[[ "$DOMAIN" =~ ^([a-z0-9]([-a-z0-9]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "domain in $INFRA_CONFIG is not a DNS name"

node_pools >/dev/null   # the pool list is valid before Terraform creates anything
bootstrap_project
tf_run foundation apply
tf_run cluster apply

# Terraform ignores node_count (make sleep), so it does not wake a sleeping cluster.
nodes_now="$(nodes_wanted)"
[ "$nodes_now" -gt 0 ] || die "$CLUSTER is asleep (0 nodes): run make wake ENV=$ENV"

write_kubeconfig

# The public load balancer's reserved IP (plan §6): Traefik's public Service binds to it.
PUBLIC_IP="$(tf cluster output -raw ingress_ip)" || die "cannot read the ingress_ip output of the cluster module"
[[ "$PUBLIC_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "the cluster module's ingress_ip output is not an IPv4 address"

# Cilium: upgraded only when the chart version or the values changed, so a re-run adds no
# Helm revision. The nodes carry Cilium's taint until its agent runs (T1 a).
want_values="$(PODS_CIDR="$PODS_CIDR" yq -o json -I0 '.ipv4NativeRoutingCIDR = strenv(PODS_CIDR)' "$GKE_DIR/cilium-values.yaml" | jq -S .)"
have_version="$(helm --kubeconfig "$KUBECONFIG_FILE" -n kube-system list --deployed --failed --pending -f '^cilium$' -o json | jq -r '.[0] | select(.status == "deployed") | .chart // ""')"
have_values="$(helm --kubeconfig "$KUBECONFIG_FILE" -n kube-system get values cilium -o json 2>/dev/null | jq -S . || true)"
if [ "$have_version" = "cilium-$CILIUM_VERSION" ] && [ "$have_values" = "$want_values" ]; then
  log "Cilium $CILIUM_VERSION already installed"
else
  log "Installing Cilium $CILIUM_VERSION"
  helm --kubeconfig "$KUBECONFIG_FILE" upgrade --install cilium cilium \
    --repo https://helm.cilium.io/ --version "$CILIUM_VERSION" -n kube-system \
    -f <(printf '%s\n' "$want_values") --wait --timeout 15m >/dev/null
fi
k -n kube-system rollout status ds/cilium --timeout=600s >/dev/null

wait_cluster_ready

BACKUP_BUCKET="$(tf foundation output -raw backup_bucket)" || die "cannot read the backup_bucket output of the foundation module"
[[ "$BACKUP_BUCKET" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || die "the foundation module's backup_bucket output is not a bucket name"
CLUSTER_ID="$(gcloud container clusters describe "$CLUSTER" --zone "$ZONE" --project "$PROJECT" --format='value(id)')" || die "could not read the ID of $CLUSTER"
[[ "$CLUSTER_ID" =~ ^[0-9a-f]{64}$ ]] || die "the ID of $CLUSTER is not what GKE gives (64 hex digits)"

# Contract, part 2: non-sensitive cluster facts for the platform layer. tls: the platform
# serves HTTPS with real certificates (plan §6); ingressIP is empty: no wildcard IP to name.
# publicIP: the reserved static IP of the only public entrypoint (webhooks, plan §6).
# backup: the bucket, and this cluster's own ID, new each time it is created: the databases
# archive under it, so a new cluster never writes over an older one's backups (ADR 0030).
# gcp: where the Secret Manager store authenticates (Workload Identity, plan §7), all from infra.yaml.
contract="# Written by infra/gke/up.sh. Do not edit: it is regenerated on every run.
provider: gke
env: $ENV
domain: $DOMAIN
ingressIP: \"\"
publicIP: $PUBLIC_IP
tls: true
gcp:
  project: $PROJECT
  location: $ZONE
  cluster: $CLUSTER
backup:
  destination: gs://$BACKUP_BUCKET
  clusterId: \"${CLUSTER_ID:0:12}\""
[ "$(cat "$CLUSTER_FILE" 2>/dev/null)" = "$contract" ] || printf '%s\n' "$contract" > "$CLUSTER_FILE"

log "Cluster ready: $CLUSTER ($ZONE)"
echo "    kubeconfig: $KUBECONFIG_FILE"
echo "    contract:   $CLUSTER_FILE"
echo "    use it:     export KUBECONFIG=$KUBECONFIG_FILE"
