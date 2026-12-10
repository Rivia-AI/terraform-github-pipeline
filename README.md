# terraform-github-pipeline

Terraform for Azure, deployed by GitHub Actions using OIDC (no stored Azure secrets).

This repo is a **template**. For each client or project:
1. Create a repo from it.
2. Apply `bootstrap/` once with that client's GitHub repo and Azure subscriptions.

The repo itself contains nothing client-specific: every client value lives in the bootstrap inputs and in one GitHub variable.

## Pipeline

```
PR opened/updated ──► Validate (fmt, validate) ─┐
                 └─► Checkov static scan ───────┴─► Speculative plan dev + prod ─► PR comment ─► Checkov plan scan
                                                    (read-only, no lock, nothing saved)
        │  code review + required checks
        ▼
Merge to main ──► dev:  plan ─► Checkov plan scan ─► ⏸ approval (review plan in run summary) ─► apply saved plan
                  prod: plan ─► Checkov plan scan ─► ⏸ approval                              ─► apply saved plan

Manual "destroy" ──► guard (main only + type env name) ─► destroy plan ─► ⏸ approval ─► apply saved plan
```

| Workflow | Trigger | Purpose |
|---|---|---|
| `pr-plan.yml` | pull request | fmt/validate, Checkov, and a speculative plan for every env commented on the PR |
| `deploy.yml` | merge to `main`, or manual | per env, in order: plan → approval → apply |
| `destroy.yml` | manual only | destroy one env: confirm → destroy plan → approval → destroy |
| `_terraform.yml` | called by the above | the shared plan → approve → apply unit |

### Why re-plan after merge?
The PR plan shows reviewers what the code change intends. By merge time, `main` or the real infrastructure may have moved on. The deploy run creates a fresh plan, and that is the plan an approver signs off on.

### Guarantees
- **The approved plan is the applied plan.** The apply job runs the saved plan file from the same run. If state changed after the plan was made (another apply, drift), Terraform rejects it as stale and changes nothing. Re-run the workflow to get a new plan.
- **Nothing changes without approval.** Every apply/destroy job targets a GitHub environment (`dev`, `prod`) with required reviewers. The plan is in the run's **Summary** tab, so open the run, read the plan, then *Review deployments → Approve/Reject*.
- **Security policy gate (Checkov).** Runs at three points:
  - On PRs, a static scan of all Terraform and the workflows.
  - On PRs, a scan of each environment's plan, which sees resolved values the static scan can't.
  - After merge, a scan of each plan before approval is requested. A failing scan stops the run, so nobody is asked to approve a plan that breaks policy.
- **No-op plans don't ask for approval.** If the plan has no changes, the apply job is skipped.
- **Least privilege, per environment.** Each environment has three managed identities, and each trusts exactly one GitHub OIDC subject:

  | Identity | Trusted for | Azure access |
  |---|---|---|
  | `<env>-pr` | pull requests | Reader on the env subscription, read-only on its state container |
  | `<env>-plan` | the `main` branch | Reader on the env subscription, read/write on its state container (state lock) |
  | `<env>-deploy` | the `<env>` GitHub environment (approval required, `main` only) | Contributor (configurable) on the env subscription, read/write on its state container |

  A PR can't get write access even if it edits the workflows. A dev identity can't touch prod's subscription or state.
- **One change at a time.** Deploy and destroy share a concurrency group and are never cancelled mid-run. A run waiting for approval holds the slot, and newer runs queue behind it.
- **Prod never runs after a failed or rejected dev.**
- **State protection.** Azure Storage with:
  - Entra ID auth only (no shared keys);
  - one container per environment;
  - blob versioning and 30-day soft delete;
  - a delete lock;
  - optional read/write audit logs;
  - Terraform state locking.

### Approving a deployment
1. Open the run (Actions → deploy or destroy). The `<env> / Apply` job waits with "Waiting for review".
2. Open the run's **Summary**: the *Terraform apply plan: `<env>`* section shows the full plan.
3. **Review deployments** → tick the environment → Approve (or Reject, which fails the run and stops later environments).

### Destroying an environment
Actions → **destroy** → Run workflow (from `main`) → choose the environment → type its name in *confirm*. Review the destroy plan in the summary and approve it as above. To make critical resources impossible to destroy by accident, add `lifecycle { prevent_destroy = true }` to them.

## Checkov

Configuration lives in `.checkov.yaml`. CI uses a pinned Checkov image (`bridgecrew/checkov:3.4.14`, digest-pinned in `.github/actions/checkov/action.yml`). Results appear in the job log and the run summary.

Run it locally:

```bash
docker run --rm -v "$PWD:/repo:ro" -w /repo bridgecrew/checkov:3.4.14 -d . --config-file .checkov.yaml
```

When a finding is accepted on purpose, suppress it **on that resource**, with a reason, so the exception is reviewed in the PR:

```hcl
resource "azurerm_storage_account" "logs" {
  #checkov:skip=CKV_AZURE_33:Queue service not used on this account
  ...
}
```

Add repo-wide skips to `.checkov.yaml` only for checks that don't apply to this repo at all. To upgrade Checkov, change the tag and digest in the action and fix any new findings in the same PR.

## Layout

```
bootstrap/                        root you apply once per client (local state, admin machine)
  terraform.tfvars.example        copy to terraform.tfvars (git-ignored) with the client's values
modules/
  github-azure-pipeline/          the bootstrap module: state storage, OIDC identities, GitHub settings
  resource-group/                 example infrastructure module
environments/                     one Terraform root per environment (its own state + lifecycle)
  dev/
    backend.tf                    partial backend: account/container injected at init
    providers.tf  versions.tf
    main.tf                       calls ../../modules/*
    variables.tf  terraform.tfvars  outputs.tf
    .terraform.lock.hcl           provider versions, committed
  prod/
.github/workflows/                pr-plan, deploy, destroy, _terraform (shared)
.github/actions/terraform-init/   setup + init composite action
.github/actions/checkov/          pinned Checkov scan + run-summary report
.checkov.yaml                     Checkov config + repo-wide skips
```

Branching is flat: `feature/*` → PR → `main`. Each environment folder is promoted independently. Every merge plans every environment; environments with no changes skip apply and approval. A change to `modules/` shows up in the plan of each environment that uses it, and goes dev → prod in order.

## Setting up for a client

### Prerequisites
- **Azure:** Owner (or Contributor + User Access Administrator) on the state subscription and on every environment subscription. No Entra ID admin rights are needed, because the identities are managed identities, not app registrations.
- **GitHub:** admin on the repository.
  - **Private repo:** required reviewers and branch protection need GitHub Team or Enterprise.
  - **Free plan:** the repo must be public.
- **Org OIDC settings:** if the GitHub org has [customised its OIDC subject claims](https://docs.github.com/en/actions/deployment/security-hardening-your-deployments/about-security-hardening-with-openid-connect#customizing-the-token-claims), the federated credential subjects must match. The module assumes the default format.
- **Tools:** Terraform ≥ 1.9, `az`, `gh`.

### Steps
1. **Create the repo** from this template (*Use this template* on GitHub, or `gh repo create <org>/<name> --template <this repo>`). The `main` branch must exist.
2. **Fill in the inputs:**
   ```bash
   cd bootstrap
   cp terraform.tfvars.example terraform.tfvars   # client values; git-ignored
   ```
3. **Apply:**
   ```bash
   az login
   export GITHUB_TOKEN="$(gh auth token)"
   terraform init
   terraform apply
   ```
   This creates:
   - the state storage account, with a container per environment;
   - the managed identities and their federated credentials and role assignments;
   - the `AZURE_ENVIRONMENTS` repository variable;
   - the GitHub environments with required reviewers, accepting deployments only from `main`;
   - branch protection on `main`.
4. **Check the end-to-end flow:** open a PR with a small change, check the plan comment, merge, approve, and watch the apply.

Role assignments can take a few minutes to propagate. If the first run fails with an authorization error, re-run it.

### Environment names must match
The keys of `environments` in `terraform.tfvars` must match:
- the folders under `environments/`;
- the `pr-plan.yml` matrix;
- the `deploy.yml` jobs;
- the `destroy.yml` options.

To add an environment:
1. Add its folder.
2. Add it to those three workflows.
3. Add it to `terraform.tfvars` and re-apply `bootstrap/`.

### Bootstrap state
`bootstrap/` keeps its state locally (`bootstrap/terraform.tfstate`, git-ignored). It holds no secrets, but keep it safe, or move it into the state account this creates:

```bash
cat > backend_override.tf <<'EOF'
terraform {
  backend "azurerm" {
    storage_account_name = "<state_storage_account_name output>"
    container_name       = "tfstate-bootstrap"
    key                  = "bootstrap.tfstate"
    use_azuread_auth     = true
  }
}
EOF
terraform init -migrate-state
```

Moving the state this way needs `Storage Blob Data Contributor` on the account for whoever runs the bootstrap.

### Removing everything
1. Run the **destroy** workflow for each environment.
2. In `bootstrap/`, run `terraform destroy`. The delete lock is removed first.

## Local use

```bash
az login
export ARM_SUBSCRIPTION_ID=<environment subscription id>
cd environments/dev
terraform init -backend-config=storage_account_name=<account> -backend-config=container_name=tfstate-dev
terraform plan
```

The exact `init` command for each environment is in the bootstrap output `local_init_commands`. To read state, you need `Storage Blob Data Reader` (or higher) on the state container. Applies go through the pipeline.

## Adding infrastructure

- **New resources:** add or extend a module in `modules/`, then call it from each `environments/<env>/main.tf`. Per-environment values go in that environment's `terraform.tfvars`.
- **New module:** create `modules/<name>/` with `versions.tf` (provider constraint only, no `provider` block), `variables.tf`, `main.tf` and `outputs.tf`. CI validates every module folder.
- **Rolling out to one environment at a time:** add the module call to `dev` first, merge, then add it to `prod` in a later PR. The folders are independent roots, so they can differ.
- **Provider upgrades:** change the constraint in `versions.tf`, run `terraform init -upgrade` in each environment, and commit the updated `.terraform.lock.hcl`.
- **Resource providers:** azurerm v5 doesn't register Azure resource providers. The plan identities only have Reader, so they can't register them either. If a new resource type fails with `MissingSubscriptionRegistration`, register the provider once with `az provider register -n Microsoft.<X>`.
