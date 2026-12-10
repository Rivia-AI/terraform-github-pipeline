# Bootstrap module reference

`modules/github-azure-pipeline` prepares Azure and GitHub for the pipeline. Apply it through the `bootstrap/` root. That root configures the providers and passes through the most common inputs; the inputs only available on the module are noted below.

## Providers

| Provider | Configured in `bootstrap/providers.tf` | Credentials |
|---|---|---|
| `hashicorp/azurerm ~> 5.0` | `subscription_id = var.state_subscription_id`; registers `Microsoft.Storage` and `Microsoft.ManagedIdentity`; `features.storage.data_plane_available = false` | `az login`, with Owner, or Contributor + User Access Administrator, on the state subscription and every environment subscription |
| `integrations/github ~> 6.0` | `owner = var.github_owner` | `GITHUB_TOKEN` with admin on the repository |

Role assignments in environment subscriptions are created by the same azurerm provider: the scope decides the subscription. No provider alias is needed.

## Inputs

### Repository and OIDC

| Name | Type | Default | Description |
|---|---|---|---|
| `github_owner` | string | required | *(bootstrap only)* GitHub organisation or user that owns the repository. |
| `github_repository` | string | required | Repository name, without the owner. The repository must already exist. |
| `branch` | string | `"main"` | The deploy branch. Environments only accept deployments from it, and it gets branch protection. |
| `oidc_subject_format` | string | `"immutable"` | `immutable`: `repo:<owner>@<owner_id>/<repo>@<repo_id>`, GitHub's default for new repositories. `name`: `repo:<owner>/<repo>`, for older repositories. |
| `oidc_subject_prefix` | string | `null` | Full prefix override, e.g. for orgs with a custom subject template. When set, `oidc_subject_format` is ignored. |
| `github_owner_id` | number | `null` | Numeric owner ID for the immutable format. By default it's looked up as an organisation. Set it for user-owned repositories. |

### Azure state and identities

| Name | Type | Default | Description |
|---|---|---|---|
| `state_subscription_id` | string | required | *(bootstrap only)* Subscription for the state storage and identities. |
| `name_prefix` | string | required | 2-10 lowercase alphanumerics. Used in resource names. |
| `location` | string | required | Region for the state storage and identities. |
| `state_resource_group_name` | string | `rg-<name_prefix>-tfstate` | *(module only)* |
| `state_storage_account_name` | string | `st<name_prefix>tf<hash>` | *(module only)* Globally unique, 3-24 lowercase alphanumerics. The default hashes the subscription and repository. |
| `state_storage_replication_type` | string | `"ZRS"` | `LRS`, `ZRS`, `GRS`, `GZRS`… Use LRS/GRS in regions without zones. |
| `state_soft_delete_retention_days` | number | `30` | *(module only)* Retention for deleted blobs and containers. |
| `state_log_analytics_workspace_id` | string | `null` | Log Analytics workspace for blob read/write/delete audit logs. |
| `enable_state_delete_lock` | bool | `true` | `CanNotDelete` lock on the state account. It's removed first on destroy. |
| `tags` | map(string) | `{}` | Added to every Azure resource, together with `managed_by`, `purpose` and `repository`. |

### `environments` (required)

A map keyed by environment name (1-20 characters: lowercase letters, digits, `-`). The keys must match the folders under `environments/` and the names in the workflows.

| Attribute | Type | Default | Description |
|---|---|---|---|
| `subscription_id` | string | required | The subscription this environment deploys into. |
| `deploy_role_definition_names` | list(string) | `["Contributor"]` | Roles for the deploy identity. |
| `deploy_scope` | string | the subscription | Scope of the deploy roles, e.g. a resource group ID. |
| `require_approval` | bool | `true` | Require a reviewer before apply/destroy. If `true`, at least one reviewer is required. |
| `reviewer_users` | list(string) | `[]` | GitHub logins of approvers. |
| `reviewer_teams` | list(string) | `[]` | Team slugs in the owner org. Users and teams together: at most 6. Each team needs at least Read access to the repository, or the plan fails. |
| `prevent_self_review` | bool | `true` | The person who triggered a run can't approve it. |
| `wait_timer_minutes` | number | `0` | Delay before the deployment can proceed. |

### `branch_protection`

| Attribute | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | Manage branch protection. Needs a public repository or a paid GitHub plan. |
| `required_approving_review_count` | number | `1` | PR approvals needed to merge. |
| `enforce_admins` | bool | `true` | Apply the rules to admins too. |
| `extra_status_checks` | list(string) | `[]` | Required checks in addition to `Validate`, `Checkov` and `Plan (<env>)`. |
| `require_signed_commits` | bool | `false` | Require signed commits. |

### Other

| Name | Type | Default | Description |
|---|---|---|---|
| `github_variable_name` | string | `"AZURE_ENVIRONMENTS"` | *(module only)* Variable read by the workflows. If you change it, change the workflows too. |

## Outputs

| Name | Description |
|---|---|
| `state_resource_group_name` | *(module only)* Resource group with the state storage and identities. |
| `state_storage_account_name` | State storage account. |
| `identities` | Map `<env>-<pr\|plan\|deploy>` → `{ client_id, subject }`. |
| `azure_environments` | The JSON written to the `AZURE_ENVIRONMENTS` variable, decoded. |
| `local_init_commands` | Map env → `terraform init …` command for local use. |
| `oidc_subject_prefix` | The prefix the identities trust. It must equal `gh api repos/<o>/<r>/actions/oidc/customization/sub --jq .sub_claim_prefix`. |
| `required_status_checks` | Checks required on the deploy branch. |

## Resources created

For **N** environments: **15 × N + 6** resources (36 for dev + prod).

| Resource | Count | Name |
|---|---|---|
| `azurerm_resource_group` | 1 | `rg-<prefix>-tfstate` |
| `azurerm_storage_account` | 1 | `st<prefix>tf<hash>` |
| `azurerm_storage_container` | N + 1 | `tfstate-<env>`, `tfstate-bootstrap` |
| `azurerm_management_lock` | 0-1 | `<account>-nodelete` |
| `azurerm_monitor_diagnostic_setting` | 0-1 | `state-blob-audit` |
| `azurerm_user_assigned_identity` | 3N | `id-<prefix>-<env>-{pr,plan,deploy}` |
| `azurerm_federated_identity_credential` | 3N | `github-{pr,plan,deploy}` |
| `azurerm_role_assignment` | 6N (more with extra deploy roles) | see [Architecture: identity model](architecture.md#azure-identity-model) |
| `github_actions_variable` | 1 | `AZURE_ENVIRONMENTS` |
| `github_repository_environment` | N | `<env>` |
| `github_repository_environment_deployment_policy` | N | branch `main` |
| `github_branch_protection` | 0-1 | `main` |

## `AZURE_ENVIRONMENTS` format

```json
{
  "dev": {
    "tenant_id": "…",
    "subscription_id": "…",
    "pr_client_id": "…",
    "plan_client_id": "…",
    "deploy_client_id": "…",
    "state_storage_account": "st…",
    "state_container": "tfstate-dev"
  },
  "prod": { "…": "…" }
}
```

The workflows read it with `fromJSON(vars.AZURE_ENVIRONMENTS)[<env>]`. Client IDs and subscription IDs aren't secrets, so a variable is appropriate.
