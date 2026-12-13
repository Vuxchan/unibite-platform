# Staging application VM (reusable app_vm module)
module "staging" {
  source = "./modules/app_vm"

  name                  = "unibite-staging"
  env                   = "staging"
  internal_ip           = "10.10.0.20"
  machine_type          = "e2-medium"
  service_account_email = google_service_account.staging.email
  subnetwork            = google_compute_subnetwork.main.id
}

# Production application VM (reusable app_vm module)
module "prod" {
  source = "./modules/app_vm"

  name                  = "unibite-prod"
  env                   = "prod"
  internal_ip           = "10.10.0.30"
  machine_type          = "e2-medium"
  service_account_email = google_service_account.prod.email
  subnetwork            = google_compute_subnetwork.main.id
}

# CI and monitoring VM (Jenkins, SonarQube, Prometheus, Alertmanager, Grafana)
resource "google_compute_instance" "ci" {
  name         = "unibite-ci"
  machine_type = "e2-highmem-2"
  tags         = ["ci"]

  # Allow Terraform to stop and restart the VM when changing machine_type or service_account
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 50
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.main.id
    network_ip = "10.10.0.10"

    # Empty access_config assigns an ephemeral external IP for outbound traffic only
    access_config {}
  }

  # Enforce IAM-based SSH access via OS Login
  metadata = {
    enable-oslogin = "TRUE"
  }

  # Grant broad OAuth scope so actual permissions are controlled strictly by IAM roles
  service_account {
    email  = google_service_account.ci.email
    scopes = ["cloud-platform"]
  }
}