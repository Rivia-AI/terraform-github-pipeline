resource "azurerm_user_assigned_identity" "this" {
  for_each = local.identities

  name                = "id-${var.name_prefix}-${each.key}"
  resource_group_name = azurerm_resource_group.state.name
  location            = azurerm_resource_group.state.location
  tags                = merge(local.tags, { environment = each.value.env, role = each.value.kind })
}

# GitHub OIDC trust: each identity accepts tokens for exactly one subject.
resource "azurerm_federated_identity_credential" "this" {
  for_each = local.identities

  name                      = "github-${each.value.kind}"
  user_assigned_identity_id = azurerm_user_assigned_identity.this[each.key].id
  audience                  = [local.oidc_audience]
  issuer                    = local.oidc_issuer
  subject                   = each.value.subject
}

resource "azurerm_role_assignment" "this" {
  for_each = local.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
  description          = "GitHub Actions (${local.repo_full_name}) ${each.value.identity}"
}
