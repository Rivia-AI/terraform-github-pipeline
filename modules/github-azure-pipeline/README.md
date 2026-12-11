# github-azure-pipeline

Sets up everything the Terraform GitHub Actions pipeline in this repo needs, for one GitHub repository and any number of environments. Each environment can use its own Azure subscription.

## What it creates

**Azure** (in the provider's subscription, the "state subscription"):
- A resource group holding everything below.
- A storage account for Terraform state:
  - Entra ID auth only (no shared keys), TLS 1.2, infrastructure encryption;
  - versioning, and soft delete for blobs and containers;
  - a `CanNotDelete` lock;
  - optional blob audit logs to Log Analytics.
- One state container per environment, plus `tfstate-bootstrap`.
- Three user-assigned managed identities per environment, each with one GitHub OIDC federated credential:

| Identity | OIDC subject | Roles |
|---|---|---|
| `id-<prefix>-<env>-pr` | `repo:<owner>/<repo>:pull_request` | Reader on the env subscription; Storage Blob Data Reader on the env container |
| `id-<prefix>-<env>-plan` | `repo:<owner>/<repo>:ref:refs/heads/<branch>` | Reader on the env subscription; Storage Blob Data Contributor on the env container |
| `id-<prefix>-<env>-deploy` | `repo:<owner>/<repo>:environment:<env>` | `deploy_role_definition_names` at `deploy_scope` (default Contributor on the subscription); Storage Blob Data Contributor on the env container |

**GitHub** (on an existing repository):
- An `AZURE_ENVIRONMENTS` Actions variable: JSON with, per environment, the tenant, subscription, the three client IDs, and the state account and container.
- An environment per entry, with:
  - required reviewers;
  - `prevent_self_review` and an optional wait timer;
  - deployments allowed only from `branch`.
- Branch protection on `branch`:
  - a PR with approvals is required;
  - the `Validate`, `Checkov` and `Plan (<env>)` checks must pass and the branch must be up to date;
  - conversations must be resolved;
  - force-pushes and deletion are blocked;
  - admins are included.

## Usage

```hcl
provider "azurerm" {
  subscription_id                = "<state subscription>"
  resource_providers_to_register = ["Microsoft.Storage", "Microsoft.ManagedIdentity"]
  features {
    storage {
      data_plane_available = false
    }
  }
}

provider "github" {
  owner = "client-org" # token: GITHUB_TOKEN
}

module "pipeline" {
  source = "../modules/github-azure-pipeline"

  github_repository = "client-infra"
  name_prefix       = "client"
  location          = "eastus2"

  environments = {
    dev  = { subscription_id = "...", reviewer_users = ["alice", "bob"] }
    prod = { subscription_id = "...", reviewer_teams = ["platform-approvers"] }
  }
}
```

See `bootstrap/` for the ready-made root, and the [bootstrap module reference](../../docs/bootstrap-module-reference.md) for every input and output.

## Requirements
- **Azure:** the caller needs Owner, or Contributor + User Access Administrator, on the state subscription and on every environment subscription (or `deploy_scope`).
- **GitHub:** the token needs admin on the repository. Required reviewers and branch protection need a public repo or a paid GitHub plan.
