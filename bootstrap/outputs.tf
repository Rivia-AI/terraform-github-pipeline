output "repository" {
  description = "The pipeline's repository."
  value       = module.foundation.repository
}

output "state_resource_group_name" {
  description = "Resource group holding the state storage and every environment's identities."
  value       = module.foundation.state_resource_group_name
}

output "state_storage_account_name" {
  description = "Storage account holding Terraform state."
  value       = module.foundation.state_storage_account_name
}

output "next_steps" {
  description = "What to do after the foundation."
  value       = module.foundation.next_steps
}
