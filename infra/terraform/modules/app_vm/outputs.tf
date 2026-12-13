output "external_ip" {
  description = "Static external IP address of the app VM"
  value       = google_compute_address.external.address
}

output "fqdn" {
  description = "sslip.io FQDN mapped to the static external IP"
  value       = "${var.env == "prod" ? "api" : "api-staging"}.${replace(google_compute_address.external.address, ".", "-")}.sslip.io"
}