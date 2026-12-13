# resource-group

Creates an Azure resource group.

```hcl
module "resource_group" {
  source   = "../../modules/resource-group"
  name     = "rg-myapp-dev"
  location = "eastus2"
  tags     = { environment = "dev" }
}
```
