variable "project_id" {
  description = "GCP project that holds every UniBite resource."
  type        = string
}

variable "billing_account_id" {
  description = "Billing account the budget is attached to (XXXXXX-XXXXXX-XXXXXX)."
  type        = string
}

variable "budget_amount" {
  description = "Monthly budget in the billing account's currency (VND for this account)."
  type        = number
  default     = 2500000
}

variable "region" {
  type    = string
  default = "asia-southeast1"
}

variable "zone" {
  type    = string
  default = "asia-southeast1-b"
}

variable "ssh_source_ranges" {
  description = "Who may reach port 22. Default is Google's IAP range only, so SSH always goes through IAP."
  type        = list(string)
  default     = ["35.235.240.0/20"]
}
