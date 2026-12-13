# Operations runbook

Day-to-day use of the pipeline.

## Make a change

1. Branch from `main`: `git switch -c feature/<what>`.
2. Change the Terraform:
   - **Reusable logic** goes in `modules/<name>/`.
   - **Wiring and per-environment values** go in `environments/<env>/main.tf` and `environments/<env>/terraform.tfvars`.
3. Locally, run `terraform fmt -recursive`. Optionally also run `terraform validate` ([local use](#local-use)).
4. Push and open a PR to `main`.
5. On the PR:
   - **`Validate`:** `fmt` and `validate` on every module, environment and `bootstrap/`.
   - **`Checkov`:** policy scan of the code.
   - **`Plan (<env>)`:** a speculative plan per environment, posted as a PR comment and updated on every push, plus a Checkov scan of the plan.
6. Get a review. When the checks are green and the branch is up to date, merge.

The PR plan is for **code review**. What gets applied is a fresh plan made after merge, which needs its own approval.

### Reading a PR plan comment

```
### Terraform speculative plan: `dev` (📝 changes)
`Plan: 1 to add, 0 to change, 0 to destroy.`
```

- ✅ **no changes** / 📝 **changes** / ❌ **plan failed**.
- Look carefully at anything that's **replaced** (`-/+`) or **destroyed** (`-`). Replacing a stateful resource (a database, a storage account, a key vault) usually means data loss.
- A module change shows up in every environment that uses the module.

## Review and approve a deployment

After a merge, **Actions → deploy** runs environments in order (dev, then prod). For each one:

1. `<env> / Plan` makes a plan, publishes it, scans it with Checkov and saves it.
2. If there are changes, `<env> / Apply` shows **Waiting for review**, and the approvers are notified by GitHub.
3. The approver:
   1. Opens the run → **Summary**. The section *Terraform apply plan: `<env>`* has the summary line and the full plan, and the Checkov plan scan result is below it.
   2. Checks that the plan matches what the merged PR intended. Pay attention to replacements and destroys.
   3. Clicks **Review deployments** → ticks the environment → **Approve and deploy**, or **Reject**.
4. On approve, the apply job runs **that exact saved plan**.
5. On reject, the run fails, and later environments (e.g. prod after dev) don't run.

Approvals expire after 30 days, but the saved plan artifact is only kept for **7 days**. If a run waits longer than 7 days, the apply fails when it downloads the plan, and nothing is changed: re-run.

Changes to an environment's reviewers or `prevent_self_review` apply to runs that are already waiting.

If nothing changed for an environment, its apply is skipped and no approval is requested.

## Re-run a deployment

Use this when an apply failed partway, a run was rejected, or you want to correct drift: **Actions → deploy → Run workflow** on `main`. This makes fresh plans from current state.

A saved plan is **stale** if state changed after it was made, for example because another run applied in between. Terraform refuses to apply it:

```
Error: Saved plan is stale
```

Nothing was changed. Re-run the workflow to get a fresh plan and approval.

To retry a run that failed or went stale, use **Re-run all jobs**, or start a new **deploy**. Both make fresh plans. Don't use **Re-run failed jobs** after a stale plan: it reruns only the apply, with the same old plan.

## Queued and cancelled runs

Deploy and destroy share one queue (`terraform-infra`). Only one run executes at a time, and a run waiting for approval keeps its place. GitHub holds at most **one** waiting run behind it: when another run is queued, the one already waiting is **cancelled**.

| Situation | Effect | Action |
|---|---|---|
| Several merges while a deploy waits for approval | Intermediate deploys are cancelled; the newest one runs | None: the newest run plans the latest `main`, including every merge |
| A destroy is started while a deploy is waiting in the queue | The queued deploy is cancelled | After the destroy, run **deploy** manually if the merged change should still go out |
| A merge happens while a destroy is waiting in the queue | The queued destroy is cancelled | Start the destroy again |

A cancelled run shows as **cancelled** in the Actions tab. Nothing is applied by a cancelled run.

## Detect drift

Manual changes in the Azure portal show up as changes in the next plan. To check on demand, run **deploy** manually. If the plan shows unexpected changes, don't approve it: either fix the Terraform code to match reality (by PR), or approve to put the infrastructure back to what the code says.

## Destroy an environment

1. **Actions → destroy → Run workflow**, from `main`.
2. Choose the **environment**, and type its name again in **confirm**.
3. The guard refuses if the run isn't from `main` or the confirmation doesn't match.
4. `<env> / Plan` makes a **destroy plan** and publishes it to the Summary. Review it: it should list only what you expect to be destroyed.
5. Approve `<env> / Apply` as for a deployment. Reject cancels the destroy and nothing is removed.

Notes:
- Resources with `lifecycle { prevent_destroy = true }` make the destroy plan fail. That's intended for production data stores.
- Destroy removes the resources but not the Terraform state file. The state stays, empty, in its container.
- Merges after a destroy will re-create the environment. If it should stay gone, remove or empty the environment's code by PR.
- Azure creates some resources itself, outside Terraform, and destroy doesn't remove them. The common one is `NetworkWatcherRG`, created when the first virtual network appears in a region. It's free and harmless.
- Key Vaults are purged on destroy unless purge protection is on. With purge protection, the vault stays soft-deleted for its retention period and its name can't be reused until then.

## Add an environment

Example: add `test` between `dev` and `prod`.

1. **Code:** copy `environments/dev` to `environments/test` and set `local.environment = "test"` in `main.tf` and `key = "test.tfstate"` in `backend.tf`. Adjust `terraform.tfvars`, and delete the copied `.terraform.lock.hcl` and `.terraform/`. Run `terraform init -backend=false` to create a fresh lock file, and commit it.
2. **Workflows:**
   - `pr-plan.yml`: add `test` to `matrix.environment`.
   - `deploy.yml`: add a job between `dev` and `prod`:
     ```yaml
     test:
       name: test
       needs: dev
       if: ${{ !failure() && !cancelled() && vars.AZURE_ENVIRONMENTS != '' }}
       uses: ./.github/workflows/_terraform.yml
       with:
         environment: test
     ```
     Change `prod`'s `needs:` to `test`.
   - `destroy.yml`: add `test` to the `environment` options.
3. **Bootstrap:** add `test` to `environments` in `bootstrap/terraform.tfvars` and re-apply. This creates the identities, the state container, the GitHub environment, the variable entry and the `Plan (test)` required check.
4. **Merge** the code and workflow changes **after** the bootstrap is applied. Otherwise the new `Plan (test)` check fails with "No Azure settings".

## Remove an environment

1. Destroy it (above).
2. Open a PR that removes it from the workflows and deletes its folder. **Don't merge yet:** the environment's `Plan (<env>)` is still a required check, and the PR no longer runs it, so GitHub blocks the merge.
3. Remove it from `bootstrap/terraform.tfvars` and re-apply. This removes its identities, container (with its state), GitHub environment and required check.

   The state storage account's delete lock blocks deleting the container. Do it in three applies:
   1. Set `enable_state_delete_lock = false` and apply.
   2. Remove the environment and apply.
   3. Set `enable_state_delete_lock = true` again and apply.
4. **Merge** the PR. Keep the time between steps 3 and 4 short: until the PR is merged, a `deploy` run on `main` would still include the removed environment and fail at it with "No Azure settings", skipping the environments after it.

## Add or change a module

- Create `modules/<name>/` with:
  - `versions.tf`, holding `required_providers` with a version **range** (e.g. `>= 5.0, < 6.0`) and **no** `provider` block;
  - `variables.tf`, `main.tf` and `outputs.tf`, plus a short `README.md`.
- Call it from the environments that need it: `source = "../../modules/<name>"`.
- To roll out gradually, add the call to `dev` in one PR, then to `prod` in a later PR.
- Every folder under `modules/` is validated and scanned on each PR.

## Upgrade providers or Terraform

- **Providers:**
  1. Change the constraint in `environments/<env>/versions.tf`, and in module `versions.tf` files if the range must move.
  2. Run `terraform init -upgrade -backend=false` in each environment.
  3. Commit the updated `.terraform.lock.hcl` files.
  4. The PR plans show any resulting changes.
- **Terraform:** CI installs the latest `1.x`. To pin it, change `terraform_version` in `.github/actions/terraform-init/action.yml` and in the `setup-terraform` step of `pr-plan.yml`.
- **GitHub Actions:** the majors are pinned in the workflow files. Dependabot can be enabled for `github-actions` if the client wants automatic update PRs.
- **Checkov:** update the tag and digest in `.github/actions/checkov/action.yml`, and fix new findings in the same PR.

## Change approvers, roles or branch protection

All of these are bootstrap inputs. Edit `bootstrap/terraform.tfvars`, then `terraform plan` / `apply` in `bootstrap/`. See the [Bootstrap module reference](bootstrap-module-reference.md).

Don't change GitHub environment settings, branch protection or the `AZURE_ENVIRONMENTS` variable by hand: the next bootstrap apply would revert the change.

## Accept a Checkov finding

Fix the finding if you can. If it's accepted on purpose, suppress it **on the resource**, with a reason, so the exception is reviewed in the PR:

```hcl
resource "azurerm_storage_account" "logs" {
  #checkov:skip=CKV_AZURE_33:Queue service not used on this account
  ...
}
```

Add repo-wide skips to `.checkov.yaml` only for checks that don't apply to the repository at all.

To run Checkov locally:

```bash
docker run --rm -v "$PWD:/repo:ro" -w /repo bridgecrew/checkov:3.4.14 -d . --config-file .checkov.yaml
```

## Local use

Applies go through the pipeline. Locally you can init, validate and plan:

```bash
az login
export ARM_SUBSCRIPTION_ID=<environment subscription id>
cd environments/dev
terraform init -backend-config=storage_account_name=<account> -backend-config=container_name=tfstate-dev
terraform plan
```

The exact `init` command per environment is in the bootstrap output `local_init_commands`. To read state you need **Storage Blob Data Reader** (or higher) on the environment's state container. Owner on the subscription isn't enough on its own.

To validate without Azure access:

```bash
terraform init -backend=false && terraform validate
```

## Recover state

State blobs are versioned, and deleted blobs and containers are kept for 30 days by default. To restore a previous version of an environment's state:
1. Azure portal → state storage account → container `tfstate-<env>` → `<env>.tfstate` → **Versions**.
2. Pick the version, then **Make current version**.
3. Run **deploy** manually and review the plan carefully before approving.

If an apply was interrupted and the state is still locked, Terraform reports the lock ID. After confirming that no run is still in progress, unlock it locally:

```bash
terraform force-unlock <lock-id>
```

You'll need Storage Blob Data Contributor on the container to do that.
