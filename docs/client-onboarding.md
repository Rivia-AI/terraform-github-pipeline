# Client onboarding

How to stand the pipeline up in a client's GitHub organisation and Azure subscriptions. It takes about an hour, most of it waiting for the first runs.

## 1. Prerequisites

### Decisions to make with the client

| Decision | Where it goes | Notes |
|---|---|---|
| GitHub org and repository name | `github_owner`, `github_repository` | The repo is created from this template (step 2). |
| Environments and their subscriptions | `environments` | Usually one subscription per environment. Environment names must match the folders and workflows (see [Adding an environment](operations.md#add-an-environment)). |
| State subscription | `state_subscription_id` | Holds the state storage and pipeline identities. Often a shared "management" or "platform" subscription. |
| Region | `location` | For state storage and identities. Pick a region that supports ZRS, or set `state_storage_replication_type`. |
| Name prefix | `name_prefix` | 2-10 lowercase letters or digits, e.g. a client code. Used in Azure resource names. |
| Approvers per environment | `reviewer_users`, `reviewer_teams` | Up to 6 per environment. Prefer a team; a reviewer team needs at least **Read** access to the repository (the bootstrap checks). With `prevent_self_review = true` (the default), use at least two people, or nobody can approve runs they triggered themselves. |
| Deploy permissions | `deploy_role_definition_names`, `deploy_scope` | Default: Contributor on the whole subscription. Add `Role Based Access Control Administrator` (tested) or `User Access Administrator` if the Terraform will create role assignments; without it the apply partly fails. Narrow the scope to a resource group if the client wants to. |
| PR approvals and signed commits | `branch_protection` | Default: 1 approval, signed commits not required. |
| Audit logs for state access | `state_log_analytics_workspace_id` | Optional: an existing Log Analytics workspace ID. |

### Access you need

- **Azure:** Owner (or Contributor + User Access Administrator) on the state subscription **and** on every environment subscription. You don't need Entra ID (Azure AD) admin rights: the identities are managed identities, not app registrations.
- **GitHub:** admin on the new repository.
- **Resource providers:** register the ones the workload needs (`az provider register -n Microsoft.X --wait`) in every environment subscription before the first deploy. azurerm v5 doesn't, and the pipeline can't; a missing one partly fails the apply.
- **GitHub plan:** required reviewers on environments and branch protection need a **public** repository, or GitHub **Team/Enterprise** for private ones. Confirm the client's plan before starting. Without them, the approval gate does nothing.

### Tools

Terraform ≥ 1.9, Azure CLI (`az`), GitHub CLI (`gh`).

### Azure resource providers

The bootstrap registers `Microsoft.Storage` and `Microsoft.ManagedIdentity` in the state subscription itself.

The workloads you'll deploy need their own resource providers registered in each environment subscription. The pipeline's plan identities are read-only and can't register them. Register them once now:

```bash
az provider register -n Microsoft.<Service> --subscription <env-subscription-id>
```

## 2. Create the repository

From this template, in the client's org:

```bash
gh repo create <client-org>/<repo> --private --template <this-template-repo>
```

Or use **Use this template** on GitHub. Make sure the `main` branch exists.

Pushing the template to `main` starts a `deploy` run straight away. It ends with the notice *"Nothing deployed: this repository has no AZURE_ENVIRONMENTS variable"* and skips both environments. That's expected and harmless: nothing has been bootstrapped yet.

## 3. Bootstrap

```bash
git clone git@github.com:<client-org>/<repo>.git && cd <repo>/bootstrap
cp terraform.tfvars.example terraform.tfvars      # git-ignored
$EDITOR terraform.tfvars
```

Example:

```hcl
github_owner      = "contoso"
github_repository = "contoso-infra"

state_subscription_id = "00000000-0000-0000-0000-000000000000"
name_prefix           = "contoso"
location              = "eastus2"

environments = {
  dev = {
    subscription_id = "11111111-1111-1111-1111-111111111111"
    reviewer_teams  = ["platform"]
  }
  prod = {
    subscription_id = "22222222-2222-2222-2222-222222222222"
    reviewer_teams  = ["platform-leads"]
  }
}
```

Then:

```bash
az login                                 # as the Owner described above
export GITHUB_TOKEN="$(gh auth token)"   # admin on the repo
terraform init
terraform plan -out=bootstrap.tfplan     # review: 15 resources per environment + 6 shared (36 for dev + prod)
terraform apply bootstrap.tfplan
```

What to check in the plan:
- Each `azurerm_role_assignment` scope points at the **right subscription** for its environment.
- Each `azurerm_federated_identity_credential` subject starts with the repository's subject prefix (see step 4).
- Each `github_repository_environment` lists the expected reviewers.

## 4. Verify

### OIDC subject (most important)

Azure only accepts the pipeline's tokens if the subject prefix matches **exactly** what GitHub issues for this repository:

```bash
terraform output oidc_subject_prefix
gh api repos/<client-org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
```

The two values must be identical.
- **Newer repositories** (`use_immutable_subject: true`) look like `repo:contoso@123456/contoso-infra@987654`.
- **Older repositories** look like `repo:contoso/contoso-infra`. Set `oidc_subject_format = "name"`.
- **Orgs with a custom subject template:** set `oidc_subject_prefix` to the API value.

Re-apply after changing either setting.

### GitHub settings

```bash
gh variable list -R <client-org>/<repo>                     # AZURE_ENVIRONMENTS present
gh api repos/<client-org>/<repo>/environments --jq '.environments[].name'
gh api repos/<client-org>/<repo>/branches/main/protection --jq '.required_status_checks.contexts'
```

### Idempotency

Run `terraform plan` again in `bootstrap/`. It should report **No changes**.

## 5. First change, end to end

1. **Open a PR** with a small change, e.g. a tag in `environments/dev/terraform.tfvars`.
2. **Check the PR:**
   - `Validate`, `Checkov`, `Plan (dev)` and `Plan (prod)` all pass.
   - Each environment gets a plan comment.
   - Until an environment's first deploy, its plan warns *"No Terraform state exists yet…"* and shows everything as to be created. That's expected.
3. **Merge,** then open **Actions → deploy**. For each environment:
   - Plan → Checkov plan scan → **Waiting for review**.
   - Read the plan in the run **Summary**, then **Review deployments → Approve**.
4. **Confirm** the resources appear in the right subscriptions.
5. **Check the approval gates.** These weren't testable in our own setup ([accepted risks](testing.md#accepted-risks)), so this first run is their test:
   - The PR was approved by a client reviewer, not its author, and the author couldn't approve it.
   - The prod deployment was approved by someone other than the person who merged, and that person couldn't approve it.
   - The repository is private, and the run's logs don't open in a browser that isn't signed in.

Role assignments can take a few minutes to propagate. If the very first run fails with `AuthorizationFailed`, re-run the failed jobs.

## 6. Hand-over checklist

- [ ] Bootstrap re-plan shows no changes.
- [ ] `oidc_subject_prefix` matches the API's `sub_claim_prefix`.
- [ ] A PR → merge → approve → apply cycle has completed for every environment.
- [ ] The approval gate checks in step 5 passed.
- [ ] The approvers know how to review and approve ([Operations runbook](operations.md#review-and-approve-a-deployment)).
- [ ] The bootstrap state is safe: either kept somewhere secure, or migrated to the `tfstate-bootstrap` container (below).
- [ ] `bootstrap/terraform.tfvars` is kept somewhere the client controls. It's git-ignored, not committed.
- [ ] Critical production resources have `lifecycle { prevent_destroy = true }`.
- [ ] The client knows the [destroy procedure](operations.md#destroy-an-environment).

## Bootstrap state

The bootstrap uses local state (`bootstrap/terraform.tfstate`, git-ignored). It contains no secrets, but you need it to change or remove the bootstrap later. To keep it in Azure instead:

```bash
cd bootstrap
cat > backend_override.tf <<'EOF'
terraform {
  backend "azurerm" {
    storage_account_name = "<terraform output state_storage_account_name>"
    container_name       = "tfstate-bootstrap"
    key                  = "bootstrap.tfstate"
    use_azuread_auth     = true
  }
}
EOF
terraform init -migrate-state
```

Moving the state this way needs **Storage Blob Data Contributor** on the storage account for whoever runs the bootstrap. Owner alone doesn't give access to blob data. `backend_override.tf` is git-ignored, so keep it with `terraform.tfvars`.

## Changing the bootstrap later

Edit `terraform.tfvars` and re-apply. Common reasons:
- changing approvers;
- adding an environment;
- changing deploy roles or scope;
- turning on audit logs;
- changing branch protection.

## Offboarding

1. Run **destroy** for each environment. See [Operations: destroy an environment](operations.md#destroy-an-environment).
2. `cd bootstrap && terraform destroy`. The delete lock is removed first, then the containers, identities, role assignments and GitHub settings.
3. Archive or delete the repository.
