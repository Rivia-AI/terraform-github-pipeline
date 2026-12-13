variable "github_repository" {
  description = "Name (without owner) of the GitHub repository that holds the pipeline. The owner comes from the github provider. It must already exist, unless create_repository is set."
  type        = string
}

variable "github_owner" {
  description = "Owner of the repository: the same as the github provider's owner. Required with create_repository."
  type        = string
  default     = null
}

variable "create_repository" {
  description = <<-EOT
    Create the repository from a template instead of using an existing one. null: the repository must exist.
    On destroy the repository is archived, not deleted, so the client's code is never lost; delete it by hand if
    that is really wanted. Reviewer teams get read access to the new repository, which GitHub requires.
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

variable "branch" {
  description = "Branch that deploys. Environments only accept deployments from it, and branch protection is applied to it."
  type        = string
  default     = "main"
}

variable "oidc_subject_format" {
  description = <<-EOT
    Format of the "sub" claim in GitHub's OIDC tokens for this repository. It must match, or Azure rejects the
    login (AADSTS700213). Check with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
      immutable - "use_immutable_subject": true (GitHub's default for new repositories):
                  repo:<owner>@<owner_id>/<repo>@<repo_id>:...
      name      - older repositories: repo:<owner>/<repo>:...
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
  description = "Override the subject prefix entirely (e.g. the sub_claim_prefix returned by the API above, or for custom org templates). The suffixes :pull_request, :ref:refs/heads/<branch> and :environment:<env> are appended."
  type        = string
  default     = null
}

variable "github_owner_id" {
  description = "Numeric ID of the repository owner, for the immutable subject format. Default: looked up as a GitHub organization (set it for user-owned repositories)."
  type        = number
  default     = null
}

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
  description = "Put a CanNotDelete lock on the state storage account. It is removed first on destroy."
  type        = bool
  default     = true
}

variable "environments" {
  description = <<-EOT
    Deployment environments, keyed by name: any names the client uses (dev, qa, uat, staging, prod...).
    For each one the module creates the Azure identities and state container, the GitHub environment and
    required check, and in the repository (see generate_environment_files):
      .github/workflows/deploy-<env>.yml - the environment's own pipeline (managed: kept up to date)
      environments/<env>/tfpipeline/     - a README describing that pipeline (managed)
      environments/<env>/azure/          - the environment's Terraform (created once, then the client's)

    subscription_id              - Azure subscription this environment deploys into.
    deploy_role_definition_names - Roles for the deploy identity at deploy_scope. Default Contributor.
    deploy_scope                 - Scope of the deploy roles. Default: the whole subscription.
    require_approval             - Require a manual approval before apply/destroy. Default true.
    reviewer_users / reviewer_teams - GitHub user logins / team slugs who can approve (max 6 in total).
    prevent_self_review          - The person who triggered a run cannot approve it. Default true.
    wait_timer_minutes           - Extra delay before a deployment can proceed. Default 0.
    deploy_on_module_changes     - Also run this environment's pipeline when modules/ changes. Default false:
                                   only changes to environments/<env>/azure/ deploy it.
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

  validation {
    condition     = length(var.environments) > 0 && alltrue([for k in keys(var.environments) : can(regex("^[a-z0-9-]{1,20}$", k))])
    error_message = "Define at least one environment; names must be 1-20 lowercase letters, digits or hyphens."
  }

  validation {
    condition = alltrue([
      for e in values(var.environments) :
      !e.require_approval || length(e.reviewer_users) + length(e.reviewer_teams) > 0
    ])
    error_message = "Every environment with require_approval = true needs at least one reviewer_users or reviewer_teams entry."
  }

  validation {
    condition     = alltrue([for e in values(var.environments) : length(e.reviewer_users) + length(e.reviewer_teams) <= 6])
    error_message = "GitHub allows at most 6 required reviewers (users + teams) per environment."
  }

  validation {
    condition     = alltrue([for e in values(var.environments) : can(regex("^[0-9a-fA-F-]{36}$", e.subscription_id))])
    error_message = "subscription_id must be a subscription GUID."
  }
}

variable "branch_protection" {
  description = <<-EOT
    Protection for the deploy branch.
    enabled                         - Manage branch protection. Requires a public repo or a paid GitHub plan.
    required_approving_review_count - PR approvals needed to merge.
    enforce_admins                  - Apply the rules to admins too.
    extra_status_checks             - Required checks in addition to Validate, Checkov and Plan (<env>).
    require_signed_commits          - Require signed commits on the branch.
  EOT
  type = object({
    enabled                         = optional(bool, true)
    required_approving_review_count = optional(number, 1)
    enforce_admins                  = optional(bool, true)
    extra_status_checks             = optional(list(string), [])
    require_signed_commits          = optional(bool, false)
  })
  default = {}
}

variable "github_variable_name" {
  description = "Repository Actions variable that receives the per-environment Azure settings (read by the workflows)."
  type        = string
  default     = "AZURE_ENVIRONMENTS"
}

variable "tags" {
  description = "Tags for all Azure resources created by the module."
  type        = map(string)
  default     = {}
}

variable "generate_environment_files" {
  description = <<-EOT
    Commit each environment's pipeline and folders to the repository (see environments). On the first apply they are
    committed before branch protection exists. Later changes are refused by branch protection when enforce_admins is
    true; see the operations runbook.
  EOT
  type        = bool
  default     = true
}

variable "project" {
  description = "Project name written to each new environment's terraform.tfvars (used in resource names). Default: name_prefix."
  type        = string
  default     = null
}
