# Remote state. Real values are written by scripts/bootstrap-azure.sh.
# Auth: Entra ID (no storage keys). CI sets ARM_USE_OIDC=true; locally `az login` is used.
terraform {
  backend "azurerm" {
    resource_group_name  = "rg-tfstate"
    storage_account_name = "REPLACE_ME"
    container_name       = "tfstate"
    key                  = "prod.tfstate"
    use_azuread_auth     = true
  }
}
