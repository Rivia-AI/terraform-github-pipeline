output "repository" {
  description = "Full name and URL of the pipeline's repository."
  value = {
    full_name = local.repo_full_name
    url       = "https://github.com/${local.repo_full_name}"
    created   = local.creates_repo
  }
}

output "state_resource_group_name" {
  description = "Resource group holding state storage and identities."
  value       = azurerm_resource_group.state.name
}

output "state_storage_account_name" {
  description = "Storage account holding Terraform state."
  value       = azurerm_storage_account.state.name
}

output "identities" {
  description = "Managed identities per <env>-<kind>: client ID and the OIDC subject each trusts."
  value = {
    for key, id in local.identities : key => {
      client_id = azurerm_user_assigned_identity.this[key].client_id
      subject   = id.subject
    }
  }
}

output "azure_environments" {
  description = "Value written to the repository variable read by the workflows."
  value       = jsondecode(github_actions_variable.azure_environments.value)
}

output "local_init_commands" {
  description = "terraform init command per environment for local use (after az login)."
  value = {
    for env in keys(var.environments) : env => join(" ", [
      "terraform init",
      "-backend-config=storage_account_name=${azurerm_storage_account.state.name}",
      "-backend-config=container_name=${azurerm_storage_container.state[env].name}",
    ])
  }
}

output "oidc_subject_prefix" {
  description = "Subject prefix the identities trust. Compare with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub (sub_claim_prefix)."
  value       = local.oidc_subject_prefix
}

output "required_status_checks" {
  description = "Status checks required on the deploy branch."
  value       = local.required_status_checks
}
