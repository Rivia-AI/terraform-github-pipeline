variable "github_owner" {
  description = "GitHub organisation or user that owns the repository."
  type        = string
}

variable "github_repository" {
  description = "Repository name (without owner), already created from the template."
  type        = string
}

variable "branch" {
  description = "Deploy branch."
  type        = string
  default     = "main"
}

variable "oidc_subject_format" {
  description = "immutable (GitHub default for new repos) or name. See modules/github-azure-pipeline/variables.tf."
  type        = string
  default     = "immutable"
}

variable "oidc_subject_prefix" {
  description = "Full OIDC subject prefix override (optional)."
  type        = string
  default     = null
}

variable "github_owner_id" {
  description = "Numeric owner ID; only needed for user-owned repositories with the immutable format."
  type        = number
  default     = null
}

variable "state_subscription_id" {
  description = "Subscription for the state storage account and the pipeline's managed identities."
  type        = string
}

variable "name_prefix" {
  description = "Short lowercase alphanumeric prefix for Azure resource names (2-10 chars)."
  type        = string
}

variable "location" {
  description = "Azure region for state storage and identities."
  type        = string
}

variable "state_storage_replication_type" {
  description = "Replication for the state storage account."
  type        = string
  default     = "ZRS"
}

variable "state_log_analytics_workspace_id" {
  description = "Log Analytics workspace ID for state blob audit logs (optional)."
  type        = string
  default     = null
}

variable "enable_state_delete_lock" {
  description = "CanNotDelete lock on the state storage account."
  type        = bool
  default     = true
}

variable "environments" {
  description = "Deployment environments. See modules/github-azure-pipeline/variables.tf for every option."
  type        = any
}

variable "branch_protection" {
  description = "Deploy-branch protection settings. See modules/github-azure-pipeline/variables.tf."
  type        = any
  default     = {}
}

variable "tags" {
  description = "Tags for all Azure resources created by the bootstrap."
  type        = map(string)
  default     = {}
}
