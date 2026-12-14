# Credentials come from ARM_* environment variables.
# CI: ARM_USE_OIDC=true + ARM_CLIENT_ID / ARM_TENANT_ID / ARM_SUBSCRIPTION_ID from the AZURE_ENV_<ENV> repository variable (GitHub OIDC).
# Local: `az login` and export ARM_SUBSCRIPTION_ID.
#
# azurerm v5 registers no resource providers by default; plans run with Reader, which cannot register them.
# When you add resources that need a provider not yet registered in the subscription, register it once
# (az provider register -n Microsoft.X), or list it in resource_providers_to_register (needs the deploy identity).
provider "azurerm" {
  features {}
}
