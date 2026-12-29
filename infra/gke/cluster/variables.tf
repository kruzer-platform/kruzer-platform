variable "infra_config" {
  description = "Path of clusters/<env>/infra.yaml, the only place the parameters live."
  type        = string
}

variable "state_bucket" {
  description = "The Terraform state bucket, to read the foundation module's outputs."
  type        = string
}
