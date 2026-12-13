# Unit tests for the bootstrap module. Mock providers: no Azure or GitHub access needed.
# Run: cd modules/github-azure-pipeline && terraform init && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-0000000000aa"
      subscription_id = "00000000-0000-0000-0000-0000000000bb"
    }
  }
}

mock_provider "github" {
  mock_data "github_repository" {
    defaults = {
      full_name = "acme/infra"
      repo_id   = 222
      node_id   = "R_node"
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
  mock_resource "github_repository" {
    override_during = plan
    defaults = {
      repo_id = 555
      node_id = "R_new"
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
  github_repository = "infra"
  name_prefix       = "acme"
  location          = "eastus2"
  environments = {
    dev  = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_users = ["alice"] }
    prod = { subscription_id = "22222222-2222-2222-2222-222222222222", reviewer_teams = ["approvers"] }
  }
}

run "immutable_subjects_by_default" {
  command = plan

  assert {
    condition     = output.oidc_subject_prefix == "repo:acme@111/infra@222"
    error_message = "Default subject prefix must be the immutable format."
  }
  assert {
    condition     = length(azurerm_federated_identity_credential.this) == 6
    error_message = "Expected three identities per environment."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["dev-pr"].subject == "repo:acme@111/infra@222:pull_request"
    error_message = "PR identity must trust pull_request tokens only."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["dev-plan"].subject == "repo:acme@111/infra@222:ref:refs/heads/main"
    error_message = "Plan identity must trust the deploy branch only."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["prod-deploy"].subject == "repo:acme@111/infra@222:environment:prod"
    error_message = "Deploy identity must trust its GitHub environment only."
  }
}

run "name_subject_format" {
  command = plan
  variables {
    oidc_subject_format = "name"
    branch              = "release"
  }

  assert {
    condition     = output.oidc_subject_prefix == "repo:acme/infra"
    error_message = "Name format must be repo:<owner>/<repo>."
  }
  assert {
    condition     = azurerm_federated_identity_credential.this["dev-plan"].subject == "repo:acme/infra:ref:refs/heads/release"
    error_message = "Plan identity must follow var.branch."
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
  assert {
    condition     = length(data.github_organization.owner) == 0
    error_message = "No owner lookup when github_owner_id is given (user-owned repositories)."
  }
}

run "prefix_override_wins" {
  command = plan
  variables {
    oidc_subject_prefix = "repo:custom/claim"
  }

  assert {
    condition     = azurerm_federated_identity_credential.this["dev-deploy"].subject == "repo:custom/claim:environment:dev"
    error_message = "oidc_subject_prefix must override the computed prefix."
  }
}

run "least_privilege_roles" {
  command = plan
  variables {
    environments = {
      dev = {
        subscription_id              = "11111111-1111-1111-1111-111111111111"
        reviewer_users               = ["alice"]
        deploy_role_definition_names = ["Contributor", "User Access Administrator"]
        deploy_scope                 = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-app"
      }
    }
  }

  assert {
    condition = toset(keys(azurerm_role_assignment.this)) == toset([
      "dev-pr/Reader", "dev-plan/Reader",
      "dev-deploy/Contributor", "dev-deploy/User Access Administrator",
      "dev-pr/state", "dev-plan/state", "dev-deploy/state",
    ])
    error_message = "Unexpected set of role assignments."
  }
  assert {
    condition     = azurerm_role_assignment.this["dev-pr/state"].role_definition_name == "Storage Blob Data Reader"
    error_message = "The PR identity must only read state."
  }
  assert {
    condition     = azurerm_role_assignment.this["dev-plan/state"].role_definition_name == "Storage Blob Data Contributor"
    error_message = "The plan identity needs write access to state for locking."
  }
  assert {
    condition     = azurerm_role_assignment.this["dev-pr/Reader"].scope == "/subscriptions/11111111-1111-1111-1111-111111111111"
    error_message = "Reader must be on the environment's own subscription."
  }
  assert {
    condition     = azurerm_role_assignment.this["dev-deploy/Contributor"].scope == "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-app"
    error_message = "Deploy roles must use deploy_scope."
  }
}

run "github_settings" {
  command = plan

  assert {
    condition     = output.required_status_checks == ["Validate", "Checkov", "Plan (dev)", "Plan (prod)"]
    error_message = "Required checks must match the job names in pr-plan.yml."
  }
  assert {
    condition     = github_repository_environment.this["prod"].prevent_self_review == true
    error_message = "Self-review must be blocked by default."
  }
  assert {
    condition     = github_repository_environment.this["prod"].reviewers[0].teams == toset([444])
    error_message = "Team reviewers must be resolved to team IDs."
  }
  assert {
    condition     = github_repository_environment.this["dev"].reviewers[0].users == toset([333])
    error_message = "User reviewers must be resolved to user IDs."
  }
  assert {
    condition     = github_repository_environment_deployment_policy.this["dev"].branch_pattern == "main"
    error_message = "Environments must only accept deployments from the deploy branch."
  }
  assert {
    condition     = github_branch_protection.this[0].enforce_admins == true
    error_message = "Branch protection must apply to admins by default."
  }
  assert {
    condition     = length(azurerm_management_lock.state) == 1
    error_message = "State storage must be locked by default."
  }
}

run "no_approval_environment" {
  command = plan
  variables {
    environments = {
      sandbox = { subscription_id = "11111111-1111-1111-1111-111111111111", require_approval = false }
    }
  }

  assert {
    condition     = length(github_repository_environment.this["sandbox"].reviewers) == 0
    error_message = "require_approval = false must not add reviewers."
  }
}

run "rejects_reviewer_team_without_repo_access" {
  command = plan

  override_data {
    target = data.github_team.reviewer["approvers"]
    values = {
      id                    = "444"
      repositories_detailed = [{ repo_id = 999, repo_name = "other", role_name = "write" }]
    }
  }
  expect_failures = [github_repository_environment.this["prod"]]
}

run "rejects_environment_without_reviewers" {
  command = plan
  variables {
    environments = {
      dev = { subscription_id = "11111111-1111-1111-1111-111111111111" }
    }
  }
  expect_failures = [var.environments]
}

run "rejects_too_many_reviewers" {
  command = plan
  variables {
    environments = {
      dev = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_users = ["a", "b", "c", "d"], reviewer_teams = ["e", "f", "g"] }
    }
  }
  expect_failures = [var.environments]
}

run "rejects_bad_subscription_id" {
  command = plan
  variables {
    environments = {
      dev = { subscription_id = "not-a-guid", reviewer_users = ["alice"] }
    }
  }
  expect_failures = [var.environments]
}

run "rejects_bad_name_prefix" {
  command = plan
  variables {
    name_prefix = "Bad_Prefix"
  }
  expect_failures = [var.name_prefix]
}

# --- Repository created from a template ---

run "creates_repository_from_template" {
  command = plan
  variables {
    github_owner = "acme"
    create_repository = {
      template_owner      = "acme-templates"
      template_repository = "pipeline-template"
    }
  }

  assert {
    condition     = length(data.github_repository.this) == 0
    error_message = "No lookup of an existing repository when the module creates it."
  }
  assert {
    condition     = github_repository.this[0].visibility == "private"
    error_message = "Created repositories must be private by default."
  }
  assert {
    condition     = github_repository.this[0].archive_on_destroy == true
    error_message = "Destroy must archive the repository, never delete it."
  }
  assert {
    condition     = github_repository.this[0].template[0].owner == "acme-templates" && github_repository.this[0].template[0].repository == "pipeline-template"
    error_message = "The repository must be created from the given template."
  }
  assert {
    condition     = output.oidc_subject_prefix == "repo:acme@111/infra@555"
    error_message = "The OIDC subject must use the created repository's ID."
  }
  assert {
    condition     = toset(keys(github_team_repository.reviewer)) == toset(["approvers"]) && github_team_repository.reviewer["approvers"].permission == "pull"
    error_message = "Reviewer teams must get read access to the created repository."
  }
  assert {
    condition     = github_branch_protection.this[0].repository_id == "R_new"
    error_message = "Branch protection must apply to the created repository."
  }
  assert {
    condition     = github_repository_environment.this["prod"].repository == "infra"
    error_message = "Environments must be created in the created repository."
  }
  assert {
    condition     = output.repository == { full_name = "acme/infra", url = "https://github.com/acme/infra", created = true }
    error_message = "Unexpected repository output."
  }
}

run "created_repository_needs_no_prior_team_access" {
  command = plan
  variables {
    github_owner = "acme"
    create_repository = {
      template_owner      = "acme-templates"
      template_repository = "pipeline-template"
    }
  }

  # The team has no access yet: the module grants it, so the access check must not fail.
  override_data {
    target = data.github_team.reviewer["approvers"]
    values = {
      id                    = "444"
      repositories_detailed = []
    }
  }
}

run "existing_repository_grants_no_team_access" {
  command = plan

  assert {
    condition     = length(github_repository.this) == 0 && length(github_team_repository.reviewer) == 0
    error_message = "Nothing may be created or granted on an existing repository."
  }
}

run "create_requires_owner" {
  command = plan
  variables {
    create_repository = {
      template_owner      = "acme-templates"
      template_repository = "pipeline-template"
    }
  }
  expect_failures = [github_repository.this[0]]
}

run "rejects_bad_visibility" {
  command = plan
  variables {
    github_owner = "acme"
    create_repository = {
      template_owner      = "acme-templates"
      template_repository = "pipeline-template"
      visibility          = "secret"
    }
  }
  expect_failures = [var.create_repository]
}

# --- Generated environment files ---

run "generates_environment_files" {
  command = plan
  variables {
    environments = {
      dev = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_users = ["alice"], deploy_on_module_changes = true }
      uat = { subscription_id = "22222222-2222-2222-2222-222222222222", reviewer_teams = ["approvers"] }
    }
  }

  assert {
    condition = toset(keys(github_repository_file.managed)) == toset([
      ".github/workflows/deploy-dev.yml", "environments/dev/tfpipeline/README.md",
      ".github/workflows/deploy-uat.yml", "environments/uat/tfpipeline/README.md",
    ])
    error_message = "Each environment needs its own pipeline and tfpipeline README."
  }
  assert {
    condition     = length(github_repository_file.scaffold) == 16 && contains(keys(github_repository_file.scaffold), "environments/uat/azure/main.tf")
    error_message = "Each environment needs its azure/ folder (8 files)."
  }
  assert {
    condition     = strcontains(github_repository_file.managed[".github/workflows/deploy-dev.yml"].content, "\"modules/**\"")
    error_message = "deploy_on_module_changes = true must trigger the pipeline on modules/."
  }
  assert {
    condition     = !strcontains(github_repository_file.managed[".github/workflows/deploy-uat.yml"].content, "modules/**")
    error_message = "By default only the environment's own folder triggers its pipeline."
  }
  assert {
    condition     = strcontains(github_repository_file.managed[".github/workflows/deploy-uat.yml"].content, "group: terraform-uat") && strcontains(github_repository_file.managed[".github/workflows/deploy-uat.yml"].content, "environment: uat")
    error_message = "The pipeline must target its own environment."
  }
  assert {
    condition     = strcontains(github_repository_file.scaffold["environments/uat/azure/backend.tf"].content, "key              = \"uat.tfstate\"")
    error_message = "Each environment needs its own state key."
  }
  assert {
    condition     = strcontains(github_repository_file.scaffold["environments/uat/azure/main.tf"].content, "environment = \"uat\"") && strcontains(github_repository_file.scaffold["environments/uat/azure/main.tf"].content, "\"rg-$${local.name_prefix}\"")
    error_message = "main.tf must name the environment and keep its Terraform expressions."
  }
  assert {
    condition     = strcontains(github_repository_file.managed[".github/workflows/deploy-dev.yml"].commit_message, "[skip ci]")
    error_message = "Generated commits must not start pipeline runs."
  }
  assert {
    condition     = length(time_sleep.template_copy) == 0
    error_message = "No wait when the repository already exists."
  }
}

run "no_files_when_disabled" {
  command = plan
  variables {
    generate_environment_files = false
  }

  assert {
    condition     = length(github_repository_file.managed) == 0 && length(github_repository_file.scaffold) == 0
    error_message = "generate_environment_files = false must not commit anything."
  }
}
