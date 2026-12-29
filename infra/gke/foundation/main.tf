# Foundation of a GKE environment: what outlives any cluster (plan §4). `make infra-down` keeps
# it; only `make infra-destroy ENV=<env> CONFIRM=<env>` removes it (D3).

locals {
  cfg     = yamldecode(file(var.infra_config))
  project = local.cfg.gcp.project
  region  = local.cfg.gcp.region
  name    = local.cfg.cluster.name

  # One Secret Manager secret per backend key of the catalog this environment uses (plan §7,
  # D17). Only the secrets: their values come from the Mac (infra/gke/secrets-load.sh) and
  # never pass through Terraform, so its state holds none.
  catalog = yamldecode(file(var.secrets_catalog))
  secret_keys = toset(distinct(flatten([
    for s in local.catalog.secrets : [for t in s.targets : t.key] if contains(s.environments, var.environment)
  ])))

  apis = [
    "billingbudgets.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "secretmanager.googleapis.com",
    "serviceusage.googleapis.com",
    "storage.googleapis.com",
  ]

  # Every credit type but the promotional one (the USD 300), so the budget tracks the real cost
  # while the credit lasts and GKE's free tier credit still applies (plan §9). Never
  # EXCLUDE_ALL_CREDITS: it would count the ~$73/month management fee.
  credit_types = [
    "COMMITTED_USAGE_DISCOUNT",
    "COMMITTED_USAGE_DISCOUNT_DOLLAR_BASE",
    "DISCOUNT",
    "FREE_TIER",
    "SUBSCRIPTION_BENEFIT",
    "SUSTAINED_USAGE_DISCOUNT",
  ]
}

provider "google" {
  project = local.project
  region  = local.region
  # The Billing Budgets API refuses user credentials without a quota project (plan §13, S1.5).
  user_project_override = true
  billing_project       = local.project
}

data "google_project" "this" {
  project_id = local.project
}

resource "google_project_service" "apis" {
  for_each = toset(local.apis)
  service  = each.value
  # Turning an API off on destroy would break whatever else uses it, and gains nothing.
  disable_on_destroy = false
}

# Postgres backups (CloudNativePG's Barman Cloud plugin, T9). The cluster module grants the
# CloudNativePG ServiceAccounts access through Workload Identity.
resource "google_storage_bucket" "backups" {
  name                        = "${local.project}-kruzer-backups"
  location                    = upper(local.region)
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  # infra-destroy is the deliberate full wipe (criterion 1): it empties the bucket.
  force_destroy = true

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age = 30
    }
    action {
      type = "Delete"
    }
  }

  # Versioning keeps a deleted or overwritten backup as a noncurrent version: 7 days, then gone,
  # so storage does not grow forever. After that, soft delete keeps it 7 more days.
  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 7
    }
    action {
      type = "Delete"
    }
  }

  soft_delete_policy {
    retention_duration_seconds = 604800
  }

  depends_on = [google_project_service.apis]
}

# The nodes' own identity: only what a node needs (logs, metrics), instead of the Compute
# Engine default service account, which can hold Editor on the project.
resource "google_service_account" "nodes" {
  account_id   = "kruzer-nodes"
  display_name = "GKE nodes of ${local.name}"
  depends_on   = [google_project_service.apis]
}

resource "google_project_iam_member" "nodes" {
  project = local.project
  role    = "roles/container.defaultNodeServiceAccount"
  member  = google_service_account.nodes.member
}

resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "${local.name} monthly"

  budget_filter {
    projects               = ["projects/${data.google_project.this.number}"]
    credit_types_treatment = "INCLUDE_SPECIFIED_CREDITS"
    credit_types           = local.credit_types
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(local.cfg.budget.usd)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  depends_on = [google_project_service.apis]
}

# The secrets of the catalog, without versions. infra-destroy deletes them; the Mac keeps the
# values. Each is billed by its active versions (one, the loader destroys the rest).
resource "google_secret_manager_secret" "catalog" {
  for_each = local.secret_keys

  secret_id = each.key
  labels = {
    kruzer-store = startswith(each.key, "platform_") ? "platform" : "services"
  }

  replication {
    auto {}
  }

  depends_on = [google_project_service.apis]

  lifecycle {
    precondition {
      # Plain-name parts joined by _ (D16); make lint checks the same in the catalog.
      condition     = can(regex("^(platform|services)(_[a-z0-9]([-a-z0-9]*[a-z0-9])?){2,}$", each.key))
      error_message = "catalog keys are platform_<namespace>_<name> or services_<namespace>_<name>, plain-name parts."
    }
  }
}
