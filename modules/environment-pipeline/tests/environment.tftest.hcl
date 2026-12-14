# Unit tests for the environment-pipeline module. Mock providers: no Azure or GitHub access needed.
# Run: cd modules/environment-pipeline && terraform init && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-0000000000aa"
      subscription_id = "00000000-0000-0000-0000-0000000000bb"
    }
  }
  mock_data "azurerm_resource_group" {
    defaults = {
      location = "eastus2"
    }
  }
  mock_data "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg-acme-tfstate/providers/Microsoft.Storage/storageAccounts/stacmetf12345678"
    }
  }
  mock_resource "azurerm_storage_container" {
    override_during = plan
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg-acme-tfstate/providers/Microsoft.Storage/storageAccounts/stacmetf12345678/blobServices/default/containers/tfstate-dev"
    }
  }
}

mock_provider "github" {
  mock_data "github_repository" {
    defaults = {
      full_name = "acme/infra"
      repo_id   = 222
    }
  }
  mock_data "github_organization" {
    defaults = {
      id = "111"
    }
  }
  mock_data "github_user" {
    defaults = {
      id = "333"
    }
  }
  mock_data "github_team" {
    defaults = {
      id                    = "444"
      repositories_detailed = [{ repo_id = 222, repo_name = "infra", role_name = "read" }]
    }
  }
}

variables {
  environment                = "dev"
  subscription_id            = "11111111-1111-1111-1111-111111111111"
  github_repository          = "infra"
  name_prefix                = "acme"
  state_resource_group_name  = "rg-acme-tfstate"
  state_storage_account_name = "stacmetf12345678"
  reviewer_users             = ["alice"]
}

run "immutable_subjects_by_default" {
  command = plan

  assert {
    condition     = output.oidc_subject_prefix == "repo:acme@111/infra@222"
    error_message = "Default subject prefix must be the immutable format."
  }
  assert {
    condition     = length(azurerm_federated_identity_credential.this) == 3
    error_message = "Expected three identities."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["pr"].subject == "repo:acme@111/infra@222:pull_request"
    error_message = "PR identity must trust pull_request tokens only."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["plan"].subject == "repo:acme@111/infra@222:ref:refs/heads/main"
    error_message = "Plan identity must trust the deploy branch only."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["deploy"].subject == "repo:acme@111/infra@222:environment:dev"
    error_message = "Deploy identity must trust its GitHub environment only."
  }
  assert {
    condition     = azurerm_user_assigned_identity.this["deploy"].name == "id-acme-dev-deploy"
    error_message = "Identity names must include the prefix, environment and kind."
  }
}

run "name_subject_format" {
  command = plan
  variables {
    oidc_subject_format = "name"
    branch              = "release"
  }

  assert {
    condition     = azurerm_federated_identity_credential.this["plan"].subject == "repo:acme/infra:ref:refs/heads/release"
    error_message = "Name format must be repo:<owner>/<repo> and follow var.branch."
  }
  assert {
    condition     = length(data.github_organization.owner) == 0
    error_message = "The owner lookup is only needed for the immutable format."
  }
}

run "owner_id_and_prefix_overrides" {
  command = plan
  variables {
    github_owner_id = 999
  }

  assert {
    condition     = output.oidc_subject_prefix == "repo:acme@999/infra@222"
    error_message = "github_owner_id must be used when given."
  }
}

run "prefix_override_wins" {
  command = plan
  variables {
    oidc_subject_prefix = "repo:custom/claim"
  }

  assert {
    condition     = azurerm_federated_identity_credential.this["deploy"].subject == "repo:custom/claim:environment:dev"
    error_message = "oidc_subject_prefix must override the computed prefix."
  }
}

run "least_privilege_roles" {
  command = plan
  variables {
    deploy_role_definition_names = ["Contributor", "User Access Administrator"]
    deploy_scope                 = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-app"
  }

  assert {
    condition = toset(keys(azurerm_role_assignment.this)) == toset([
      "pr/Reader", "plan/Reader", "deploy/Contributor", "deploy/User Access Administrator",
      "pr/state", "plan/state", "deploy/state",
    ])
    error_message = "Unexpected set of role assignments."
  }
  assert {
    condition     = azurerm_role_assignment.this["pr/state"].role_definition_name == "Storage Blob Data Reader"
    error_message = "The PR identity must only read state."
  }
  assert {
    condition     = azurerm_role_assignment.this["plan/state"].role_definition_name == "Storage Blob Data Contributor"
    error_message = "The plan identity needs write access to state for locking."
  }
  assert {
    condition     = endswith(azurerm_role_assignment.this["pr/state"].scope, "/containers/tfstate-dev")
    error_message = "State access must be limited to the environment's own container."
  }
  assert {
    condition     = azurerm_role_assignment.this["pr/Reader"].scope == "/subscriptions/11111111-1111-1111-1111-111111111111"
    error_message = "Reader must be on the environment's own subscription."
  }
  assert {
    condition     = azurerm_role_assignment.this["deploy/Contributor"].scope == "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-app"
    error_message = "Deploy roles must use deploy_scope."
  }
}

run "github_settings" {
  command = plan
  variables {
    environment    = "pre-prod"
    reviewer_users = []
    reviewer_teams = ["approvers"]
  }

  assert {
    condition     = github_actions_variable.config.variable_name == "AZURE_ENV_PRE_PROD"
    error_message = "The settings variable must be AZURE_ENV_<ENV>, upper case, hyphens as underscores."
  }
  assert {
    condition     = azurerm_storage_container.state.name == "tfstate-pre-prod"
    error_message = "Each environment needs its own state container."
  }
  assert {
    condition     = github_repository_environment.this.prevent_self_review == true
    error_message = "Self-review must be blocked by default."
  }
  assert {
    condition     = github_repository_environment.this.reviewers[0].teams == toset([444])
    error_message = "Team reviewers must be resolved to team IDs."
  }
  assert {
    condition     = github_repository_environment_deployment_policy.this.branch_pattern == "main"
    error_message = "The environment must only accept deployments from the deploy branch."
  }
  assert {
    condition     = [for c in github_repository_ruleset.plan_check[0].rules[0].required_status_checks[0].required_check : c.context] == ["Plan (pre-prod)"]
    error_message = "The environment's PR plan must be a required check."
  }
  assert {
    condition     = length(github_repository_ruleset.plan_check[0].bypass_actors) == 0
    error_message = "No one may bypass the required check."
  }
}

run "deploy_workflow" {
  command = plan
  variables {
    environment              = "qa"
    deploy_on_module_changes = true
  }

  assert {
    condition     = output.deploy_workflow_path == ".github/workflows/deploy-qa.yml"
    error_message = "Unexpected pipeline path."
  }
  assert {
    condition     = strcontains(output.deploy_workflow, "name: deploy-qa") && strcontains(output.deploy_workflow, "config_variable: AZURE_ENV_QA") && strcontains(output.deploy_workflow, "group: terraform-qa")
    error_message = "The pipeline must target its own environment and settings variable."
  }
  assert {
    condition     = strcontains(output.deploy_workflow, "\"environments/qa/azure/**\"") && strcontains(output.deploy_workflow, "\"modules/**\"")
    error_message = "deploy_on_module_changes = true must trigger the pipeline on modules/ too."
  }
}

run "deploy_workflow_own_folder_only_by_default" {
  command = plan

  assert {
    condition     = !strcontains(output.deploy_workflow, "modules/**")
    error_message = "By default only the environment's own folder triggers its pipeline."
  }
}

run "no_approval_environment" {
  command = plan
  variables {
    require_approval = false
    reviewer_users   = []
  }

  assert {
    condition     = length(github_repository_environment.this.reviewers) == 0
    error_message = "require_approval = false must not add reviewers."
  }
}

run "rejects_reviewer_team_without_repo_access" {
  command = plan
  variables {
    reviewer_teams = ["approvers"]
  }

  override_data {
    target = data.github_team.reviewer["approvers"]
    values = {
      id                    = "444"
      repositories_detailed = [{ repo_id = 999, repo_name = "other", role_name = "write" }]
    }
  }
  expect_failures = [github_repository_environment.this]
}

run "rejects_approval_without_reviewers" {
  command = plan
  variables {
    reviewer_users = []
  }
  expect_failures = [github_repository_environment.this]
}

run "rejects_too_many_reviewers" {
  command = plan
  variables {
    reviewer_users = ["a", "b", "c", "d"]
    reviewer_teams = ["e", "f", "g"]
  }

  override_data {
    target = data.github_team.reviewer["e"]
    values = { id = "1", repositories_detailed = [{ repo_id = 222, repo_name = "infra", role_name = "read" }] }
  }
  expect_failures = [github_repository_environment.this]
}

run "rejects_bad_environment_name" {
  command = plan
  variables {
    environment = "Prod_1"
  }
  expect_failures = [var.environment]
}

run "rejects_bad_subscription_id" {
  command = plan
  variables {
    subscription_id = "not-a-guid"
  }
  expect_failures = [var.subscription_id]
}
