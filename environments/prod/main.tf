locals {
  environment = "prod"
  name_prefix = "${var.project}-${local.environment}"

  tags = merge(
    {
      environment = local.environment
      project     = var.project
      managed_by  = "terraform"
    },
    var.tags,
  )
}

module "resource_group" {
  source = "../../modules/resource-group"

  name     = "rg-${local.name_prefix}"
  location = var.location
  tags     = local.tags
}
