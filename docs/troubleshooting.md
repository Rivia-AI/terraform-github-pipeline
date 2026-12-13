# Troubleshooting

Look up the error text from the failed step. Errors marked **(seen in testing)** happened during the end-to-end test.

## Authentication and authorization

### `AADSTS700213: No matching federated identity record found for presented assertion subject '…'` (seen in testing)

**Cause:** the subject GitHub put in the token doesn't match any federated credential. Usually the repository uses the immutable subject format and the identities trust the name format, or the other way round. It can also be an org-level custom subject template.

**Fix:** compare the subject in the error with the bootstrap output:

```bash
cd bootstrap && terraform output oidc_subject_prefix
gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
```

Then set one of these and re-apply the bootstrap:
- `oidc_subject_format = "immutable"` or `"name"`;
- `oidc_subject_prefix = "<exact sub_claim_prefix>"`.

Re-run the failed jobs.

Other causes:
- **The repository was renamed or recreated.** The immutable format includes the repo ID, so a recreated repo needs a re-apply.
- **The job ran from a fork.** Fork PRs get no OIDC token.

### `No Azure settings for this environment in the AZURE_ENVIRONMENTS repository variable` (seen in testing)

**Cause:** the bootstrap hasn't been applied to this repository, or the environment is missing from its `environments` input.

**Fix:** apply `bootstrap/` with that environment, then re-run.

In PR checks, a repository with no `AZURE_ENVIRONMENTS` variable at all isn't an error: `Plan (<env>)` passes with the notice *"Plan skipped: this repository has no AZURE_ENVIRONMENTS variable"*. `deploy` does the same: it ends with *"Nothing deployed: …"* and skips every environment. This keeps the template's own source repository green. The error above appears only when the variable exists but lacks the environment, or in a manual `destroy` run.

### `AuthorizationFailed` / `does not have authorization to perform action` on the first run

**Cause:** new role assignments can take a few minutes to propagate.

**Fix:** wait, then re-run the failed jobs.

### `AuthorizationFailed` on `Microsoft.Authorization/roleAssignments/write` (seen in testing)

**Cause:** the Terraform creates role assignments, and the deploy identity has only Contributor, which can't. The other resources in the same apply are created, so this is a **partial apply**.

**Fix:** add a role that can assign roles to that environment's deploy identity, then re-apply the bootstrap:

```hcl
deploy_role_definition_names = ["Contributor", "Role Based Access Control Administrator"]
```

Then run **deploy** again. The new plan contains only what is still missing.

If it continues, check the identity's roles:

```bash
az role assignment list --assignee <client_id> --all -o table
```

### `403 … AuthorizationPermissionMismatch` on `terraform init` or the state lock (seen in testing)

| Where | Cause | Fix |
|---|---|---|
| PR plan, **before the first deploy** | The `pr` identity is read-only and the state blob doesn't exist yet. | Handled automatically: the PR plans against an empty state, with a warning. If you still see it, check that `allow-missing-state: "true"` is set in `pr-plan.yml`. |
| PR plan, with existing state | Something is trying to lock state. | PR plans must use `-lock=false`. |
| Deploy plan or apply | The `plan` or `deploy` identity is missing Storage Blob Data Contributor on `tfstate-<env>`, or the role hasn't propagated yet. | Re-apply the bootstrap, wait, and re-run. |
| Locally | Your user has no data-plane role on the container. Owner isn't enough. | Grant yourself Storage Blob Data Reader or Contributor on the container. |

### `Key based authentication is not permitted on this storage account`

**Cause:** something tried to use account keys. The state account disables them.

**Fix:**
- The backend must have `use_azuread_auth = true`; `environments/*/backend.tf` already does.
- The bootstrap provider must keep `features.storage.data_plane_available = false`.

### `MissingSubscriptionRegistration` / `The subscription is not registered to use namespace 'Microsoft.X'`

**Cause:** azurerm v5 doesn't register resource providers, and the pipeline's identities can't either. The plan identities are Reader. Plans pass; the apply fails for each affected resource, while resources from registered providers are created (a **partial apply**). Seen in testing on a subscription that had only Key Vault registered.

**Fix:** run this once, as a subscription Owner or Contributor:

```bash
az provider register -n Microsoft.X --subscription <id> --wait
```

Then run **deploy** again: the new plan contains only what is still missing. To avoid this, register the providers the workload needs in every environment subscription before the first deploy.

## Plans and applies

### `Saved plan is stale` (seen in testing)

**Cause:** state changed between the plan and the apply, for example from another apply, a local `terraform apply` or a `terraform import`. Nothing was changed.

**Fix:** **Re-run all jobs**, or run **deploy** again, to make a fresh plan and get it approved. **Re-run failed jobs** won't help: it reuses the old plan.

### `Error acquiring the state lock`

**Cause:** another run is applying, or an earlier run died while holding the lock.

**Fix:**
- Runs wait up to 10 minutes (`-lock-timeout=10m`) and then continue. In testing, a plan waited 86 seconds for a local session to release the lock, then completed normally.
- If no run is active, unlock it locally with `terraform force-unlock <lock-id>`. You need Storage Blob Data Contributor on the container. See [Operations: recover state](operations.md#recover-state).

### Plan shows unexpected changes nobody made

**Cause:** drift, meaning changes made outside Terraform, for example in the portal.

**Fix:** don't approve blindly. Either update the code by PR to match, or approve to restore the coded state. See [Operations: detect drift](operations.md#detect-drift).

### Prod didn't run after dev

| dev result | prod |
|---|---|
| applied | runs |
| no changes (apply skipped) | runs |
| failed, cancelled or rejected | **skipped**, by design |

### Apply stuck in "Queued", with no **Review deployments** button (seen in testing)

**Cause:** a GitHub-side glitch. The deployment says "waiting", but GitHub never offers it for review. Seen once in seven gated runs; the next run was fine.

**Fix:** cancel the run, then run **deploy** manually. Nothing is applied while it's stuck.

### A deploy or destroy run shows as "cancelled"

**Cause:** another run was queued behind it in `terraform-infra`. GitHub keeps only one waiting run and cancels the older one. See [Operations: queued and cancelled runs](operations.md#queued-and-cancelled-runs).

**Fix:** none for a deploy if a newer deploy ran. Otherwise run it again.

### No approval was requested

**Cause:** the plan had no changes, so the apply job was skipped. This is expected.

Also check:
- **The environment's reviewers:** `require_approval`, `reviewer_users` / `reviewer_teams`.
- **The GitHub plan:** required reviewers on a private repo need Team or Enterprise.

### The approver can't approve ("you can't approve your own deployment")

**Cause:** `prevent_self_review = true`, and the approver triggered the run, for example by merging the PR.

**Fix:** another reviewer approves. Configure at least two reviewers per environment.

### Plan job fails at "Checkov plan scan"

**Cause:** the plan violates policy. The run stops before approval by design.

**Fix:** open the job Summary for the failed checks. Fix them by PR, or [accept the finding](operations.md#accept-a-checkov-finding) with a reason.

### `Plan (<env>)` check never reported / PR stuck on "Expected — Waiting for status"

**Cause:** the required check names come from the bootstrap's environments, and the `pr-plan.yml` matrix is missing that environment.

**Fix:** make the matrix, `deploy.yml` and `destroy.yml` match the bootstrap's `environments`.

Don't add a `paths:` filter to `pr-plan.yml`. A PR outside the filter, such as a docs-only PR, would wait forever for the required checks, and because admins are included in branch protection, nobody could merge it.

## Bootstrap

### `ScopeLocked` / `cannot perform delete operation because following scope(s) are locked`

**Cause:** the `CanNotDelete` lock on the state storage account. It blocks deleting containers, for example when you remove an environment.

**Fix:**
1. Apply with `enable_state_delete_lock = false`.
2. Make the change.
3. Re-enable the lock.

A full `terraform destroy` removes the lock first on its own.

### `Insufficient privileges` / `AuthorizationFailed` on `azurerm_role_assignment` during bootstrap

**Cause:** the operator lacks Owner, or User Access Administrator, on one of the environment subscriptions.

### GitHub `403`/`404` on environments, variables or branch protection

**Cause:** the token isn't an admin on the repo, or the plan doesn't support the feature.
- Branch protection and required reviewers need a public repo or a paid plan.
- `gh auth token` needs the `repo` scope.
- Deleting a repo needs `delete_repo`: `gh auth refresh -s delete_repo`.

### `Resource precondition failed`: reviewer team without access, or `422 … Required reviewers must have at least one reviewer` (seen in testing)

**Cause:** a team in `reviewer_teams` has no access to the repository. GitHub silently drops it from the reviewers, then rejects the environment. The module now checks this at plan time; the 422 is what older versions showed.

**Fix:** give the team at least **Read** access in the repository's **Settings → Collaborators and teams**, then re-apply.

### `Storage account name already taken`

**Cause:** storage account names are global.

**Fix:** set `state_storage_account_name` on the module, or change `name_prefix`.

### The bootstrap plan wants to change things after a manual GitHub edit

**Cause:** environments, branch protection and `AZURE_ENVIRONMENTS` are owned by the bootstrap.

**Fix:** make changes in `terraform.tfvars`, not in the GitHub UI. Applying reverts manual edits.

## Workflow runs

### Warnings about Node.js 20 being deprecated

**Fix:** update the action majors in `.github/`. As of December 2026 the pipeline uses the Node 24 majors.

### Job named `inputs.destroy && 'Destroy' || 'Apply'`

**Cause:** an old version of `_terraform.yml`. GitHub doesn't evaluate name expressions on skipped jobs.

**Fix:** update to the current workflow, where the job is named `Apply`.
