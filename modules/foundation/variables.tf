# --- Repository ---

variable "github_owner" {
  description = "Organization (or user) that owns the repository: the same as the github provider's owner."
  type        = string
}

variable "github_repository" {
  description = "Name (without owner) of the repository. Created from create_repository's template unless that is null; then it must already exist."
  type        = string
}

variable "create_repository" {
  description = <<-EOT
    Create the repository from a template. null: the repository must exist and contain the template's files.
    On destroy the repository is archived, not deleted, so the client's code is never lost.
  EOT
  type = object({
    template_owner      = string
    template_repository = string
    visibility          = optional(string, "private")
    description         = optional(string, "Azure infrastructure, deployed by the Terraform pipeline")
  })
  default = null

  validation {
    condition     = var.create_repository == null || contains(["private", "internal", "public"], try(var.create_repository.visibility, ""))
    error_message = "create_repository.visibility must be private, internal or public."
  }
}

variable "team_access" {
  description = "Teams (slug => permission: pull, triage, push, maintain or admin) to give access to the repository. Reviewer teams of an environment need at least pull."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for p in values(var.team_access) : contains(["pull", "triage", "push", "maintain", "admin"], p)])
    error_message = "team_access permissions must be pull, triage, push, maintain or admin."
  }
}

variable "branch" {
  description = "The deploy branch: protected by the ruleset, and the only branch environments accept deployments from."
  type        = string
  default     = "main"
}

variable "ruleset" {
  description = <<-EOT
    Rules for every change to the deploy branch. Each environment adds its own required check (Plan (<env>)).
    enabled                         - Manage the ruleset. Requires a public repo or a paid GitHub plan.
    required_approving_review_count - PR approvals needed to merge.
    extra_status_checks             - Required checks in addition to Validate and Checkov.
    require_signed_commits          - Require signed commits.
    No one can bypass the rules, admins included.
  EOT
  type = object({
    enabled                         = optional(bool, true)
    required_approving_review_count = optional(number, 1)
    extra_status_checks             = optional(list(string), [])
    require_signed_commits          = optional(bool, false)
  })
  default = {}
}

# --- Azure state storage (shared by every environment) ---

variable "name_prefix" {
  description = "Short lowercase alphanumeric prefix for Azure resource names (2-10 chars), e.g. a client or project code."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{2,10}$", var.name_prefix))
    error_message = "name_prefix must be 2-10 lowercase letters or digits."
  }
}

variable "location" {
  description = "Azure region for the state storage and the managed identities."
  type        = string
}

variable "state_resource_group_name" {
  description = "Resource group for state storage and identities. Default: rg-<name_prefix>-tfstate."
  type        = string
  default     = null
}

variable "state_storage_account_name" {
  description = "Globally unique storage account name for Terraform state. Default: derived from name_prefix, subscription and repository."
  type        = string
  default     = null

  validation {
    condition     = var.state_storage_account_name == null || can(regex("^[a-z0-9]{3,24}$", coalesce(var.state_storage_account_name, "x")))
    error_message = "state_storage_account_name must be 3-24 lowercase letters or digits."
  }
}

variable "state_storage_replication_type" {
  description = "Replication for the state storage account. ZRS where the region supports it, otherwise LRS/GRS/GZRS."
  type        = string
  default     = "ZRS"
}

variable "state_soft_delete_retention_days" {
  description = "Days deleted state blobs and containers are recoverable."
  type        = number
  default     = 30
}

variable "state_log_analytics_workspace_id" {
  description = "Log Analytics workspace ID for the state account's blob read/write/delete audit logs. null = no diagnostics."
  type        = string
  default     = null
}

variable "enable_state_delete_lock" {
  description = "Put a CanNotDelete lock on the state storage account. It is removed first on destroy. Turn it off to remove an environment (its container)."
  type        = bool
  default     = true
}

variable "pipeline_admins" {
  description = <<-EOT
    Entra ID object IDs that apply environments/<env>/tfpipeline: they get Storage Blob Data Contributor on the
    tfstate-pipeline container, where that state lives. The identity running the foundation is always included.
  EOT
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Tags for all Azure resources created by the module."
  type        = map(string)
  default     = {}
}

# --- The first environments ---

variable "environments" {
  description = <<-EOT
    The environments the repository starts with, keyed by name: any names the client uses (dev, qa, uat, staging,
    prod...). For each one the foundation commits, before the ruleset exists:
      environments/<env>/tfpipeline/     - calls the environment-pipeline module with these settings. An admin applies
                                           it to create the environment's identities, state, GitHub environment and
                                           required check.
      environments/<env>/azure/          - a starter for the environment's Terraform.
      .github/workflows/deploy-<env>.yml - the environment's own pipeline.
    The files are created once and belong to the repository from then on: changing this map later doesn't change them,
    and environments added later are added in the repository (see the operations runbook).
    Settings: see modules/environment-pipeline/variables.tf.
  EOT
  type = map(object({
    subscription_id              = string
    deploy_role_definition_names = optional(list(string), ["Contributor"])
    deploy_scope                 = optional(string)
    require_approval             = optional(bool, true)
    reviewer_users               = optional(list(string), [])
    reviewer_teams               = optional(list(string), [])
    prevent_self_review          = optional(bool, true)
    wait_timer_minutes           = optional(number, 0)
    deploy_on_module_changes     = optional(bool, false)
  }))
  default = {}

  validation {
    condition     = alltrue([for k in keys(var.environments) : can(regex("^[a-z0-9-]{1,20}$", k))])
    error_message = "Environment names must be 1-20 lowercase letters, digits or hyphens."
  }

  validation {
    condition     = alltrue([for e in values(var.environments) : can(regex("^[0-9a-fA-F-]{36}$", e.subscription_id))])
    error_message = "subscription_id must be a subscription GUID."
  }

  validation {
    condition = alltrue([
      for e in values(var.environments) :
      !e.require_approval || length(e.reviewer_users) + length(e.reviewer_teams) > 0
    ])
    error_message = "Every environment with require_approval = true needs at least one reviewer_users or reviewer_teams entry."
  }
}

variable "environment_module" {
  description = <<-EOT
    The environment-pipeline module each environments/<env>/tfpipeline/main.tf calls, pinned to a commit (a tag can be
    moved; Checkov's CKV_TF_1 requires a commit hash).
    commit     - Full commit hash of the release, e.g. git rev-parse v1.0.0 in terraform-github-pipeline.
    version    - The release's tag, written next to the commit as a comment.
    repository - Where the module is fetched from.
  EOT
  type = object({
    commit     = string
    version    = string
    repository = optional(string, "git::https://github.com/Rivia-AI/terraform-github-pipeline.git")
  })

  validation {
    condition     = can(regex("^[0-9a-f]{40}$", var.environment_module.commit))
    error_message = "environment_module.commit must be a full 40-character commit hash (git rev-parse <tag>)."
  }
}

variable "project" {
  description = "Project name written to each new environment's azure/terraform.tfvars (used in resource names). Default: name_prefix."
  type        = string
  default     = null
}
