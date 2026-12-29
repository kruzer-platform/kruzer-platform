#!/usr/bin/env bash
# Infra layer, provider "rke2-local": stops the VM (plan §4); its disk and the cluster stay.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../../scripts/lib.sh"
require_tools multipass

VM_NAME="${VM_NAME:-$(infra_cfg '.vm.name')}"
log "Stopping VM '$VM_NAME'"
multipass stop "$VM_NAME"
