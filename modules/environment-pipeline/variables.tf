variable "environment" {
  description = "Environment name: any name the client uses (dev, qa, uat, staging, prod...). Must match its folder under environments/."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]{1,20}$", var.environment))
    error_message = "environment must be 1-20 lowercase letters, digits or hyphens."
  }
}

variable "subscription_id" {
  description = "Azure subscription this environment deploys into. Environments can share a subscription."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.subscription_id))
    error_message = "subscription_id must be a subscription GUID."
  }
}

# --- Repository and OIDC ---

variable "github_repository" {
  description = "Name (without owner) of the repository. The owner comes from the github provider."
  type        = string
}

variable "branch" {
  description = "Branch that deploys. The environment only accepts deployments from it."
  type        = string
  default     = "main"
}

variable "oidc_subject_format" {
  description = <<-EOT
    Format of the "sub" claim in GitHub's OIDC tokens for this repository. It must match, or Azure rejects the
    login (AADSTS700213). Check with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
      immutable - repo:<owner>@<owner_id>/<repo>@<repo_id>:... (GitHub's default for new repositories)
      name      - repo:<owner>/<repo>:... (older repositories)
    Ignored when oidc_subject_prefix is set.
  EOT
  type        = string
  default     = "immutable"

  validation {
    condition     = contains(["immutable", "name"], var.oidc_subject_format)
    error_message = "oidc_subject_format must be \"immutable\" or \"name\"."
  }
}

variable "oidc_subject_prefix" {
  description = "Override the subject prefix entirely. The suffixes :pull_request, :ref:refs/heads/<branch> and :environment:<env> are appended."
  type        = string
  default     = null
}

variable "github_owner_id" {
  description = "Numeric ID of the repository owner, for the immutable subject format. Default: looked up as a GitHub organization (set it for user-owned repositories)."
  type        = number
  default     = null
}

# --- Shared state storage, created by the foundation ---

variable "name_prefix" {
  description = "The foundation's name_prefix: used in identity names (id-<name_prefix>-<env>-<kind>)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{2,10}$", var.name_prefix))
    error_message = "name_prefix must be 2-10 lowercase letters or digits."
  }
}

variable "state_resource_group_name" {
  description = "The foundation's resource group: holds the state storage account and this environment's identities."
  type        = string
}

variable "state_storage_account_name" {
  description = "The foundation's state storage account: this environment's state container is created in it."
  type        = string
}

# --- Azure access ---

variable "deploy_role_definition_names" {
  description = "Roles for the deploy identity at deploy_scope. Add Role Based Access Control Administrator if the environment's Terraform creates role assignments."
  type        = list(string)
  default     = ["Contributor"]
}

variable "deploy_scope" {
  description = "Scope of the deploy roles, e.g. a resource group ID. Default: the whole subscription."
  type        = string
  default     = null
}

# --- Approval ---

variable "require_approval" {
  description = "Require a manual approval before apply/destroy."
  type        = bool
  default     = true
}

variable "reviewer_users" {
  description = "GitHub logins who can approve. Users and teams together: at most 6."
  type        = list(string)
  default     = []
}

variable "reviewer_teams" {
  description = "Team slugs (in the repository's organization) who can approve. Each needs at least read access to the repository (the foundation's team_access)."
  type        = list(string)
  default     = []
}

variable "prevent_self_review" {
  description = "The person who triggered a run can't approve it."
  type        = bool
  default     = true
}

variable "wait_timer_minutes" {
  description = "Extra delay before a deployment can proceed."
  type        = number
  default     = 0
}

# --- Pipeline ---

variable "deploy_on_module_changes" {
  description = "Also run this environment's pipeline when modules/ changes. Default: only changes to environments/<env>/azure/ deploy it."
  type        = bool
  default     = false
}

variable "required_check" {
  description = "Require this environment's PR plan (Plan (<env>)) before merging, with a repository ruleset. Needs a public repository or a paid GitHub plan."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags for the Azure resources created by the module."
  type        = map(string)
  default     = {}
}
