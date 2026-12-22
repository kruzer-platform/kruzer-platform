#!/usr/bin/env bash
# Shared by infra/gke/{up,down,destroy}.sh: reads clusters/<env>/infra.yaml and runs Terraform
# on one of the two root modules (plan §4). Source it; do not run it.
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib.sh"
require_tools gcloud terraform yq

GKE_DIR="$REPO_ROOT/infra/gke"
PROJECT="$(infra_cfg '.gcp.project')"
REGION="$(infra_cfg '.gcp.region')"
# Both reach gcloud and Terraform as arguments: plain names only (lesson 0035).
[[ "$PROJECT" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || die "gcp.project in $INFRA_CONFIG is not a GCP project ID"
[[ "$REGION" =~ ^[a-z]+-[a-z]+[0-9]+$ ]] || die "gcp.region in $INFRA_CONFIG is not a GCP region"
STATE_BUCKET="$PROJECT-kruzer-tfstate"
BILLING_FILE="$ENV_HOME/billing-account"

# What Terraform needs before its first read, so it is not Terraform's to create: the Cloud
# Resource Manager API (the provider reads the project through it) and the state bucket, which
# must exist before terraform init. No make target ever deletes the bucket (plan §4).
bootstrap_project() {
  gcloud services enable cloudresourcemanager.googleapis.com --project "$PROJECT"
  gcloud storage buckets describe "gs://$STATE_BUCKET" --project "$PROJECT" --format='value(name)' >/dev/null 2>&1 && return 0
  log "Creating the Terraform state bucket gs://$STATE_BUCKET"
  gcloud storage buckets create "gs://$STATE_BUCKET" --project "$PROJECT" --location "$REGION" \
    --uniform-bucket-level-access --public-access-prevention
  gcloud storage buckets update "gs://$STATE_BUCKET" --project "$PROJECT" --versioning >/dev/null
}

# The billing account ID is personal data (plan §4): read from ~/.kruzer, checked, and handed to
# Terraform as a sensitive variable through the environment. Never printed, not even on error.
load_billing_account() {
  [ -s "$BILLING_FILE" ] || die "missing $BILLING_FILE (plan §13, S1.6)"
  [ -n "$(find "$BILLING_FILE" -maxdepth 0 -perm 600)" ] || die "$BILLING_FILE must have mode 600"
  local id
  id="$(tr -d '[:space:]' < "$BILLING_FILE")"
  [[ "$id" =~ ^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$ ]] || die "$BILLING_FILE does not hold a billing account ID (XXXXXX-XXXXXX-XXXXXX)"
  export TF_VAR_billing_account="$id"
}

# tf <module> <terraform args...>: runs Terraform in infra/gke/<module> with its variables.
tf() {
  local module="$1"; shift
  terraform -chdir="$GKE_DIR/$module" "$@"
}

tf_vars() {
  case "$1" in
    foundation) printf '%s\n' -var="infra_config=$INFRA_CONFIG" ;;
    cluster)    printf '%s\n' -var="infra_config=$INFRA_CONFIG" -var="state_bucket=$STATE_BUCKET" ;;
    *) die "unknown module $1" ;;
  esac
}

# State per module under one bucket per project. -lockfile=readonly: the committed
# .terraform.lock.hcl decides the providers (plan §4).
tf_init() {
  tf "$1" init -input=false -reconfigure -lockfile=readonly \
    -backend-config="bucket=$STATE_BUCKET" -backend-config="prefix=$1" >/dev/null
}

# Terraform prints resource IDs, and the budget's is billingAccounts/<ID>/budgets/<uuid>:
# `sensitive` does not cover it. The filter reads the ID from the environment, not argv (ps).
redact_billing() {
  perl -pe 'BEGIN { $| = 1 } s/\Q$ENV{TF_VAR_billing_account}\E/<billing-account>/g'
}

# tf_run <module> apply|destroy
tf_run() {
  local module="$1" action="$2" vars=() v
  while IFS= read -r v; do vars+=("$v"); done < <(tf_vars "$module")
  tf_init "$module"
  log "terraform $action: $module"
  if [ "$module" = foundation ]; then
    load_billing_account
    tf "$module" "$action" -input=false -auto-approve "${vars[@]}" 2>&1 | redact_billing
  else
    tf "$module" "$action" -input=false -auto-approve "${vars[@]}"
  fi
}
