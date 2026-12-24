# External Secrets Operator: read-only access to the platform's secrets.
# Keys follow the convention shared by every backend (D16, ADR 0024):
#   platform_<namespace>_<name>   (KV v2 mounted at secret/)
path "secret/data/platform_*" {
  capabilities = ["read"]
}

path "secret/metadata/platform_*" {
  capabilities = ["read", "list"]
}
