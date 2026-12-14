variable "github_owner" {
  description = "GitHub organisation or user that owns the repository."
  type        = string
}

variable "github_repository" {
  description = "Repository name (without owner). Created from repository_template, unless create_repository is false."
  type        = string
}

variable "create_repository" {
  description = "Create the repository from repository_template. false: use an existing repository (it must contain the template's files)."
  type        = bool
  default     = true
}

variable "repository_template" {
  description = "Template the repository is created from."
  type = object({
    owner      = string
    repository = string
  })
  default = {
    owner      = "Rivia-AI"
    repository = "terraform-pipeline-template"
  }
}

variable "repository_visibility" {
  description = "Visibility of the created repository: private, internal or public. Required reviewers on private repositories need GitHub Team or Enterprise."
  type        = string
  default     = "private"
}

variable "branch" {
  description = "Deploy branch."
  type        = string
  default     = "main"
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
  description = "The environments the repository starts with. See modules/foundation/variables.tf."
  type        = any
}

variable "ruleset" {
  description = "Rules for the deploy branch. See modules/foundation/variables.tf."
  type        = any
  default     = {}
}

variable "tags" {
  description = "Tags for all Azure resources created by the bootstrap."
  type        = map(string)
  default     = {}
}

variable "team_access" {
  description = "Teams (slug => permission) to give access to the repository. Reviewer teams need at least pull."
  type        = map(string)
  default     = {}
}

variable "pipeline_admins" {
  description = "Entra ID object IDs (besides you) that will apply environments/<env>/tfpipeline."
  type        = list(string)
  default     = []
}

variable "environment_module" {
  description = "The release of terraform-github-pipeline you're running: { commit = \"$(git rev-parse <tag>)\", version = \"<tag>\" }. Each tfpipeline folder calls the environment-pipeline module at that commit."
  type = object({
    commit     = string
    version    = string
    repository = optional(string, "git::https://github.com/Rivia-AI/terraform-github-pipeline.git")
  })
}
