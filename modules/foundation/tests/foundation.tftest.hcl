# Unit tests for the foundation module. Mock providers: no Azure or GitHub access needed.
# Run: cd modules/foundation && terraform init && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-0000000000aa"
      subscription_id = "00000000-0000-0000-0000-0000000000bb"
      object_id       = "00000000-0000-0000-0000-0000000000cc"
    }
  }
  mock_resource "azurerm_storage_account" {
    override_during = plan
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg-acme-tfstate/providers/Microsoft.Storage/storageAccounts/stacmetf12345678"
    }
  }
  mock_resource "azurerm_storage_container" {
    override_during = plan
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg-acme-tfstate/providers/Microsoft.Storage/storageAccounts/stacmetf12345678/blobServices/default/containers/tfstate-pipeline"
    }
  }
}

mock_provider "github" {
  mock_resource "github_repository" {
    override_during = plan
    defaults = {
      node_id = "R_new"
    }
  }
}

variables {
  github_owner      = "acme"
  github_repository = "infra"
  name_prefix       = "acme"
  location          = "eastus2"
  create_repository = {
    template_owner      = "acme-templates"
    template_repository = "pipeline-template"
  }
  environments = {
    dev = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_users = ["alice"], deploy_on_module_changes = true }
  }
  environment_module = {
    commit  = "0123456789abcdef0123456789abcdef01234567"
    version = "v1.2.3"
  }
}

run "creates_repository_from_template" {
  command = plan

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
    condition     = length(time_sleep.template_copy) == 1
    error_message = "Must wait for GitHub to fill the new repository before committing to it."
  }
  assert {
    condition     = output.repository == { full_name = "acme/infra", url = "https://github.com/acme/infra", created = true }
    error_message = "Unexpected repository output."
  }
}

run "existing_repository" {
  command = plan
  variables {
    create_repository = null
  }

  assert {
    condition     = length(github_repository.this) == 0 && length(time_sleep.template_copy) == 0 && length(data.github_repository.this) == 1
    error_message = "An existing repository must be used as is."
  }
}

run "shared_state_storage" {
  command = plan
  variables {
    pipeline_admins = ["00000000-0000-0000-0000-0000000000dd"]
  }

  assert {
    condition     = azurerm_resource_group.state.name == "rg-acme-tfstate"
    error_message = "Default resource group name must be rg-<name_prefix>-tfstate."
  }
  assert {
    condition     = azurerm_storage_account.state.shared_access_key_enabled == false && azurerm_storage_account.state.min_tls_version == "TLS1_2"
    error_message = "State storage must use Entra ID auth only, with TLS 1.2."
  }
  assert {
    condition     = azurerm_storage_container.pipeline.name == "tfstate-pipeline"
    error_message = "The tfpipeline states need their container."
  }
  assert {
    condition     = toset(keys(azurerm_role_assignment.pipeline_admin)) == toset(["00000000-0000-0000-0000-0000000000cc", "00000000-0000-0000-0000-0000000000dd"])
    error_message = "The runner and the pipeline_admins must be able to use the tfpipeline state."
  }
  assert {
    condition     = length(azurerm_management_lock.state) == 1
    error_message = "State storage must be locked by default."
  }
}

run "deploy_branch_ruleset" {
  command = plan

  assert {
    condition     = toset([for c in github_repository_ruleset.branch[0].rules[0].required_status_checks[0].required_check : c.context]) == toset(["Validate", "Checkov"])
    error_message = "Every PR must pass Validate and Checkov (each environment adds its Plan check)."
  }
  assert {
    condition     = github_repository_ruleset.branch[0].rules[0].pull_request[0].required_approving_review_count == 1
    error_message = "One approval by default."
  }
  assert {
    condition     = github_repository_ruleset.branch[0].rules[0].deletion && github_repository_ruleset.branch[0].rules[0].non_fast_forward
    error_message = "The deploy branch must not be deleted or force-pushed."
  }
  assert {
    condition     = length(github_repository_ruleset.branch[0].bypass_actors) == 0
    error_message = "No one may bypass the deploy-branch rules, admins included."
  }
}

run "first_environment_files" {
  command = plan
  variables {
    environments = {
      dev = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_users = ["alice"], deploy_on_module_changes = true }
      uat = { subscription_id = "22222222-2222-2222-2222-222222222222", reviewer_teams = ["approvers"], deploy_scope = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-app" }
    }
  }

  assert {
    condition     = length(github_repository_file.environment) == 28
    error_message = "Each environment needs 14 files: its pipeline, 5 tfpipeline files and 8 azure files."
  }
  assert {
    condition = alltrue([for f in [
      ".github/workflows/deploy-uat.yml",
      "environments/uat/tfpipeline/main.tf", "environments/uat/tfpipeline/backend.tf",
      "environments/uat/tfpipeline/providers.tf", "environments/uat/tfpipeline/versions.tf", "environments/uat/tfpipeline/README.md",
      "environments/uat/azure/main.tf", "environments/uat/azure/backend.tf", "environments/uat/azure/.terraform.lock.hcl",
    ] : contains(keys(github_repository_file.environment), f)])
    error_message = "Missing environment files."
  }
  assert {
    condition     = strcontains(github_repository_file.environment["environments/uat/tfpipeline/main.tf"].content, "source = \"git::https://github.com/Rivia-AI/terraform-github-pipeline.git//modules/environment-pipeline?ref=0123456789abcdef0123456789abcdef01234567\" # v1.2.3")
    error_message = "tfpipeline must call the pinned environment-pipeline module."
  }
  assert {
    condition = alltrue([for s in [
      "environment     = \"uat\"",
      "subscription_id = \"22222222-2222-2222-2222-222222222222\"",
      "reviewer_teams      = [\"approvers\"]",
      "deploy_scope                 = \"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-app\"",
      "deploy_on_module_changes = false",
      "state_resource_group_name  = \"rg-acme-tfstate\"",
    ] : strcontains(github_repository_file.environment["environments/uat/tfpipeline/main.tf"].content, s)])
    error_message = "tfpipeline/main.tf must carry the environment's settings."
  }
  assert {
    condition     = !strcontains(github_repository_file.environment["environments/dev/tfpipeline/main.tf"].content, "deploy_scope")
    error_message = "deploy_scope must be left out when not set."
  }
  assert {
    condition     = strcontains(github_repository_file.environment["environments/uat/tfpipeline/backend.tf"].content, "key                  = \"pipeline-uat.tfstate\"")
    error_message = "Each tfpipeline needs its own state key."
  }
  assert {
    condition     = strcontains(github_repository_file.environment[".github/workflows/deploy-dev.yml"].content, "config_variable: AZURE_ENV_DEV") && strcontains(github_repository_file.environment[".github/workflows/deploy-dev.yml"].content, "\"modules/**\"")
    error_message = "The pipeline must use the environment's settings variable and trigger."
  }
  assert {
    condition     = strcontains(github_repository_file.environment["environments/uat/azure/backend.tf"].content, "key              = \"uat.tfstate\"")
    error_message = "Each environment's Terraform needs its own state key."
  }
  assert {
    condition     = strcontains(github_repository_file.environment["environments/uat/azure/main.tf"].content, "\"rg-$${local.name_prefix}\"")
    error_message = "The azure starter must keep its Terraform expressions."
  }
  assert {
    condition     = alltrue([for f in values(github_repository_file.environment) : strcontains(f.commit_message, "[skip ci]")])
    error_message = "Generated commits must not start pipeline runs."
  }
}

run "no_environments" {
  command = plan
  variables {
    environments = {}
  }

  assert {
    condition     = length(github_repository_file.environment) == 0
    error_message = "No environments, no files."
  }
}

run "rejects_bad_visibility" {
  command = plan
  variables {
    create_repository = {
      template_owner      = "acme-templates"
      template_repository = "pipeline-template"
      visibility          = "secret"
    }
  }
  expect_failures = [var.create_repository]
}

run "rejects_bad_name_prefix" {
  command = plan
  variables {
    name_prefix = "Bad_Prefix"
  }
  expect_failures = [var.name_prefix]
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

run "rejects_module_tag_instead_of_commit" {
  command = plan
  variables {
    environment_module = {
      commit  = "v1.2.3"
      version = "v1.2.3"
    }
  }
  expect_failures = [var.environment_module]
}
