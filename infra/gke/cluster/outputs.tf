output "cluster_name" {
  value = google_container_cluster.this.name
}

output "location" {
  value = google_container_cluster.this.location
}

output "dns_endpoint" {
  description = "The control plane's DNS-based endpoint (plan §4, D4)."
  value       = google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint
}

output "ingress_ip" {
  description = "The static IP for the public load balancer (plan §6)."
  value       = google_compute_address.ingress.address
}
