terraform {
  required_version = ">= 1.9"

  # Bucket is created by hand once (it cannot hold the state that would create it):
  #   terraform init -backend-config=bucket=<project_id>-tfstate
  backend "gcs" {
    prefix = "unibite"
  }

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12" # any 8.x from 8.12; a new major needs a deliberate bump
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone

  # The Billing Budget API rejects user (ADC) credentials unless quota is charged to a project.
  user_project_override = true
  billing_project       = var.project_id
}
