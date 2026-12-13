# Service accounts for each VM role (least-privilege identity separation)
resource "google_service_account" "ci" {
  account_id   = "unibite-ci"
  display_name = "UniBite CI VM"
}

resource "google_service_account" "staging" {
  account_id   = "unibite-staging"
  display_name = "UniBite Staging VM"
}

resource "google_service_account" "prod" {
  account_id   = "unibite-prod"
  display_name = "UniBite Prod VM"
}

# Artifact Registry permissions: CI can push images; staging and prod can only pull
resource "google_artifact_registry_repository_iam_member" "ci_writer" {
  project    = google_artifact_registry_repository.unibite.project
  location   = google_artifact_registry_repository.unibite.location
  repository = google_artifact_registry_repository.unibite.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.ci.email}"
}

resource "google_artifact_registry_repository_iam_member" "app_reader" {
  for_each = {
    staging = google_service_account.staging.email
    prod    = google_service_account.prod.email
  }

  project    = google_artifact_registry_repository.unibite.project
  location   = google_artifact_registry_repository.unibite.location
  repository = google_artifact_registry_repository.unibite.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${each.value}"
}

# Secret Manager permissions: each app VM can only read its own environment secret
resource "google_secret_manager_secret_iam_member" "env_accessor" {
  for_each = {
    staging = google_service_account.staging.email
    prod    = google_service_account.prod.email
  }

  project   = google_secret_manager_secret.env[each.key].project
  secret_id = google_secret_manager_secret.env[each.key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${each.value}"
}

# Project-level observability permissions for all 3 service accounts
locals {
  service_accounts = {
    ci      = google_service_account.ci.email
    staging = google_service_account.staging.email
    prod    = google_service_account.prod.email
  }

  telemetry_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
  ]

  sa_telemetry_bindings = {
    for pair in flatten([
      for sa_key, sa_email in local.service_accounts : [
        for role in local.telemetry_roles : {
          key   = "${sa_key}:${role}"
          email = sa_email
          role  = role
        }
      ]
    ]) : pair.key => pair
  }
}

resource "google_project_iam_member" "telemetry" {
  for_each = local.sa_telemetry_bindings

  project = var.project_id
  role    = each.value.role
  member  = "serviceAccount:${each.value.email}"
}