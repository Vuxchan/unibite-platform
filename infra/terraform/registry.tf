resource "google_artifact_registry_repository" "unibite" {
  repository_id = "unibite"
  location      = var.region
  format        = "DOCKER"

  # A tag can never be re-pointed, so prod runs exactly the image that passed staging.
  docker_config {
    immutable_tags = true
  }

  # KEEP wins over DELETE: an image is deleted only if it is outside the newest 15 AND older
  # than 30 days, so a recent rollback target survives a burst of builds.
  cleanup_policy_dry_run = false
  cleanup_policies {
    id     = "keep-newest-15"
    action = "KEEP"
    most_recent_versions {
      keep_count = 15
    }
  }
  cleanup_policies {
    id     = "delete-older-than-30d"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "2592000s"
    }
  }
}
