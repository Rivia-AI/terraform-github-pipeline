# Client onboarding

How to stand the pipeline up in a client's GitHub organisation and Azure subscriptions. It takes about an hour, most of it waiting for the first runs.

There are two applies:
1. **The foundation**, from `bootstrap/` in this repository. It creates the client's repository from the template, the shared state storage, the deploy-branch ruleset and the first environments' folders.
2. **Each environment's tfpipeline**, from `environments/<env>/tfpipeline` in the client's repository. It creates that environment's identities, roles, state container, GitHub environment, approvers, settings variable and required check.

## 1. Prerequisites

### Decisions to make with the client

| Decision | Where it goes | Notes |
|---|---|---|
| GitHub org and repository name | `github_owner`, `github_repository` | The foundation creates the repository. It must not exist yet (or set `create_repository = false`; see [Not yet covered](testing.md#not-yet-covered)). |
| Visibility | `repository_visibility` | Default `private`. Required reviewers and rulesets on a private repository need GitHub **Team or Enterprise**. |
| Environments, their names and subscriptions | `environments` | Any names (dev, qa, uat, staging, prod…). `terraform.tfvars.example` lists the usual ones, commented out: uncomment and rename. Environments can share a subscription. More can be added later in the client's repository. |
| State subscription | `state_subscription_id` | Holds the state storage and every environment's identities. Often a shared "management" or "platform" subscription. |
| Region | `location` | For state storage and identities. Pick a region that supports ZRS, or set `state_storage_replication_type`. |
| Name prefix | `name_prefix` | 2-10 lowercase letters or digits, e.g. a client code. Used in Azure resource names. |
| Approvers per environment | `reviewer_users`, `reviewer_teams` | Up to 6 per environment. Prefer a team, and give it access with `team_access` (at least `pull`). With `prevent_self_review = true` (the default), use at least two people, or nobody can approve runs they triggered themselves. |
| Deploy permissions | `deploy_role_definition_names`, `deploy_scope` | Default: Contributor on the whole subscription. Add `Role Based Access Control Administrator` (tested) if the Terraform will create role assignments; without it the apply partly fails. Narrow the scope to a resource group if the client wants to. |
| What triggers each environment | `deploy_on_module_changes` | Default `false`: only changes to `environments/<env>/azure/` deploy it. Set `true` (e.g. for dev) to also deploy it when `modules/` changes. |
| PR approvals and signed commits | `ruleset` | Default: 1 approval, signed commits not required. |
| Who applies the tfpipeline folders | `pipeline_admins` | Entra ID object IDs. The person running the foundation is always included. |
| Audit logs for state access | `state_log_analytics_workspace_id` | Optional: an existing Log Analytics workspace ID. |

### Access you need

- **Azure:** Owner (or Contributor + User Access Administrator) on the state subscription **and** on every environment subscription. You don't need Entra ID admin rights: the identities are managed identities, not app registrations.
- **GitHub:** permission to create repositories in the client's org, read access to `Rivia-AI/terraform-pipeline-template`, and a `gh` token with the `repo` scope.
- **GitHub plan:** required reviewers and rulesets need a **public** repository, or GitHub **Team/Enterprise** for private ones. Confirm the client's plan before starting. Without them, the approval gate does nothing.
- **Network access** from the client's runners and admins to `github.com/Rivia-AI/terraform-github-pipeline`: the tfpipeline folders fetch the `environment-pipeline` module from it, and `Validate` does too.

### Tools

Terraform ≥ 1.9, Azure CLI (`az`), GitHub CLI (`gh`).

### Azure resource providers

The foundation registers `Microsoft.Storage` and `Microsoft.ManagedIdentity` in the state subscription.

The workloads you'll deploy need their own resource providers registered in each environment subscription. The pipeline's plan identities are read-only and can't register them, and azurerm v5 doesn't either. Register them once now:

```bash
az provider register -n Microsoft.<Service> --subscription <env-subscription-id> --wait
```

## 2. Pick the release

Each tfpipeline folder calls `environment-pipeline` pinned to a commit of this repository. Use the latest release tag:

```bash
git fetch --tags
git rev-parse v1.0.0       # the commit for environment_module.commit
```

Run the foundation from that same tag (`git switch --detach v1.0.0`).

## 3. Foundation

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars      # git-ignored
$EDITOR terraform.tfvars
```

Example:

```hcl
github_owner          = "contoso"
github_repository     = "contoso-infra"
repository_visibility = "private"

state_subscription_id = "00000000-0000-0000-0000-000000000000"
name_prefix           = "contoso"
location              = "eastus2"

team_access = { "platform" = "push", "platform-leads" = "pull" }

environments = {
  dev = {
    subscription_id          = "11111111-1111-1111-1111-111111111111"
    reviewer_teams           = ["platform"]
    deploy_on_module_changes = true
  }
  prod = {
    subscription_id = "22222222-2222-2222-2222-222222222222"
    reviewer_teams  = ["platform-leads"]
  }
}

environment_module = {
  commit  = "<git rev-parse v1.0.0>"
  version = "v1.0.0"
}
```

Then:

```bash
az login                                 # as the Owner described above
export GITHUB_TOKEN="$(gh auth token)"
terraform init
terraform plan -out=foundation.tfplan    # review: 9 resources + 14 files per environment (23 for one environment)
terraform apply foundation.tfplan
terraform output next_steps
```

What to check in the plan:
- `github_repository.this` has the right name, visibility and template.
- `github_repository_file.environment` has 14 files per environment, and each `tfpipeline/main.tf` has the right subscription and reviewers.

The repository is created with no pipeline runs: the generated commits carry `[skip ci]`.

## 4. Environments

For each environment, from a clone of the new repository:

```bash
git clone git@github.com:contoso/contoso-infra.git && cd contoso-infra/environments/dev/tfpipeline
export GITHUB_TOKEN="$(gh auth token)"
terraform init
terraform plan -out=env.tfplan          # review: 17 resources (more with extra deploy roles)
terraform apply env.tfplan
```

Your role on the `tfstate-pipeline` container is granted by the foundation and can take a few minutes to work. If `init` fails with `403`, wait and retry.

What to check in the plan:
- Each `azurerm_role_assignment` scope points at the **right subscription** for the environment.
- Each `azurerm_federated_identity_credential` subject starts with the repository's subject prefix (step 5).
- `github_repository_environment.this` lists the expected reviewers.

`terraform init` creates `.terraform.lock.hcl` in each tfpipeline folder. Commit them in the first PR (step 6).

## 5. Verify

### OIDC subject (most important)

Azure only accepts the pipeline's tokens if the subject prefix matches **exactly** what GitHub issues for this repository. In each tfpipeline folder:

```bash
terraform output oidc_subject_prefix
gh api repos/contoso/contoso-infra/actions/oidc/customization/sub --jq .sub_claim_prefix
```

The two values must be identical.
- **New repositories** (all repositories the foundation creates) look like `repo:contoso@123456/contoso-infra@987654`.
- **Older repositories** look like `repo:contoso/contoso-infra`. Set `oidc_subject_format = "name"` in the module call.
- **Orgs with a custom subject template:** set `oidc_subject_prefix` in the module call to the API value.

### GitHub settings

```bash
gh variable list -R contoso/contoso-infra                        # AZURE_ENV_<ENV> per environment
gh api repos/contoso/contoso-infra/environments --jq '.environments[].name'
gh api repos/contoso/contoso-infra/rulesets --jq '.[].name'     # deploy-branch, plan-<env> per environment
```

### Idempotency

Run `terraform plan` again in `bootstrap/` and in each tfpipeline folder. Each should report **No changes**.

## 6. First change, end to end

1. **Open a PR** that commits the tfpipeline lock files and makes a small change, e.g. a tag in `environments/dev/azure/terraform.tfvars`.
2. **Check the PR:**
   - `Validate`, `Checkov` and `Plan (<env>)` for every environment pass.
   - Each environment gets a plan comment.
   - Until an environment's first deploy, its plan warns *"No Terraform state exists yet…"* and shows everything as to be created. That's expected.
3. **Merge,** then open **Actions → deploy-dev**:
   - Plan → Checkov plan scan → **Waiting for review**.
   - Read the plan in the run **Summary**, then **Review deployments → Approve**.
4. **Confirm** the resources appear in the right subscription.
5. **Repeat for the other environments:** change their `azure/` folders, or run their pipelines by hand (**Actions → deploy-<env> → Run workflow**).
6. **Check the approval gates.** These weren't testable in our own setup ([accepted risks](testing.md#accepted-risks)), so this first run is their test:
   - The PR was approved by a client reviewer, not its author, and the author couldn't approve it.
   - The prod deployment was approved by someone other than the person who merged, and that person couldn't approve it.
   - The repository is private, and the run's logs don't open in a browser that isn't signed in.

Role assignments can take a few minutes to propagate. If the very first run fails with `AuthorizationFailed`, re-run the failed jobs.

## 7. Hand-over checklist

- [ ] Foundation and tfpipeline re-plans show no changes.
- [ ] Each environment's `oidc_subject_prefix` matches the API's `sub_claim_prefix`.
- [ ] A PR → merge → approve → apply cycle has completed for every environment.
- [ ] The approval gate checks in step 6 passed.
- [ ] The tfpipeline lock files are committed.
- [ ] The client's admins can apply the tfpipeline folders (they're in `pipeline_admins`) and know the [operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md).
- [ ] The approvers know how to review and approve.
- [ ] The foundation state is safe: either kept somewhere secure, or migrated to the `tfstate-pipeline` container (below).
- [ ] `bootstrap/terraform.tfvars` is kept somewhere the client controls. It's git-ignored, not committed.
- [ ] Critical production resources have `lifecycle { prevent_destroy = true }`.

## Foundation state

The foundation uses local state (`bootstrap/terraform.tfstate`, git-ignored). It contains no secrets, but you need it to change or remove the foundation later. To keep it in Azure instead:

```bash
cd bootstrap
cat > backend_override.tf <<'EOF'
terraform {
  backend "azurerm" {
    storage_account_name = "<terraform output state_storage_account_name>"
    container_name       = "tfstate-pipeline"
    key                  = "foundation.tfstate"
    use_azuread_auth     = true
  }
}
EOF
terraform init -migrate-state
```

The tfpipeline states are already in that container (`pipeline-<env>.tfstate`). `backend_override.tf` is git-ignored, so keep it with `terraform.tfvars`.

## Changing things later

| Change | Where |
|---|---|
| Approvers, deploy roles or scope, wait timer, `deploy_on_module_changes` of an environment | that environment's `tfpipeline/main.tf`, in the client's repository ([operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md)) |
| Add or remove an environment | in the client's repository ([operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md)) |
| Upgrade `environment-pipeline` | the commit pin in each `tfpipeline/main.tf` |
| PR rules, team access, audit logs, the state delete lock | `bootstrap/terraform.tfvars`, re-apply the foundation |

Changing `environments` in the foundation's settings after the first apply has no effect on files already committed. Adding an environment there would try to commit to the protected branch and fail: add environments in the client's repository instead.

## Offboarding

1. Run **destroy** for each environment in the client's repository.
2. Turn off the state delete lock: `enable_state_delete_lock = false`, apply the foundation.
3. `terraform destroy` in each tfpipeline folder.
4. `terraform destroy` in `bootstrap/`. The repository is **archived**, not deleted. Delete it by hand if that's wanted (`gh repo delete`, needs the `delete_repo` scope).

## Troubleshooting the foundation

For pipeline and tfpipeline errors, see [Troubleshooting](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/troubleshooting.md) in the template.

### `RoleAssignmentCannotContainHtmlTags` (seen in testing)

**Cause:** a role assignment description contained `<…>`. Fixed in the foundation; it appears only with an old version.

### `Storage account name already taken`

**Cause:** storage account names are global. **Fix:** set `state_storage_account_name`, or change `name_prefix`.

### `Insufficient privileges` / `AuthorizationFailed` on `azurerm_role_assignment`

**Cause:** you lack Owner, or User Access Administrator, on the state subscription.

### GitHub `403`/`404` creating the repository, files or ruleset

**Cause:** the token can't create repositories in the org, can't read the template, or the plan doesn't support rulesets on a private repository.
- `gh auth token` needs the `repo` scope; you need read access to the template.
- Rulesets and required reviewers need a public repository or a paid plan.

### The foundation plan wants to change things after a manual GitHub edit

**Cause:** the repository settings, team access and the `deploy-branch` ruleset are owned by the foundation. **Fix:** change them in `terraform.tfvars`, not in the GitHub UI.
