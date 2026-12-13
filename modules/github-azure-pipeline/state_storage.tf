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

resource "azurerm_storage_container" "state" {
  #checkov:skip=CKV2_AZURE_21:Blob audit logging is configured at account level via state_log_analytics_workspace_id
  for_each = var.environments

  name                  = "tfstate-${each.key}"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
}

# For the bootstrap root's own state, if you migrate it off local disk (see bootstrap/README.md).
resource "azurerm_storage_container" "bootstrap" {
  #checkov:skip=CKV2_AZURE_21:Blob audit logging is configured at account level via state_log_analytics_workspace_id
  name                  = "tfstate-bootstrap"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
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
    azurerm_storage_container.state,
    azurerm_storage_container.bootstrap,
    azurerm_role_assignment.this,
  ]
}
