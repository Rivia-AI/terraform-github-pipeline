# foundation

Run once per client, from [`bootstrap/`](../../bootstrap). It creates what every environment of the client's repository shares:

- **GitHub:**
  - the repository, from [terraform-pipeline-template](https://github.com/Rivia-AI/terraform-pipeline-template) (private by default; **archived**, not deleted, on destroy);
  - vulnerability alerts and team access;
  - the `deploy-branch` ruleset: PR approvals, required `Validate` and `Checkov`, no deletion or force-push, no bypass.
- **Azure**, in the state subscription:
  - `rg-<prefix>-tfstate` and the state storage account (Entra ID only, versioning, soft delete, `CanNotDelete` lock, optional audit logs);
  - container `tfstate-pipeline` for the tfpipeline states, with Storage Blob Data Contributor for the person running it and `pipeline_admins`.
- **Files**, for each starting environment, committed with `[skip ci]` before the ruleset exists and never changed afterwards:
  - `.github/workflows/deploy-<env>.yml`;
  - `environments/<env>/tfpipeline/`: calls [`environment-pipeline`](../environment-pipeline) pinned to `environment_module.commit`;
  - `environments/<env>/azure/`: a starter root module.

Each environment's identities, roles, state container, GitHub environment and approvers are created later, when an admin applies its `tfpipeline` folder.

```hcl
module "foundation" {
  source = "../modules/foundation"

  github_owner      = "contoso"
  github_repository = "contoso-infra"
  create_repository = {
    template_owner      = "Rivia-AI"
    template_repository = "terraform-pipeline-template"
  }

  name_prefix = "contoso"
  location    = "eastus2"

  environments = {
    dev = { subscription_id = "11111111-1111-1111-1111-111111111111", reviewer_teams = ["platform"] }
  }

  environment_module = { commit = "<git rev-parse v1.0.0>", version = "v1.0.0" }
}
```

The azurerm provider must point at the state subscription, and the github provider at the owner.

Every input and output: [Module reference: foundation](../../docs/module-reference.md#foundation). Setup steps: [Client onboarding](../../docs/client-onboarding.md).

## Tests

```bash
terraform init -backend=false && terraform test
```

Mock providers, no cloud access.
