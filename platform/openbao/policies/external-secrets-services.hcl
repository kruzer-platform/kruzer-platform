# Store "service-secrets": each service namespace reads ONLY its own secrets,
# services_<its namespace>_*, plus services_shared_* (values every service may read, such
# as ghcr-pull). Phase 2 plan D13, ADR 0006 (amended); flat keys: D16, ADR 0024.
#
# ESO authenticates with the requesting namespace's own `default` ServiceAccount, so the
# namespace in the token's identity is the ExternalSecret's. KUBERNETES_ACCESSOR is
# replaced by scripts/openbao-init.sh with the kubernetes auth mount's accessor (it
# differs per OpenBao install). Kubernetes names never contain `_`, so the prefix
# services_<namespace>_ never matches another namespace's keys (services_a_ is not a
# prefix of services_a-b_*). Checked in phase 2 T6 and again in GKE T5: own key read,
# another service's key denied (403), shared read.
path "secret/data/services_{{identity.entity.aliases.KUBERNETES_ACCESSOR.metadata.service_account_namespace}}_*" {
  capabilities = ["read"]
}

path "secret/metadata/services_{{identity.entity.aliases.KUBERNETES_ACCESSOR.metadata.service_account_namespace}}_*" {
  capabilities = ["read", "list"]
}

path "secret/data/services_shared_*" {
  capabilities = ["read"]
}

path "secret/metadata/services_shared_*" {
  capabilities = ["read", "list"]
}
