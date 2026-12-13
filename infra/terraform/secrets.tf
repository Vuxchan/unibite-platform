# Containers only. Values (the dotenv file) are added with `gcloud secrets versions add`,
# so they never land in the Terraform state.
resource "google_secret_manager_secret" "env" {
  for_each  = toset(["staging", "prod"])
  secret_id = "unibite-${each.key}-env"

  replication {
    auto {}
  }
}
