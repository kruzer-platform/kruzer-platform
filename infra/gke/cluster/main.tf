# The cluster of a GKE environment (plan §4): VPC, zonal GKE Standard without Dataplane V2
# (our own Cilium, T3), two Spot node pools, the static IP and the Workload Identity grants.
# `make infra-down` destroys exactly this module; the foundation stays (D3).

locals {
  cfg     = yamldecode(file(var.infra_config))
  project = local.cfg.gcp.project
  region  = local.cfg.gcp.region
  zone    = local.cfg.gcp.zone
  name    = local.cfg.cluster.name
  net     = local.cfg.cluster.network
  pools   = { for p in local.cfg.cluster.nodePools : p.name => p }

  foundation = data.terraform_remote_state.foundation.outputs

  # Workload Identity Federation for GKE, with no Google service account in between: the
  # Kubernetes ServiceAccount itself is the principal (plan §7).
  wi_pool = "${local.project}.svc.id.goog"
  # Objects only under the writer's own <namespace>/ prefix, so one database cannot overwrite or
  # delete another's backups (T9 points each ObjectStore at gs://<bucket>/<namespace>/).
  # legacyBucketReader (bucket metadata and listing, which Barman needs, T1 f) is a legacy role
  # and takes no condition: listing shows other prefixes' names, not their content.
  wi_principal = "principal://iam.googleapis.com/projects/${local.foundation.project_number}/locations/global/workloadIdentityPools/${local.wi_pool}/subject"
  # Every ServiceAccount of THIS cluster, never the pool-wide set (plan §7, D17).
  wi_cluster_set = "principalSet://iam.googleapis.com/projects/${local.foundation.project_number}/locations/global/workloadIdentityPools/${local.wi_pool}/kubernetes.cluster/https://container.googleapis.com/v1/projects/${local.project}/locations/${local.zone}/clusters/${local.name}"

  # One secretAccessor binding per secret, never project-wide (D17):
  #   platform_*          → ESO's own ServiceAccount (store platform-secrets)
  #   services_shared_*   → every ServiceAccount of this cluster (only clusterWide values)
  #   services_<ns>_*     → that namespace's default ServiceAccount (store service-secrets)
  secret_members = {
    for k in local.foundation.secret_keys : k => (
      startswith(k, "platform_") ? "${local.wi_principal}/ns/external-secrets/sa/external-secrets" :
      startswith(k, "services_shared_") ? local.wi_cluster_set :
      "${local.wi_principal}/ns/${split("_", k)[1]}/sa/default"
    )
  }

  backup_grants = {
    for pair in setproduct(local.cfg.backupWriters, [
      "roles/storage.objectUser",
      "roles/storage.legacyBucketReader",
    ]) : "${pair[0]} ${pair[1]}" => { ksa = pair[0], ns = split("/", pair[0])[0], role = pair[1] }
  }
}

provider "google" {
  project = local.project
  region  = local.region
}

data "terraform_remote_state" "foundation" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = "foundation"
  }
}

resource "google_compute_network" "this" {
  name                    = local.name
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "nodes" {
  name                     = "${local.name}-nodes"
  network                  = google_compute_network.this.id
  region                   = local.region
  ip_cidr_range            = local.net.nodesCidr
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = local.net.podsCidr
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = local.net.servicesCidr
  }
}

resource "google_container_cluster" "this" {
  name     = local.name
  location = local.zone

  network         = google_compute_network.this.id
  subnetwork      = google_compute_subnetwork.nodes.id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # No Dataplane V2: Cilium is ours, installed by infra/gke/up.sh (plan §2).
  datapath_provider = "LEGACY_DATAPATH"

  # The node pools are separate resources. On 1.36.4+ GKE creates no default pool when
  # initial_node_count and node_config are left out (remove_default_node_pool is deprecated).
  # make infra-down destroys the cluster on purpose (D3); the state is the guard.
  deletion_protection = false

  release_channel {
    channel = "REGULAR"
  }
  min_master_version = local.cfg.cluster.kubernetesVersion

  workload_identity_config {
    workload_pool = local.wi_pool
  }

  # kubectl goes through the DNS-based endpoint, decided by IAM; no IP endpoint (plan §4, D4).
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }
    ip_endpoints_config {
      enabled = false
    }
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false # ours runs in the cluster (plan §8)
    }
  }

  lifecycle {
    # Here, not on the node pools: a precondition of a for_each resource never runs when the
    # map is empty.
    precondition {
      condition     = length(local.pools) > 0 && alltrue([for p in local.pools : p.nodeCount >= 1])
      error_message = "cluster.nodePools in infra.yaml must list at least one pool, each with nodeCount >= 1."
    }
  }

  # The regular channel would move Kubernetes to the next minor under a pinned Cilium. Patch
  # versions still arrive. A minor upgrade is a PR changing kubernetesVersion (plan §4).
  maintenance_policy {
    # An exclusion needs a window: 4 h from 05:00 in Buenos Aires, when nobody uses staging.
    daily_maintenance_window {
      start_time = "08:00" # UTC
    }
    maintenance_exclusion {
      exclusion_name = "no-minor-upgrades"
      start_time     = "2026-12-22T00:00:00Z"
      exclusion_options {
        scope             = "NO_MINOR_UPGRADES"
        end_time_behavior = "UNTIL_END_OF_SUPPORT"
      }
    }
  }
}

resource "google_container_node_pool" "pools" {
  for_each = local.pools

  lifecycle {
    # make sleep resizes the pools to 0 and make wake back; Terraform does not fight it.
    ignore_changes = [node_count]
  }

  name       = each.key
  cluster    = google_container_cluster.this.id
  location   = local.zone
  node_count = each.value.nodeCount

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    max_surge       = 1
    max_unavailable = 0
  }

  node_config {
    machine_type    = each.value.machineType
    spot            = true
    image_type      = "COS_CONTAINERD"
    disk_type       = "pd-balanced"
    disk_size_gb    = local.cfg.cluster.bootDiskGb
    service_account = local.foundation.nodes_service_account
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    # Nothing schedules until our Cilium agent is ready on the node; Cilium removes it (T1 a).
    taint {
      key    = "node.cilium.io/agent-not-ready"
      value  = "true"
      effect = "NO_EXECUTE"
    }
  }

}

# The public load balancer's IP (plan §6): Traefik's webhooks Service uses it (T4).
resource "google_compute_address" "ingress" {
  name   = "${local.name}-ingress"
  region = local.region
}

# Created after the cluster: the project's Workload Identity pool only exists once a cluster
# with Workload Identity does (plan §4). Destroyed and recreated with every cluster.
resource "google_storage_bucket_iam_member" "backup_writers" {
  for_each = local.backup_grants

  bucket = local.foundation.backup_bucket
  role   = each.value.role
  member = "${local.wi_principal}/ns/${split("/", each.value.ksa)[0]}/sa/${split("/", each.value.ksa)[1]}"

  dynamic "condition" {
    for_each = each.value.role == "roles/storage.objectUser" ? [each.value.ns] : []
    content {
      title      = "own-prefix-${condition.value}"
      expression = "resource.name.startsWith(\"projects/_/buckets/${local.foundation.backup_bucket}/objects/${condition.value}/\")"
    }
  }

  depends_on = [google_container_cluster.this]

  lifecycle {
    precondition {
      condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?/[a-z0-9]([-a-z0-9]*[a-z0-9])?$", each.value.ksa))
      error_message = "backupWriters entries are <namespace>/<serviceaccount>, plain DNS labels."
    }
  }
}

# Secret Manager: who reads each secret (plan §7, D17). After the cluster, like the bucket
# grants: the pool exists only with the cluster. A binding names a ServiceAccount in every
# cluster of the project, so the project hosts exactly one cluster (infra/gke/verify.sh, T7).
resource "google_secret_manager_secret_iam_member" "catalog" {
  for_each = local.secret_members

  project   = local.project
  secret_id = each.key
  role      = "roles/secretmanager.secretAccessor"
  member    = each.value

  depends_on = [google_container_cluster.this]

  lifecycle {
    precondition {
      condition     = can(regex("^(platform|services)(_[a-z0-9]([-a-z0-9]*[a-z0-9])?){2,}$", each.key))
      error_message = "catalog keys are platform_<namespace>_<name> or services_<namespace>_<name>, plain-name parts."
    }
  }
}
