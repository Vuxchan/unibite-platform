resource "google_compute_network" "vpc" {
  name                    = "unibite-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "main" {
  name          = "unibite-main"
  ip_cidr_range = "10.10.0.0/24"
  region        = var.region
  network       = google_compute_network.vpc.id
}

# 1. Allow public HTTP/HTTPS traffic to Nginx (port 80 for ACME HTTP-01 and HTTPS redirect, port 443 for API)
resource "google_compute_firewall" "web" {
  name      = "unibite-allow-web"
  network   = google_compute_network.vpc.id
  direction = "INGRESS"

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["web"]
}

# 2. Allow SSH only via Identity-Aware Proxy (IAP) for all VMs in the VPC
resource "google_compute_firewall" "ssh_iap" {
  name      = "unibite-allow-ssh-iap"
  network   = google_compute_network.vpc.id
  direction = "INGRESS"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = var.ssh_source_ranges # default in variables.tf: ["35.235.240.0/20"]
  # Omit target_tags so this rule applies to all VMs in the VPC
}

# 3. Allow internal traffic from CI VM to app VMs (SSH deploy, Prometheus /metrics, and node_exporter)
resource "google_compute_firewall" "ci_to_app" {
  name      = "unibite-allow-ci-to-app"
  network   = google_compute_network.vpc.id
  direction = "INGRESS"

  allow {
    protocol = "tcp"
    ports    = ["22", "9100", "8080"]
  }

  source_tags = ["ci"]
  target_tags = ["app"]
}