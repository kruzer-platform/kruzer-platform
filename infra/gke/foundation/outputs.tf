output "backup_bucket" {
  description = "The Postgres backup bucket."
  value       = google_storage_bucket.backups.name
}

output "nodes_service_account" {
  description = "Email of the nodes' service account."
  value       = google_service_account.nodes.email
}

output "project_number" {
  description = "The project number (Workload Identity principals use it)."
  value       = data.google_project.this.number
}

output "secret_keys" {
  description = "The Secret Manager secrets of the catalog (their IDs); the cluster module binds them."
  value       = sort(keys(google_secret_manager_secret.catalog))
}
