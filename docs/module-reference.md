# Module reference

| Module | Applied from | Creates |
|---|---|---|
| [`foundation`](#foundation) | `bootstrap/` in this repository, once per client | the client's repository, shared state storage, the deploy-branch ruleset, the first environments' files |
| [`environment-pipeline`](#environment-pipeline) | `environments/<env>/tfpipeline/` in the client's repository, once per environment | that environment's identities, roles, state container, GitHub environment, settings variable and required check |

## foundation

### Providers (`bootstrap/providers.tf`)

| Provider | Configuration | Credentials |
|---|---|---|
| `hashicorp/azurerm ~> 5.0` | `subscription_id = var.state_subscription_id`; registers `Microsoft.Storage` and `Microsoft.ManagedIdentity`; `features.storage.data_plane_available = false` | `az login`, with Owner, or Contributor + User Access Administrator, on the state subscription |
| `integrations/github ~> 6.0` | `owner = var.github_owner` | `GITHUB_TOKEN` that can create repositories in the org and read the template |
| `hashicorp/time ~> 0.13` | — | — |

### Inputs

The `bootstrap/` root passes most inputs through. Where the names differ, both are shown.

#### Repository

| Name | Type | Default | Description |
|---|---|---|---|
| `github_owner` | string | required | Organisation (or user) that owns the repository. Also the github provider's owner. |
| `github_repository` | string | required | Repository name, without the owner. |
| `create_repository` | object | `null` | *(module)* `{ template_owner, template_repository, visibility = "private", description }`. Creates the repository from the template; on destroy it is **archived**, not deleted. `null`: the repository must exist and contain the template's files. |
| `create_repository` / `repository_template` / `repository_visibility` | bool / object / string | `true` / `Rivia-AI/terraform-pipeline-template` / `"private"` | *(bootstrap)* Build the module's `create_repository` object. `repository_visibility`: `private`, `internal` or `public`. |
| `team_access` | map(string) | `{}` | Team slug → permission (`pull`, `triage`, `push`, `maintain`, `admin`). Reviewer teams need at least `pull`. |
| `branch` | string | `"main"` | The deploy branch: protected by the ruleset. |
| `ruleset` | object | `{}` | See below. |

`ruleset`:

| Attribute | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Manage the `deploy-branch` ruleset. Needs a public repository or a paid GitHub plan. |
| `required_approving_review_count` | number | `1` | PR approvals needed to merge. |
| `extra_status_checks` | list(string) | `[]` | Required checks in addition to `Validate` and `Checkov`. Each environment adds `Plan (<env>)` in its own ruleset. |
| `require_signed_commits` | bool | `false` | Require signed commits. |

The ruleset also blocks deleting and force-pushing the branch, requires conversations to be resolved, dismisses stale approvals, and requires the branch to be up to date. It has no bypass actors: admins follow it too.

#### Azure state storage

| Name | Type | Default | Description |
|---|---|---|---|
| `state_subscription_id` | string | required | *(bootstrap)* Subscription for the state storage and every environment's identities. |
| `name_prefix` | string | required | 2-10 lowercase alphanumerics. Used in resource names. |
| `location` | string | required | Region for the state storage and identities. |
| `state_resource_group_name` | string | `rg-<name_prefix>-tfstate` | *(module)* |
| `state_storage_account_name` | string | `st<name_prefix>tf<hash>` | *(module)* Globally unique, 3-24 lowercase alphanumerics. The default hashes the subscription and repository. |
| `state_storage_replication_type` | string | `"ZRS"` | `LRS`, `ZRS`, `GRS`, `GZRS`… Use LRS/GRS in regions without zones. |
| `state_soft_delete_retention_days` | number | `30` | *(module)* Retention for deleted blobs and containers. |
| `state_log_analytics_workspace_id` | string | `null` | Log Analytics workspace for blob read/write/delete audit logs. |
| `enable_state_delete_lock` | bool | `true` | `CanNotDelete` lock on the state account. It's removed first on destroy. Turn it off to remove an environment (its container). |
| `pipeline_admins` | list(string) | `[]` | Entra ID object IDs that apply the tfpipeline folders: Storage Blob Data Contributor on `tfstate-pipeline`. The person running the foundation is always included. |
| `tags` | map(string) | `{}` | Added to every Azure resource, together with `managed_by`, `purpose` and `repository`. |

#### The first environments

| Name | Type | Default | Description |
|---|---|---|---|
| `environments` | map(object) | `{}` | The environments the repository starts with, keyed by name (1-20 characters: lowercase letters, digits, `-`). Attributes: as the [`environment-pipeline` inputs](#environment-pipeline) of the same names (`subscription_id`, `deploy_role_definition_names`, `deploy_scope`, `require_approval`, `reviewer_users`, `reviewer_teams`, `prevent_self_review`, `wait_timer_minutes`, `deploy_on_module_changes`). Used only to write the files: later changes don't change them. |
| `environment_module` | object | required | `{ commit, version, repository = "git::https://github.com/Rivia-AI/terraform-github-pipeline.git" }`. The `environment-pipeline` release each tfpipeline calls: `commit` must be a full 40-character hash (`git rev-parse <tag>`); `version` is written next to it as a comment. |
| `project` | string | `name_prefix` | *(module)* Written to each `azure/terraform.tfvars`, used in resource names. |

### Outputs

| Name | Description |
|---|---|
| `repository` | `{ full_name, url, created }` |
| `state_resource_group_name` | Resource group with the state storage and every environment's identities. |
| `state_storage_account_name` | State storage account. |
| `environments` | *(module)* Map env → its tfpipeline folder. |
| `next_steps` | The tfpipeline folders to apply next. |

### Resources created

**9 + 14 × N** for N starting environments (23 for one), plus one per team in `team_access` and per extra `pipeline_admins` entry.

| Resource | Count | Name |
|---|---|---|
| `github_repository` | 0-1 | `<github_repository>` (from the template) |
| `github_repository_vulnerability_alerts` | 0-1 | |
| `time_sleep` | 0-1 | 20 s for GitHub to fill the new repository |
| `github_team_repository` | per team | |
| `github_repository_ruleset` | 0-1 | `deploy-branch` |
| `github_repository_file` | 14 per environment | see below |
| `azurerm_resource_group` | 1 | `rg-<prefix>-tfstate` |
| `azurerm_storage_account` | 1 | `st<prefix>tf<hash>` |
| `azurerm_storage_container` | 1 | `tfstate-pipeline` |
| `azurerm_role_assignment` | 1 + `pipeline_admins` | Storage Blob Data Contributor on `tfstate-pipeline` |
| `azurerm_management_lock` | 0-1 | `<account>-nodelete` |
| `azurerm_monitor_diagnostic_setting` | 0-1 | `state-blob-audit` |

Files per environment, committed with `[skip ci]` before the ruleset exists, and never changed by the foundation afterwards:

| File | Content |
|---|---|
| `.github/workflows/deploy-<env>.yml` | the environment's pipeline (same template as `environment-pipeline`'s `deploy_workflow` output) |
| `environments/<env>/tfpipeline/main.tf` | the `environment-pipeline` call, pinned to `environment_module.commit`, with the environment's settings and outputs |
| `environments/<env>/tfpipeline/backend.tf` | state in `tfstate-pipeline`, key `pipeline-<env>.tfstate` |
| `environments/<env>/tfpipeline/providers.tf`, `versions.tf` | azurerm (state subscription) and github (owner) |
| `environments/<env>/tfpipeline/README.md` | how to apply and change it |
| `environments/<env>/azure/*` (8 files) | a starter: a resource group from `modules/resource-group`, partial backend with key `<env>.tfstate`, provider lock file |

## environment-pipeline

Called from `environments/<env>/tfpipeline/main.tf`:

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

### Providers

Configured in the tfpipeline folder (`providers.tf`), not in the module:

| Provider | Configuration | Credentials |
|---|---|---|
| `hashicorp/azurerm ~> 5.0` | `subscription_id` = the state subscription; registers `Microsoft.ManagedIdentity`; `features.storage.data_plane_available = false` | `az login`, with Owner, or Contributor + User Access Administrator, on the state subscription and the environment's subscription |
| `integrations/github ~> 6.0` | `owner` | `GITHUB_TOKEN` with admin on the repository |

Role assignments in the environment's subscription are created by the same azurerm provider: the scope decides the subscription.

### Inputs

| Name | Type | Default | Description |
|---|---|---|---|
| `environment` | string | required | Any name (1-20 characters: lowercase letters, digits, `-`). Must match its folder under `environments/`. |
| `subscription_id` | string | required | The subscription this environment deploys into. |
| `github_repository` | string | required | Repository name, without the owner (the provider's owner). |
| `branch` | string | `"main"` | The environment only accepts deployments from it. |
| `oidc_subject_format` | string | `"immutable"` | `immutable`: `repo:<owner>@<owner_id>/<repo>@<repo_id>`, GitHub's default for new repositories. `name`: `repo:<owner>/<repo>`, for older repositories. |
| `oidc_subject_prefix` | string | `null` | Full prefix override, e.g. for orgs with a custom subject template. |
| `github_owner_id` | number | `null` | Numeric owner ID for the immutable format. By default it's looked up as an organisation. Set it for user-owned repositories. |
| `name_prefix` | string | required | The foundation's `name_prefix`: identity names are `id-<name_prefix>-<env>-<kind>`. |
| `state_resource_group_name` | string | required | The foundation's resource group: holds the storage account and the identities. |
| `state_storage_account_name` | string | required | The foundation's storage account: the environment's container is created in it. |
| `deploy_role_definition_names` | list(string) | `["Contributor"]` | Roles for the deploy identity. Add `Role Based Access Control Administrator` if the environment's Terraform creates role assignments. |
| `deploy_scope` | string | the subscription | Scope of the deploy roles, e.g. a resource group ID. |
| `require_approval` | bool | `true` | Require a reviewer before apply/destroy. If `true`, at least one reviewer is required. |
| `reviewer_users` | list(string) | `[]` | GitHub logins of approvers. |
| `reviewer_teams` | list(string) | `[]` | Team slugs in the owner org. Users and teams together: at most 6. Each team needs at least read access to the repository (the foundation's `team_access`), or the plan fails. |
| `prevent_self_review` | bool | `true` | The person who triggered a run can't approve it. |
| `wait_timer_minutes` | number | `0` | Delay before a deployment can proceed. |
| `deploy_on_module_changes` | bool | `false` | Also run the environment's pipeline when `modules/` changes. Changes the `deploy_workflow` output: regenerate the pipeline file after changing it. |
| `required_check` | bool | `true` | Require `Plan (<env>)` before merging, with the `plan-<env>` ruleset. Needs a public repository or a paid GitHub plan. |
| `tags` | map(string) | `{}` | Added to the Azure resources, together with `managed_by`, `purpose`, `repository` and `environment`. |

### Outputs

| Name | Description |
|---|---|
| `deploy_workflow` | The environment's pipeline file. `terraform output -raw deploy_workflow > ../../../.github/workflows/deploy-<env>.yml` |
| `deploy_workflow_path` | `.github/workflows/deploy-<env>.yml` |
| `config_variable` | `AZURE_ENV_<ENV>` |
| `identities` | Map `pr`/`plan`/`deploy` → `{ client_id, subject }` |
| `oidc_subject_prefix` | The prefix the identities trust. It must equal `gh api repos/<o>/<r>/actions/oidc/customization/sub --jq .sub_claim_prefix`. |
| `state_container` | `tfstate-<env>` |
| `local_init_command` | `terraform init …` for `environments/<env>/azure`, for local use. |

The generated `tfpipeline/main.tf` re-exports `deploy_workflow`, `oidc_subject_prefix` and `local_init_command`.

### Resources created

**17** per environment, plus one role assignment per extra deploy role.

| Resource | Count | Name |
|---|---|---|
| `azurerm_storage_container` | 1 | `tfstate-<env>` |
| `azurerm_user_assigned_identity` | 3 | `id-<prefix>-<env>-{pr,plan,deploy}` |
| `azurerm_federated_identity_credential` | 3 | `github-{pr,plan,deploy}` |
| `azurerm_role_assignment` | 6+ | see [Architecture: identity model](architecture.md#azure-identity-model) |
| `github_actions_variable` | 1 | `AZURE_ENV_<ENV>` |
| `github_repository_environment` | 1 | `<env>` |
| `github_repository_environment_deployment_policy` | 1 | branch `main` |
| `github_repository_ruleset` | 0-1 | `plan-<env>` |

## Versioning

Client repositories call `environment-pipeline` at a commit, never at a branch or tag: a tag can be moved, and Checkov's `CKV_TF_1` fails anything but a commit hash (seen in testing). The release tag is kept next to it as a comment:

```hcl
source = "git::https://github.com/Rivia-AI/terraform-github-pipeline.git//modules/environment-pipeline?ref=<commit>" # v1.0.0
```

To release:
1. Merge to `main`, then tag: `git tag v1.1.0 && git push origin v1.1.0`.
2. New clients: pass `git rev-parse v1.1.0` as `environment_module.commit`.
3. Existing clients upgrade by changing the commit and comment in each `tfpipeline/main.tf` in a PR, running `terraform init -upgrade` and `terraform plan`, applying from the PR branch, then merging.

Breaking changes to `environment-pipeline` inputs need a major version and upgrade notes, since every client's tfpipeline folders call it.
