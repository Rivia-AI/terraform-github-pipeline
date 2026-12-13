# The run-once part: the client's repository (from the template), the shared state storage, the deploy-branch
# ruleset, and the first environments' files. Each environment's pipeline is then set up from its own
# environments/<env>/tfpipeline folder in the client's repository.
module "foundation" {
  source = "../modules/foundation"

  github_owner      = var.github_owner
  github_repository = var.github_repository
  create_repository = var.create_repository ? {
    template_owner      = var.repository_template.owner
    template_repository = var.repository_template.repository
    visibility          = var.repository_visibility
  } : null
  team_access = var.team_access
  branch      = var.branch
  ruleset     = var.ruleset

  name_prefix                      = var.name_prefix
  location                         = var.location
  state_storage_replication_type   = var.state_storage_replication_type
  enable_state_delete_lock         = var.enable_state_delete_lock
  state_log_analytics_workspace_id = var.state_log_analytics_workspace_id
  pipeline_admins                  = var.pipeline_admins
  tags                             = var.tags

  environments              = var.environments
  environment_module_source = var.environment_module_source
}
