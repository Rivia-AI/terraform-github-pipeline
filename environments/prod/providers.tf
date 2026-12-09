# Credentials come from ARM_* environment variables.
# CI: ARM_USE_OIDC=true + ARM_CLIENT_ID / ARM_TENANT_ID / ARM_SUBSCRIPTION_ID (GitHub OIDC).
# Local: `az login` and export ARM_SUBSCRIPTION_ID.
provider "azurerm" {
  features {}
}
