module "pipeline" {
  source = "../modules/github-azure-pipeline"

  github_repository = var.github_repository
  github_owner      = var.github_owner
  create_repository = var.create_repository ? {
    template_owner      = var.repository_template.owner
    template_repository = var.repository_template.repository
    visibility          = var.repository_visibility
  } : null
  branch                           = var.branch
  oidc_subject_format              = var.oidc_subject_format
  oidc_subject_prefix              = var.oidc_subject_prefix
  github_owner_id                  = var.github_owner_id
  name_prefix                      = var.name_prefix
  location                         = var.location
  state_storage_replication_type   = var.state_storage_replication_type
  enable_state_delete_lock         = var.enable_state_delete_lock
  state_log_analytics_workspace_id = var.state_log_analytics_workspace_id
  environments                     = var.environments
  branch_protection                = var.branch_protection
  tags                             = var.tags
}
