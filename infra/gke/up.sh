#!/usr/bin/env bash
# Infra layer, provider "gke": creates or updates the environment's GCP resources with
# Terraform (plan §4): the foundation (APIs, backup bucket, budget, nodes' identity), then the
# cluster (VPC, zonal GKE, Spot node pools, static IP, Workload Identity grants).
# Idempotent: a second run reports "No changes" for both modules.
# shellcheck source=infra/gke/terraform.sh
source "$(dirname "$0")/terraform.sh"

bootstrap_project
tf_run foundation apply
tf_run cluster apply
