#!/usr/bin/env bash
# Infra layer, provider "gke": destroys everything of the environment but the Terraform state
# bucket: the cluster module, then the foundation, which empties and deletes the backup bucket
# and deletes the budget (criterion 1, D3). The Mac keeps every secret's value (plan §7).
# Runs only as make infra-destroy ENV=<env> CONFIRM=<env>.
# shellcheck source=infra/gke/terraform.sh
source "$(dirname "$0")/terraform.sh"

[ "${CONFIRM:-}" = "$ENV" ] || die "this deletes the backups of '$ENV': run it as make infra-destroy ENV=$ENV CONFIRM=$ENV"

KRUZER_DESTROYING=1 "$(dirname "$0")/down.sh"
tf_run foundation destroy
log "Done. Kept: gs://$STATE_BUCKET (the state) and $ENV_HOME/"
