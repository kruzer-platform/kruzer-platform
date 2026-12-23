#!/usr/bin/env bash
# Infra layer, provider "rke2-local": starts the VM and waits for the node (plan §4). OpenBao
# comes back sealed: make up (or make unseal) unseals it.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../../scripts/lib.sh"
require_tools multipass kubectl

VM_NAME="${VM_NAME:-$(infra_cfg '.vm.name')}"
log "Starting VM '$VM_NAME'"
multipass start "$VM_NAME"
for _ in $(seq 120); do
  kubectl --kubeconfig "$KUBECONFIG_FILE" get --raw /readyz >/dev/null 2>&1 && break
  sleep 5
done
kubectl --kubeconfig "$KUBECONFIG_FILE" wait node --all --for=condition=Ready --timeout=600s >/dev/null
log "Awake: run make unseal ENV=$ENV (or make up) to unseal OpenBao"
