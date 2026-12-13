data "google_project" "this" {}

# Emails go to the billing account's Billing Admins (the default recipients).
resource "google_billing_budget" "unibite" {
  billing_account = var.billing_account_id
  display_name    = "unibite-monthly"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }

  # No currency_code: it defaults to the billing account's currency and must match it.
  amount {
    specified_amount {
      units = tostring(var.budget_amount)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
  }
}
