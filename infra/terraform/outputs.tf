# Read by Ansible: terraform output -json > ../ansible/tf_outputs.json
output "staging_ip" {
  value = module.staging.external_ip
}

output "prod_ip" {
  value = module.prod.external_ip
}

output "staging_fqdn" {
  value = module.staging.fqdn
}

output "prod_fqdn" {
  value = module.prod.fqdn
}

output "registry_url" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.unibite.repository_id}"
}

output "ci_sa_email" {
  value = google_service_account.ci.email
}
