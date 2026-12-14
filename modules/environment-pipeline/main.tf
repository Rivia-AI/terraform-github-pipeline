# One environment's pipeline: its Azure identities and state container, and its GitHub environment, settings variable
# and required check. Called from environments/<env>/tfpipeline/ in the client's repository, applied by an admin.

data "azurerm_client_config" "current" {}

data "azurerm_resource_group" "state" {
  name = var.state_resource_group_name
}

data "azurerm_storage_account" "state" {
  name                = var.state_storage_account_name
  resource_group_name = var.state_resource_group_name
}

data "github_repository" "this" {
  name = var.github_repository
}

# Owner ID for the immutable OIDC subject format.
data "github_organization" "owner" {
  count = var.oidc_subject_prefix == null && var.oidc_subject_format == "immutable" && var.github_owner_id == null ? 1 : 0

  name         = local.repo_owner
  summary_only = true
}

data "github_user" "reviewer" {
  for_each = toset(var.reviewer_users)
  username = each.key
}

data "github_team" "reviewer" {
  for_each = toset(var.reviewer_teams)
  slug     = each.key
}

locals {
  env            = var.environment
  repo_full_name = data.github_repository.this.full_name
  repo_owner     = split("/", local.repo_full_name)[0]
  owner_id       = coalesce(var.github_owner_id, try(tonumber(data.github_organization.owner[0].id), null), -1)

  # Must equal the "sub" claim prefix GitHub puts in this repository's OIDC tokens.
  oidc_subject_prefix = coalesce(
    var.oidc_subject_prefix,
    var.oidc_subject_format == "immutable"
    ? "repo:${local.repo_owner}@${local.owner_id}/${var.github_repository}@${data.github_repository.this.repo_id}"
    : "repo:${local.repo_full_name}",
  )

  # The repository variable the workflows read for this environment: AZURE_ENV_<ENV>, e.g. AZURE_ENV_DEV.
  config_variable = "AZURE_ENV_${upper(replace(local.env, "-", "_"))}"

  tags = merge(
    {
      managed_by  = "terraform"
      purpose     = "github-actions-terraform-pipeline"
      repository  = local.repo_full_name
      environment = local.env
    },
    var.tags,
  )

  # Three identities, each trusted for exactly one GitHub OIDC subject:
  #   pr     - speculative plans on pull requests. Reader + read-only state.
  #   plan   - plans on the deploy branch, before approval. Reader + read/write state (state lock).
  #   deploy - apply/destroy, only inside the approved GitHub environment. Deploy roles + read/write state.
  identities = {
    pr     = "${local.oidc_subject_prefix}:pull_request"
    plan   = "${local.oidc_subject_prefix}:ref:refs/heads/${var.branch}"
    deploy = "${local.oidc_subject_prefix}:environment:${local.env}"
  }

  role_assignments = merge(
    { for kind in ["pr", "plan"] : "${kind}/Reader" => { identity = kind, role = "Reader", scope = "/subscriptions/${var.subscription_id}" } },
    { for role in var.deploy_role_definition_names : "deploy/${role}" => { identity = "deploy", role = role, scope = coalesce(var.deploy_scope, "/subscriptions/${var.subscription_id}") } },
    # State: each identity only reaches this environment's container.
    { for kind in keys(local.identities) : "${kind}/state" => {
      identity = kind
      role     = kind == "pr" ? "Storage Blob Data Reader" : "Storage Blob Data Contributor"
      scope    = azurerm_storage_container.state.id
    } },
  )
}

# --- Azure ---

resource "azurerm_storage_container" "state" {
  #checkov:skip=CKV2_AZURE_21:Blob audit logging is configured at account level (the foundation's state_log_analytics_workspace_id)
  name                  = "tfstate-${local.env}"
  storage_account_id    = data.azurerm_storage_account.state.id
  container_access_type = "private"
}

resource "azurerm_user_assigned_identity" "this" {
  for_each = local.identities

  name                = "id-${var.name_prefix}-${local.env}-${each.key}"
  resource_group_name = data.azurerm_resource_group.state.name
  location            = data.azurerm_resource_group.state.location
  tags                = merge(local.tags, { role = each.key })
}

# GitHub OIDC trust: each identity accepts tokens for exactly one subject.
resource "azurerm_federated_identity_credential" "this" {
  for_each = local.identities

  name                      = "github-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.this[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = each.value
}

resource "azurerm_role_assignment" "this" {
  for_each = local.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
  description          = "GitHub Actions (${local.repo_full_name}) ${local.env}-${each.value.identity}"
}

# --- GitHub ---

# Everything this environment's workflows need. Not secret: IDs and names only.
resource "github_actions_variable" "config" {
  repository    = var.github_repository
  variable_name = local.config_variable
  value = jsonencode({
    tenant_id             = data.azurerm_client_config.current.tenant_id
    subscription_id       = var.subscription_id
    pr_client_id          = azurerm_user_assigned_identity.this["pr"].client_id
    plan_client_id        = azurerm_user_assigned_identity.this["plan"].client_id
    deploy_client_id      = azurerm_user_assigned_identity.this["deploy"].client_id
    state_storage_account = data.azurerm_storage_account.state.name
    state_container       = azurerm_storage_container.state.name
  })
}

# The approval gate. Only jobs in this environment get a token the deploy identity accepts.
resource "github_repository_environment" "this" {
  repository          = var.github_repository
  environment         = local.env
  prevent_self_review = var.prevent_self_review
  wait_timer          = var.wait_timer_minutes

  dynamic "reviewers" {
    for_each = var.require_approval ? [1] : []
    content {
      users = [for u in var.reviewer_users : tonumber(data.github_user.reviewer[u].id)]
      teams = [for t in var.reviewer_teams : tonumber(data.github_team.reviewer[t].id)]
    }
  }

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }

  lifecycle {
    precondition {
      condition     = !var.require_approval || length(var.reviewer_users) + length(var.reviewer_teams) > 0
      error_message = "require_approval = true needs at least one reviewer_users or reviewer_teams entry."
    }
    precondition {
      condition     = length(var.reviewer_users) + length(var.reviewer_teams) <= 6
      error_message = "GitHub allows at most 6 required reviewers (users + teams) per environment."
    }
    # GitHub silently drops a reviewer team that has no access to the repository, then rejects the
    # environment with an unhelpful 422. Fail at plan time instead.
    precondition {
      condition = alltrue([
        for t in var.reviewer_teams :
        contains([for r in data.github_team.reviewer[t].repositories_detailed : r.repo_id], data.github_repository.this.repo_id)
      ])
      error_message = "Every reviewer_teams entry must have at least read access to ${local.repo_full_name}. Grant it with the foundation's team_access, then re-apply."
    }
  }
}

resource "github_repository_environment_deployment_policy" "this" {
  repository     = var.github_repository
  environment    = github_repository_environment.this.environment
  branch_pattern = var.branch
}

# This environment's PR plan must pass before merging. The foundation's ruleset holds the rules for every PR.
resource "github_repository_ruleset" "plan_check" {
  count = var.required_check ? 1 : 0

  name        = "plan-${local.env}"
  repository  = var.github_repository
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["refs/heads/${var.branch}"]
      exclude = []
    }
  }

  rules {
    required_status_checks {
      strict_required_status_checks_policy = true

      required_check {
        context = "Plan (${local.env})"
      }
    }
  }
}
