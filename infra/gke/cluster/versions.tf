terraform {
  # Exact: a newer Terraform from Homebrew fails init instead of drifting (plan §4, D13).
  required_version = "= 1.17.3"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "= 8.12.0"
    }
  }

  # bucket and prefix come from infra/gke/terraform.sh (terraform init -backend-config).
  backend "gcs" {}
}
