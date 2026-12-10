data "azurerm_client_config" "current" {}

data "github_repository" "this" {
  name = var.github_repository
}

locals {
  repo_full_name = data.github_repository.this.full_name
  tenant_id      = data.azurerm_client_config.current.tenant_id

  oidc_issuer   = "https://token.actions.githubusercontent.com"
  oidc_audience = "api://AzureADTokenExchange"

  state_resource_group_name = coalesce(var.state_resource_group_name, "rg-${var.name_prefix}-tfstate")
  state_storage_account_name = coalesce(
    var.state_storage_account_name,
    "st${var.name_prefix}tf${substr(sha1("${data.azurerm_client_config.current.subscription_id}/${local.repo_full_name}"), 0, 8)}",
  )

  tags = merge(
    {
      managed_by = "terraform"
      purpose    = "github-actions-terraform-pipeline"
      repository = local.repo_full_name
    },
    var.tags,
  )

  # Three identities per environment, each trusted for exactly one GitHub OIDC subject:
  #   pr     - speculative plans on pull requests. Reader + read-only state.
  #   plan   - plans on the deploy branch, before approval. Reader + read/write state (state lock).
  #   deploy - apply/destroy, only inside the approved GitHub environment. Deploy roles + read/write state.
  identities = merge([
    for env, cfg in var.environments : {
      "${env}-pr" = {
        env     = env
        kind    = "pr"
        subject = "repo:${local.repo_full_name}:pull_request"
      }
      "${env}-plan" = {
        env     = env
        kind    = "plan"
        subject = "repo:${local.repo_full_name}:ref:refs/heads/${var.branch}"
      }
      "${env}-deploy" = {
        env     = env
        kind    = "deploy"
        subject = "repo:${local.repo_full_name}:environment:${env}"
      }
    }
  ]...)

  role_assignments = merge(
    # Read access to the environment's subscription for planning.
    {
      for key, id in local.identities : "${key}/Reader" => {
        identity = key
        role     = "Reader"
        scope    = "/subscriptions/${var.environments[id.env].subscription_id}"
      } if id.kind != "deploy"
    },
    # Write access for the deploy identity.
    merge([
      for env, cfg in var.environments : {
        for role in cfg.deploy_role_definition_names : "${env}-deploy/${role}" => {
          identity = "${env}-deploy"
          role     = role
          scope    = coalesce(cfg.deploy_scope, "/subscriptions/${cfg.subscription_id}")
        }
      }
    ]...),
    # State: each identity only reaches its own environment's container.
    {
      for key, id in local.identities : "${key}/state" => {
        identity = key
        role     = id.kind == "pr" ? "Storage Blob Data Reader" : "Storage Blob Data Contributor"
        scope    = azurerm_storage_container.state[id.env].id
      }
    },
  )

  required_status_checks = concat(
    ["Validate", "Checkov"],
    [for env in keys(var.environments) : "Plan (${env})"],
    var.branch_protection.extra_status_checks,
  )

  reviewer_users = toset(flatten([for e in values(var.environments) : e.reviewer_users]))
  reviewer_teams = toset(flatten([for e in values(var.environments) : e.reviewer_teams]))
}
