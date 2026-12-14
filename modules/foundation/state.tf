locals {
  state_resource_group_name = coalesce(var.state_resource_group_name, "rg-${var.name_prefix}-tfstate")
  state_storage_account_name = coalesce(
    var.state_storage_account_name,
    "st${var.name_prefix}tf${substr(sha1("${data.azurerm_client_config.current.subscription_id}/${local.repo_full_name}"), 0, 8)}",
  )
}

resource "azurerm_resource_group" "state" {
  name     = local.state_resource_group_name
  location = var.location
  tags     = local.tags
}

# Terraform state for every environment. Entra ID auth only (no account keys), versioned, soft-delete.
# Public endpoint is required for GitHub-hosted runners; access is controlled by Entra ID + RBAC.
resource "azurerm_storage_account" "state" {
  #checkov:skip=CKV_AZURE_59:GitHub-hosted runners need the public endpoint; access requires Entra ID auth (shared keys disabled)
  #checkov:skip=CKV2_AZURE_33:No private endpoint: GitHub-hosted runners reach state over the public endpoint
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed keys with infrastructure encryption are sufficient for Terraform state
  #checkov:skip=CKV_AZURE_33:Queue service is not used
  #checkov:skip=CKV2_AZURE_41:Shared keys are disabled, so SAS tokens cannot be issued
  #checkov:skip=CKV_AZURE_206:Replication is configurable (state_storage_replication_type, default ZRS)
  name                              = local.state_storage_account_name
  resource_group_name               = azurerm_resource_group.state.name
  location                          = azurerm_resource_group.state.location
  account_kind                      = "StorageV2"
  account_tier                      = "Standard"
  account_replication_type          = var.state_storage_replication_type
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  infrastructure_encryption_enabled = true
  local_user_enabled                = false
  public_network_access             = "Enabled"

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = var.state_soft_delete_retention_days
    }

    container_delete_retention_policy {
      days = var.state_soft_delete_retention_days
    }
  }

  tags = local.tags
}

# State of each environments/<env>/tfpipeline (key pipeline-<env>.tfstate), and of the foundation itself if it is
# migrated off local disk. Each environment's own container (tfstate-<env>) is created by its tfpipeline.
resource "azurerm_storage_container" "pipeline" {
  #checkov:skip=CKV2_AZURE_21:Blob audit logging is configured at account level via state_log_analytics_workspace_id
  name                  = "tfstate-pipeline"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
}

# The admins who apply environments/<env>/tfpipeline need to read and write that state.
resource "azurerm_role_assignment" "pipeline_admin" {
  for_each = toset(concat([data.azurerm_client_config.current.object_id], var.pipeline_admins))

  scope                = azurerm_storage_container.pipeline.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = each.key
  description          = "Applies the environments tfpipeline folders of ${local.repo_full_name}"
}

# Audit trail of every read/write/delete of state blobs (optional).
resource "azurerm_monitor_diagnostic_setting" "state_blob" {
  count = var.state_log_analytics_workspace_id == null ? 0 : 1

  name                       = "state-blob-audit"
  target_resource_id         = "${azurerm_storage_account.state.id}/blobServices/default"
  log_analytics_workspace_id = var.state_log_analytics_workspace_id

  enabled_log {
    category = "StorageRead"
  }

  enabled_log {
    category = "StorageWrite"
  }

  enabled_log {
    category = "StorageDelete"
  }
}

resource "azurerm_management_lock" "state" {
  count = var.enable_state_delete_lock ? 1 : 0

  name       = "${azurerm_storage_account.state.name}-nodelete"
  scope      = azurerm_storage_account.state.id
  lock_level = "CanNotDelete"
  notes      = "Terraform state for ${local.repo_full_name}. Managed by Terraform."

  # Destroyed before (created after) everything under the account, so destroy isn't blocked by the lock.
  depends_on = [
    azurerm_storage_container.pipeline,
    azurerm_role_assignment.pipeline_admin,
  ]
}
