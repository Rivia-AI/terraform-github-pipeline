output "state_storage_account_name" {
  description = "Storage account holding Terraform state."
  value       = module.pipeline.state_storage_account_name
}

output "identities" {
  description = "Managed identities and the OIDC subject each trusts."
  value       = module.pipeline.identities
}

output "azure_environments" {
  description = "Per-environment settings written to the AZURE_ENVIRONMENTS repository variable."
  value       = module.pipeline.azure_environments
}

output "local_init_commands" {
  description = "terraform init command per environment for local use."
  value       = module.pipeline.local_init_commands
}

output "required_status_checks" {
  description = "Status checks required on the deploy branch."
  value       = module.pipeline.required_status_checks
}
