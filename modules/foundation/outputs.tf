output "repository" {
  description = "The pipeline's repository."
  value = {
    full_name = local.repo_full_name
    url       = "https://github.com/${local.repo_full_name}"
    created   = local.creates_repo
  }
}

output "state_resource_group_name" {
  description = "Resource group holding the state storage and every environment's identities."
  value       = azurerm_resource_group.state.name
}

output "state_storage_account_name" {
  description = "Storage account holding Terraform state."
  value       = azurerm_storage_account.state.name
}

output "environments" {
  description = "The environments the repository starts with. Apply each one's tfpipeline folder next."
  value       = { for env in keys(var.environments) : env => "environments/${env}/tfpipeline" }
}

output "next_steps" {
  description = "What to do after the foundation."
  value = length(var.environments) == 0 ? "Add an environment (see the operations runbook)." : join("\n", concat(
    ["For each environment, apply its tfpipeline folder from a clone of ${local.repo_full_name}:"],
    [for env in keys(var.environments) : "  cd environments/${env}/tfpipeline && terraform init && terraform apply"],
  ))
}
