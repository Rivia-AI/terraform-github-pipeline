# Azure: run as a user with Owner (or Contributor + User Access Administrator) on the state
# subscription and every environment subscription. Auth via `az login`.
provider "azurerm" {
  subscription_id = var.state_subscription_id

  # Only what the bootstrap itself creates in the state subscription.
  resource_providers_to_register = ["Microsoft.Storage", "Microsoft.ManagedIdentity"]

  features {
    storage {
      # The state account disables shared keys; nothing here needs storage data-plane calls.
      data_plane_available = false
    }
  }
}

# GitHub: token with admin rights on the repository, e.g. export GITHUB_TOKEN="$(gh auth token)".
provider "github" {
  owner = var.github_owner
}
