# Store "service-secrets": each service namespace reads ONLY its own secrets,
# services/<its namespace>/*, plus services/shared/* (values every service may read, such
# as ghcr-pull). Phase 2 plan D13, ADR 0006 (amended).
#
# ESO authenticates with the requesting namespace's own `default` ServiceAccount, so the
# namespace in the token's identity is the ExternalSecret's. KUBERNETES_ACCESSOR is
# replaced by scripts/openbao-init.sh with the kubernetes auth mount's accessor (it
# differs per OpenBao install). Checked in phase 2 T6: own path read, another service's
# path denied (403), shared read.
path "secret/data/services/{{identity.entity.aliases.KUBERNETES_ACCESSOR.metadata.service_account_namespace}}/*" {
  capabilities = ["read"]
}

path "secret/metadata/services/{{identity.entity.aliases.KUBERNETES_ACCESSOR.metadata.service_account_namespace}}/*" {
  capabilities = ["read", "list"]
}

path "secret/data/services/shared/*" {
  capabilities = ["read"]
}

path "secret/metadata/services/shared/*" {
  capabilities = ["read", "list"]
}
