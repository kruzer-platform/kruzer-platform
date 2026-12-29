variable "infra_config" {
  description = "Path of clusters/<env>/infra.yaml, the only place the parameters live."
  type        = string
}

variable "billing_account" {
  description = "Billing account ID, from ~/.kruzer/<env>/billing-account. Personal data: never printed."
  type        = string
  sensitive   = true
}

variable "secrets_catalog" {
  description = "Path of platform/secret-stores/catalog.yaml: the secrets of every environment (plan §7)."
  type        = string
}

variable "environment" {
  description = "The environment (clusters/<env>), to pick the catalog's values it uses."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.environment))
    error_message = "environment is a plain name."
  }
}
