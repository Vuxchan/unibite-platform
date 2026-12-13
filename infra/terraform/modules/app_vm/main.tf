# Static external IP required for sslip.io hostname stability and MongoDB Atlas IP allowlist
resource "google_compute_address" "external" {
  name         = "${var.name}-ip"
  address_type = "EXTERNAL"
}

resource "google_compute_instance" "vm" {
  name         = var.name
  machine_type = var.machine_type
  tags         = ["web", "app"]

  # Allow Terraform to stop and restart the VM when changing machine_type or service_account
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 30
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = var.subnetwork
    network_ip = var.internal_ip

    access_config {
      nat_ip = google_compute_address.external.address
    }
  }

  # Enforce IAM-based SSH access via OS Login instead of static SSH keys in project metadata
  metadata = {
    enable-oslogin = "TRUE"
  }

  # Grant broad OAuth scope so actual permissions are controlled strictly by IAM roles
  service_account {
    email  = var.service_account_email
    scopes = ["cloud-platform"]
  }
}