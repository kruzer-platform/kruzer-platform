variable "infra_config" {
  description = "Path of clusters/<env>/infra.yaml, the only place the parameters live."
  type        = string
}

variable "billing_account" {
  description = "Billing account ID, from ~/.kruzer/<env>/billing-account. Personal data: never printed."
  type        = string
  sensitive   = true
}
