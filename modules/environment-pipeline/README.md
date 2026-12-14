# environment-pipeline

One environment's pipeline. It's called from `environments/<env>/tfpipeline/main.tf` in a client's repository, pinned to a commit of this repository, and applied by an admin, never by the pipeline.

It creates:
- **Azure:**
  - container `tfstate-<env>` in the foundation's state storage account;
  - three managed identities, `id-<prefix>-<env>-{pr,plan,deploy}`, each trusting one GitHub OIDC subject (pull requests, the deploy branch, the environment);
  - their roles: Reader on the environment's subscription for `pr` and `plan`, `deploy_role_definition_names` at `deploy_scope` for `deploy`, and access to the state container (read-only for `pr`).
- **GitHub:**
  - the environment: reviewers, `prevent_self_review`, wait timer, deployments only from the deploy branch;
  - repository variable `AZURE_ENV_<ENV>`: the tenant, subscription, client IDs and state location the workflows read;
  - ruleset `plan-<env>`, requiring `Plan (<env>)` before merging.

It also outputs the environment's pipeline file (`deploy_workflow`), for environments added after the foundation.

```hcl
module "pipeline" {
  source = "git::https://github.com/Rivia-AI/terraform-github-pipeline.git//modules/environment-pipeline?ref=<commit>" # v1.0.0

  environment     = "dev"
  subscription_id = "11111111-1111-1111-1111-111111111111"

  github_repository = "contoso-infra"

  name_prefix                = "contoso"
  state_resource_group_name  = "rg-contoso-tfstate"
  state_storage_account_name = "stcontosotf1a2b3c4d"

  reviewer_teams = ["platform"]
}
```

The caller configures the providers: azurerm on the **state** subscription (the role assignments in the environment's subscription use full scopes), and github with the repository's owner and an admin token. The foundation generates this folder for the first environments.

Every input and output: [Module reference: environment-pipeline](../../docs/module-reference.md#environment-pipeline). Day-to-day use: the template's [operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md).

## Tests

```bash
terraform init -backend=false && terraform test
```

Mock providers, no cloud access.
