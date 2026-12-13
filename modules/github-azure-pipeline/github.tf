data "github_user" "reviewer" {
  for_each = local.reviewer_users
  username = each.key
}

data "github_team" "reviewer" {
  for_each = local.reviewer_teams
  slug     = each.key
}

# The client's repository, created from the template with the pipeline already in it.
resource "github_repository" "this" {
  #checkov:skip=CKV_GIT_1:Visibility is a per-client input (create_repository.visibility), private by default
  count = local.creates_repo ? 1 : 0

  name                   = var.github_repository
  description            = var.create_repository.description
  visibility             = var.create_repository.visibility
  archive_on_destroy     = true
  delete_branch_on_merge = true
  has_issues             = true

  template {
    owner      = var.create_repository.template_owner
    repository = var.create_repository.template_repository
  }

  lifecycle {
    # The template is only used when the repository is created.
    ignore_changes = [template]

    precondition {
      condition     = var.github_owner != null
      error_message = "github_owner is required when create_repository is set."
    }
  }
}

resource "github_repository_vulnerability_alerts" "this" {
  count = local.creates_repo ? 1 : 0

  repository = github_repository.this[0].name
  enabled    = true
}

# Reviewer teams need read access, or GitHub drops them from the environment's reviewers.
resource "github_team_repository" "reviewer" {
  for_each = local.creates_repo ? local.reviewer_teams : toset([])

  team_id    = data.github_team.reviewer[each.key].id
  repository = github_repository.this[0].name
  permission = "pull"
}

# Everything the workflows need, per environment, in one JSON variable. Nothing client-specific lives in the repo.
resource "github_actions_variable" "azure_environments" {
  repository    = local.repo_name
  variable_name = var.github_variable_name
  value = jsonencode({
    for env, cfg in var.environments : env => {
      tenant_id             = local.tenant_id
      subscription_id       = cfg.subscription_id
      pr_client_id          = azurerm_user_assigned_identity.this["${env}-pr"].client_id
      plan_client_id        = azurerm_user_assigned_identity.this["${env}-plan"].client_id
      deploy_client_id      = azurerm_user_assigned_identity.this["${env}-deploy"].client_id
      state_storage_account = azurerm_storage_account.state.name
      state_container       = azurerm_storage_container.state[env].name
    }
  })
}

# The approval gate. Only jobs in these environments get a token the deploy identity accepts.
resource "github_repository_environment" "this" {
  for_each = var.environments

  repository          = local.repo_name
  environment         = each.key
  prevent_self_review = each.value.prevent_self_review
  wait_timer          = each.value.wait_timer_minutes

  depends_on = [github_team_repository.reviewer]

  dynamic "reviewers" {
    for_each = each.value.require_approval ? [1] : []
    content {
      users = [for u in each.value.reviewer_users : tonumber(data.github_user.reviewer[u].id)]
      teams = [for t in each.value.reviewer_teams : tonumber(data.github_team.reviewer[t].id)]
    }
  }

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }

  lifecycle {
    # GitHub silently drops a reviewer team that has no access to the repository, then rejects the
    # environment with an unhelpful 422. Fail at plan time instead.
    # Not needed when the module creates the repository: it grants the access itself (github_team_repository).
    precondition {
      condition = local.creates_repo ? true : alltrue([
        for t in each.value.reviewer_teams :
        contains([for r in data.github_team.reviewer[t].repositories_detailed : r.repo_id], local.repo_id)
      ])
      error_message = "Every reviewer_teams entry of environment \"${each.key}\" must have at least read access to ${local.repo_full_name}. Grant it in the repository's Settings > Collaborators and teams, then re-apply."
    }
  }
}

resource "github_repository_environment_deployment_policy" "this" {
  for_each = var.environments

  repository     = local.repo_name
  environment    = github_repository_environment.this[each.key].environment
  branch_pattern = var.branch
}

resource "github_branch_protection" "this" {
  #checkov:skip=CKV_GIT_5:Approval count is a per-client input (branch_protection.required_approving_review_count)
  #checkov:skip=CKV_GIT_6:Signed commits are a per-client input (branch_protection.require_signed_commits)
  count = var.branch_protection.enabled ? 1 : 0

  # On the first apply, commit the environment files before main is protected.
  depends_on = [github_repository_file.managed, github_repository_file.scaffold]

  repository_id                   = local.repo_node_id
  pattern                         = var.branch
  enforce_admins                  = var.branch_protection.enforce_admins
  allows_force_pushes             = false
  allows_deletions                = false
  require_conversation_resolution = true
  require_signed_commits          = var.branch_protection.require_signed_commits

  required_status_checks {
    strict   = true
    contexts = local.required_status_checks
  }

  required_pull_request_reviews {
    required_approving_review_count = var.branch_protection.required_approving_review_count
    dismiss_stale_reviews           = true
  }
}
