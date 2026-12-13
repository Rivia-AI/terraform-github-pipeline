# Remote state. Storage account and container are supplied at init time:
#   CI:    from the AZURE_ENVIRONMENTS repository variable (written by bootstrap/)
#   Local: see the bootstrap output "local_init_commands"
# Nothing client-specific is committed to the repository.
terraform {
  backend "azurerm" {
    key              = "prod.tfstate"
    use_azuread_auth = true
  }
}
