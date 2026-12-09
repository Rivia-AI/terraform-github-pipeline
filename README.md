# terraform-github-pipeline

Terraform for Azure, deployed by GitHub Actions using OIDC (no stored Azure secrets).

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
- **Least privilege.** Plans use a Reader identity. Write credentials (Contributor) are only issued to jobs running in the `dev`/`prod` environments, which only deploy from `main`. A PR can't get write access even if it edits the workflows.
- **One change at a time.** Deploy and destroy share a concurrency group and are never cancelled mid-run. A run waiting for approval holds the slot, and newer runs queue behind it.
- **Prod never runs after a failed or rejected dev.**
- **State protection.** Azure Storage with Entra ID auth only (no shared keys), blob versioning, 30-day soft delete, a delete lock, and Terraform state locking.

### Approving a deployment
1. Open the run (Actions → deploy). The job waits on **Apply** with "Waiting for review".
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
modules/                          reusable modules, shared by all environments
  resource-group/
environments/                     one Terraform root per environment (its own state + lifecycle)
  dev/
    backend.tf                    state location (written by bootstrap script)
    providers.tf  versions.tf
    main.tf                       calls ../../modules/*
    variables.tf  terraform.tfvars  outputs.tf
    .terraform.lock.hcl           provider versions, committed
  prod/
.github/workflows/                pr-plan, deploy, destroy, _terraform (shared)
.github/actions/terraform-init/   setup + init composite action
.github/actions/checkov/          pinned Checkov scan + run-summary report
.checkov.yaml                     Checkov config + repo-wide skips
scripts/bootstrap-azure.sh        one-time Azure + GitHub setup
```

Branching is flat: `feature/*` → PR → `main`. Each environment folder is promoted independently. Every merge plans every environment; environments with no changes skip apply and approval. A change to `modules/` shows up in the plan of each environment that uses it, and goes dev → prod in order.

## One-time setup

Prerequisites:
- `az` logged in as Owner (or User Access Administrator + Contributor) on the target subscription.
- `gh` logged in with admin rights on this repo.
- `jq`.

```bash
git push -u origin main                 # branch protection can only be applied to an existing branch
az account set --subscription <subscription-id>
scripts/bootstrap-azure.sh --location eastus2 --reviewers alice,bob
# then commit environments/*/backend.tf through a PR
```

The script configures:
- **Environments `dev` and `prod`:** deployable from `main` only, with the listed users as required reviewers. Self-approval is blocked by default (`--allow-self-review` to permit it). With self-approval blocked you need at least two reviewers, or nobody can approve runs they triggered.
- **Branch protection on `main`:**
  - PR with 1 approval required;
  - the `Validate`, `Checkov`, `Plan (dev)` and `Plan (prod)` checks must pass;
  - the branch must be up to date;
  - force-pushes are blocked;
  - admins are included.

Required reviewers and branch protection on private repos need a GitHub Team or Enterprise plan.

## Local use

```bash
az login
export ARM_SUBSCRIPTION_ID=<subscription-id>
cd environments/dev
terraform init
terraform plan
```

You need `Storage Blob Data Contributor` on the state storage account to read state locally. Applies should go through the pipeline.

## Adding infrastructure

- **New resources:** add or extend a module in `modules/`, then call it from each `environments/<env>/main.tf`. Per-environment values go in that environment's `terraform.tfvars`.
- **New module:** create `modules/<name>/` with `versions.tf` (provider constraint only, no `provider` block), `variables.tf`, `main.tf` and `outputs.tf`. CI validates every module folder.
- **Rolling out to one environment at a time:** add the module call to `dev` first, merge, then add it to `prod` in a later PR. The folders are independent roots, so they can differ.
- **Provider upgrades:** change the constraint in `versions.tf`, run `terraform init -upgrade` in each environment, and commit the updated `.terraform.lock.hcl`.
- **New environment** (e.g. `test`):
  1. Copy `environments/dev` to `environments/test` and set `local.environment`.
  2. Add `test` to the `plan` matrix in `pr-plan.yml`, add a job to `deploy.yml` in promotion order, and add it to the options in `destroy.yml`.
  3. Re-run `scripts/bootstrap-azure.sh`. It writes `backend.tf` for every environment folder; also add `test` to its environment, federated-credential and branch-protection lists.
