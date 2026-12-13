output "deploy_workflow" {
  description = "The environment's pipeline. Commit it as .github/workflows/deploy-<env>.yml (the foundation does this for the environments it creates)."
  value = templatefile("${path.module}/scaffold/deploy.yml.tftpl", {
    environment              = local.env
    branch                   = var.branch
    config_variable          = local.config_variable
    deploy_on_module_changes = var.deploy_on_module_changes
  })
}

output "deploy_workflow_path" {
  description = "Where deploy_workflow goes in the repository."
  value       = ".github/workflows/deploy-${local.env}.yml"
}

output "config_variable" {
  description = "Repository variable holding this environment's Azure settings, read by the workflows."
  value       = local.config_variable
}

output "identities" {
  description = "Managed identities per kind: client ID and the OIDC subject each trusts."
  value = {
    for kind, subject in local.identities : kind => {
      client_id = azurerm_user_assigned_identity.this[kind].client_id
      subject   = subject
    }
  }
}

output "oidc_subject_prefix" {
  description = "Subject prefix the identities trust. Compare with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub (sub_claim_prefix)."
  value       = local.oidc_subject_prefix
}

output "state_container" {
  description = "This environment's state container."
  value       = azurerm_storage_container.state.name
}

output "local_init_command" {
  description = "terraform init for environments/<env>/azure, for local use (after az login)."
  value       = "terraform init -backend-config=storage_account_name=${var.state_storage_account_name} -backend-config=container_name=${azurerm_storage_container.state.name}"
}
