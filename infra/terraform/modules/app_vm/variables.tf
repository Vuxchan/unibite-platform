variable "name" {
  description = "Compute instance name (e.g. unibite-staging, unibite-prod)"
  type        = string
}

variable "env" {
  description = "Deployment environment: staging or prod"
  type        = string

  validation {
    condition     = contains(["staging", "prod"], var.env)
    error_message = "env must be either \"staging\" or \"prod\"."
  }
}

variable "internal_ip" {
  description = "Static internal IP address within the VPC subnet"
  type        = string
}

variable "service_account_email" {
  description = "Email of the dedicated least-privilege service account attached to the VM"
  type        = string
}

variable "machine_type" {
  description = "GCE machine type (e.g. e2-medium)"
  type        = string
}

variable "subnetwork" {
  description = "Self link or ID of the VPC subnetwork created in the root module"
  type        = string
}