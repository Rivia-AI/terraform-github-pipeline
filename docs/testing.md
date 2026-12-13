# Testing

## Static checks (every PR)

| Check | Tool |
|---|---|
| Formatting | `terraform fmt -check -recursive` |
| Configuration validity | `terraform validate` in every `modules/*`, `environments/*` and `bootstrap/` |
| Module unit tests | `terraform test` in every module with a `tests/` folder. The bootstrap module's tests use mock providers, so no cloud access is needed. They cover OIDC subjects, role scoping, GitHub settings and input validation. |
| Policy | Checkov static scan, plus a scan of each plan |
| Workflow syntax | `actionlint` (run locally; not in CI) |

Run them locally:

```bash
terraform fmt -check -recursive
for d in modules/*/ environments/*/ bootstrap/; do (cd "$d" && terraform init -backend=false -input=false >/dev/null && terraform validate); done
(cd modules/github-azure-pipeline && terraform test)
docker run --rm -v "$PWD:/repo:ro" -w /repo bridgecrew/checkov:3.4.14 -d . --config-file .checkov.yaml
actionlint
```

## End-to-end test

This is a live test of the whole pipeline in a throwaway repository, torn down afterwards. Run it after any change to the workflows, the actions or the bootstrap module, and before handing over to a client.

### Setup

1. **Create a throwaway repository** and push the branch under test as `main`:
   ```bash
   gh repo create <org>/tf-pipeline-test --public   # public if the org is on GitHub Free
   git remote add test git@github.com:<org>/tf-pipeline-test.git
   git push test <branch>:main
   ```
2. **Create `bootstrap/test.tfvars`.** It's git-ignored. Use test subscriptions, and settings that let one person drive the whole test:
   ```hcl
   github_owner          = "<org>"
   github_repository     = "tf-pipeline-test"
   state_subscription_id = "<dev subscription>"
   name_prefix           = "tfptest"
   location              = "eastus2"
   environments = {
     dev  = { subscription_id = "<dev subscription>",  reviewer_users = ["<you>"], prevent_self_review = false }
     prod = { subscription_id = "<prod-like subscription>", reviewer_users = ["<you>"], prevent_self_review = false }
   }
   branch_protection = { required_approving_review_count = 0 }
   ```
3. **Apply the bootstrap:**
   ```bash
   cd bootstrap
   export GITHUB_TOKEN="$(gh auth token)"
   terraform init
   terraform apply -var-file=test.tfvars
   ```

### Test cases

| # | Test | Steps | Expected |
|---|---|---|---|
| 1 | Bootstrap is idempotent | `terraform plan -var-file=test.tfvars` | No changes |
| 2 | OIDC subject matches | compare `terraform output oidc_subject_prefix` with `gh api repos/<org>/<repo>/actions/oidc/customization/sub` | Identical |
| 3 | Pre-bootstrap safety | the deploy run triggered by the initial push to `main` | Ends with the notice "Nothing deployed: … not been bootstrapped"; both environments skipped; touches nothing |
| 4 | PR checks | PR with a small change, e.g. a tag in dev tfvars | `Validate`, `Checkov`, `Plan (dev)`, `Plan (prod)` pass; plan comments posted; "No Terraform state exists yet" warning before the first deploy |
| 5 | Merge gate | merge the PR | Allowed only with green checks |
| 6 | Deploy with approval | watch **deploy** | dev: Plan → Checkov → waits; after approval, applies the saved plan; then prod the same; resources in the **correct subscriptions** |
| 7 | No-change run | run **deploy** manually | Plans succeed; both applies skipped; no approval requested |
| 8 | Destroy guard | **destroy** with `environment=prod`, `confirm=dev` | `Guard` fails; nothing planned |
| 9 | Rejection | **destroy** prod, reject at the gate | Run fails; resources still exist |
| 10 | Destroy | **destroy** dev, then prod, approve | Destroy plan lists only the expected resources; resources gone |
| 11 | Bootstrap teardown | `terraform destroy -var-file=test.tfvars` | All resources destroyed; lock removed first; no orphaned role assignments |

#### Extended cases

Run these before cases 10 and 11. They need client-like settings at first: in `test.tfvars`, give prod a team reviewer (`reviewer_teams = ["<team you're in>"]`), leave `prevent_self_review` at its default (`true`) for prod, and leave out `branch_protection`. Relax each setting only where the steps say so. Cases 20 and 21 need Storage Blob Data Contributor for yourself on the state resource group: grant it at the resource-group scope (the account's delete lock would block removing an assignment on the account), and remove it afterwards.

| # | Test | Steps | Expected |
|---|---|---|---|
| 12 | Module unit tests in CI | PR that touches `modules/` | `Validate` runs `terraform test`; all pass |
| 13 | Docs-only PR | PR changing only `docs/` | All required checks run and pass; merge allowed; no deploy starts |
| 14 | Checkov gate | PR adding a valid but insecure resource, e.g. a storage account with defaults | `Checkov` fails, `Plan` is skipped, merge refused |
| 15 | PR approval enforced | With 1 required approval: approve your own PR; merge; merge with `--admin` | All three refused. Then set `branch_protection = { required_approving_review_count = 0 }` and re-apply |
| 16 | Self-review blocked | Merge a change; at prod's gate, approve it yourself | Refused (`current_user_can_approve: false`, API returns 422) |
| 17 | Team reviewer needs access | Remove the team's access to the repository; plan the bootstrap | `Resource precondition failed` naming the team rule. Restore the access |
| 18 | Apply failure stops prod | PR with a dev change Terraform accepts but Azure rejects (tag name `bad<name`), plus a prod change | PR checks pass; dev apply fails; prod skipped; state lock released; resource unchanged |
| 19 | Recovery | PR reverting the dev change | dev: no changes, no approval; prod runs |
| 20 | Stale plan | While prod waits for approval, change prod's state locally (`terraform apply -var 'tags={x="y"}'`); then approve | `Saved plan is stale`; nothing changed |
| 21 | Lock wait and re-run | Hold prod's lock locally (`sleep 150 \| terraform apply` sits at the prompt); then **Re-run all jobs** on the stale run | Plan waits at "Acquiring state lock", continues when released; apply uses the **new** plan and corrects the local drift |
| 22 | Queue behaviour | Start **destroy** dev (it waits), then **deploy** twice | First deploy cancelled by the second; reject the destroy; second deploy runs |

### Teardown

```bash
cd bootstrap && terraform destroy -var-file=test.tfvars
rm -f test.tfvars terraform.tfstate terraform.tfstate.backup
git remote remove test
gh repo delete <org>/tf-pipeline-test --yes   # needs: gh auth refresh -s delete_repo
```

Check for leftovers:

```bash
az group list --subscription <id> --query "[?contains(name,'tfptest') || contains(name,'tfpipeline')]" -o table
az role assignment list --subscription <id> --query "[?principalName==''] | length(@)"
```

## Results

### 2026-12-10: Rivia-AI/tf-pipeline-test

**Setup:**
- dev → **Development** subscription;
- prod → **Staging** subscription;
- state in Development, in eastus2;
- Terraform 1.17.3, azurerm 5.16.0, github 6.13.0, Checkov 3.4.14.

| # | Result | Notes |
|---|---|---|
| 1 | ✅ | 36 resources created; re-plan showed no changes |
| 2 | ❌ → ✅ | **Bug found:** GitHub issued immutable subjects (`repo:Rivia-AI@151471746/tf-pipeline-test@1491077049:…`) and the module trusted name-based ones (`AADSTS700213`). Fixed with `oidc_subject_format` (default `immutable`). |
| 3 | ✅ | Clear "No Azure settings" error |
| 4 | ❌ → ✅ | **Bug found:** before the first deploy, the read-only PR identity couldn't create the initial state blob (403), which with branch protection deadlocks the first PR. Fixed: PR plans fall back to an empty state with a warning. |
| 5 | ✅ | |
| 6 | ✅ | `rg-tfpipeline-dev` created in Development, `rg-tfpipeline-prod` in Staging, each after reviewing its plan |
| 7 | ✅ | **Cosmetic bug found:** skipped apply jobs showed a raw expression as their name. Fixed with a static job name. |
| 8 | ✅ | "Confirmation 'dev' does not match environment 'prod'" |
| 9 | ✅ | Run failed at the gate; resource group still existed |
| 10 | ✅ | Each destroy plan: `0 to add, 0 to change, 1 to destroy`, the expected resource group only |
| 11 | ✅ | 36 destroyed; lock removed first (about 2 minutes); no orphaned role assignments in either subscription; GitHub environments, variable and branch protection removed |

All three bugs were fixed in commits `5cfe617` and `9243111`.

### 2026-12-10, round 2: extended cases

**Setup:** the same repository and subscriptions, starting from client-like settings:
- prod approved by the `developers` team, with `prevent_self_review = true`;
- 1 required PR approval.

| # | Result | Notes |
|---|---|---|
| setup | ❌ → ✅ | **Bug found:** the bootstrap failed with `422 Required reviewers must have at least one reviewer`. GitHub silently drops a reviewer team without repository access. Fixed with a plan-time precondition (case 17) in `f5de35b`. |
| 12 | ✅ | 12 unit tests passed in CI. A deliberate regression (PR identity given write access to state) was caught locally. |
| 13 | ✅ | Plans ran (empty-state fallback); merged; no deploy run |
| 14 | ✅ | 11 Checkov findings; merge refused. First attempt used `min_tls_version = "TLS1_0"`, which `terraform validate` already rejects in azurerm v5 |
| 15 | ✅ | "Can not approve your own pull request"; "At least 1 approving review is required" even with `--admin` |
| 16 | ✅ | 422 "No pending deployment requests to approve". **Observed:** after the bootstrap set prod's `prevent_self_review = false`, the same waiting run became approvable at once |
| 17 | ✅ | |
| 18 | ✅ | `InvalidTagNameCharacters` at apply; `prod` skipped; "Releasing state lock" logged; tags unchanged |
| 19 | ✅ | dev apply skipped. **Observed:** the first recovery run hung with prod's apply "Queued" and no approval possible (GitHub side). Cancelled it and ran **deploy** manually, which then worked |
| 20 | ✅ | `Error: Saved plan is stale`; resource group unchanged |
| 21 | ✅ | Plan waited 86 s for the lock; attempt 2 uploaded its artifact without conflict; apply used the fresh plan |
| 22 | ✅ | **Doc error found:** runs don't all queue: GitHub cancelled the pending deploy when the next was queued. Corrected the docs and workflow comment |
| 10 | ✅ | Both destroys: `1 to destroy`, the expected resource group only |
| 11 | ✅ | 36 destroyed; no resource groups or orphaned role assignments left in either subscription; no GitHub environments, variables or branch protection left |

### 2026-12-11, round 3: a realistic workload

A test module through the full pipeline, in dev (Development) and prod (Staging). It contained a Log Analytics workspace, a virtual network with a subnet and network security group, a Key Vault (RBAC mode), and a storage account with shared keys and local users disabled. It also had a managed identity with Storage Blob Data Reader on the storage account. Bootstrap defaults were used, so the deploy role was Contributor only. Staging had only `Microsoft.KeyVault` registered.

| Step | Result | Notes |
|---|---|---|
| PR checks | ❌ → ✅ | Static Checkov passed, but the **plan scan** found `CKV_AZURE_244`: local users are enabled by default, which only shows in the plan. Fixed in the workload (`local_user_enabled = false`). Skip comments inside the module were honoured by the plan scan. |
| dev apply | ❌ partial | 10 of 11 created; the role assignment failed with `AuthorizationFailed` (Contributor can't assign roles) |
| Fix and re-run | ✅ | Bootstrap: deploy roles `Contributor` + `Role Based Access Control Administrator`. New dev plan: `1 to add`, the role assignment only |
| prod apply | ❌ partial | Resource group and Key Vault created; five resources failed with `MissingSubscriptionRegistration` |
| Fix and re-run | ✅ | Registered the four providers; dev skipped (no changes); prod plan created the 8 missing resources |
| Verify | ✅ | Every resource in the right subscription; storage: shared keys off, local users off, TLS 1.2, no public blobs; role assignments in place |
| No-change run | ✅ | Both applies skipped: no perpetual diffs. The read-only plan identity can refresh storage accounts with shared keys disabled, so no extra provider settings are needed |
| Destroy | ✅ | Both environments removed; Key Vaults purged, none left soft-deleted |
| Teardown | ✅ | Bootstrap: 38 destroyed. Azure had created `NetworkWatcherRG` itself; deleted it and unregistered the providers to restore Staging. No orphaned role assignments |

**Known cosmetic issue:** when `Validate` or `Checkov` fails, the skipped plan job appears as `Plan (${{ matrix.environment }})`. GitHub doesn't evaluate names of skipped matrix jobs. It has no effect on gating: the required `Plan (<env>)` checks never report, so the merge stays blocked.

### 2026-12-13, round 4: adding and removing an environment

**Setup:** a new Rivia-AI/tf-pipeline-test, bootstrapped with dev (Development) and prod (Staging), both deployed once. Then a `test` environment (Development) was added and removed by following [Operations](operations.md). Terraform 1.17.3.

| Step | Result | Notes |
|---|---|---|
| Add: code and workflows | ❌ → ✅ | **Doc gaps found:** the copied `backend.tf` kept `key = "dev.tfstate"`. Harmless, since each environment has its own container, but misleading; the steps now say to change it. The `deploy.yml` snippet lacked the `vars.AZURE_ENVIRONMENTS != ''` condition the other jobs have; added |
| Add: bootstrap | ✅ | `15 to add, 2 to change, 0 to destroy`: the variable and the required checks changed; dev and prod untouched |
| Add: PR and deploy | ✅ | `Plan (test)` required and passed (`1 to add`); after merge, only test applied, after approval; dev and prod skipped with no approval |
| Remove: destroy | ✅ | `rg-tfpipeline-test` removed |
| Remove: merge before bootstrap | ❌ → ✅ | **Doc error found:** the documented order (merge, then bootstrap) deadlocks: the PR no longer reports the still-required `Plan (test)`, so the merge is refused without `--admin`. Corrected: re-apply the bootstrap first, then merge |
| Remove: bootstrap (lock off, remove, lock on) | ✅ | `15 to destroy`, exactly what the add created; re-plan clean |
| Remove: merge and deploy | ✅ | PR mergeable at once; deploy ran dev and prod with no changes |
| Leftovers | ✅ | No test identities, container, GitHub environment, variable entry or orphaned role assignments |
| Teardown | ✅ | 36 destroyed; repository deleted; no resource groups or orphaned role assignments in either subscription |

## Accepted risks

Decided 2026-12-13: testing is done by one person, in an organization on GitHub Free. These two can't be tested in that setup, so the first client run is their test. [Client onboarding](client-onboarding.md#5-first-change-end-to-end) includes the checks.

| Risk | Why it's accepted | Checked at the first client run |
|---|---|---|
| A second person approving | The refusals were tested: you can't approve your own PR or deployment (cases 15 and 16). A different person's approval going through is standard GitHub behaviour the pipeline doesn't change. | A client reviewer, not the PR's author, approves the PR and the prod deployment |
| Private repository on GitHub Team or Enterprise | GitHub Free doesn't enforce required reviewers on private repositories, so it can't be tested without changing the organization's plan. The workflows are the same on every plan; what changes is that logs and plan artifacts are private and the reviewer rules apply. | The repository is private; the approval gates hold; an anonymous browser can't open the run logs |

## Not yet covered

These have not been tested live. Do them, or accept the risk, before relying on the pipeline for a client.

| Gap | Why it matters | How to close it |
|---|---|---|
| Azure Policy and network restrictions | Round 3 deployed a realistic workload, but into subscriptions without deny policies. A client policy that denies public network access would block the state account and resources like the test workload's. | Check the client's Azure Policy assignments before bootstrapping |
| Provider and Terraform upgrades | Lock file updates through a PR not exercised. | Next provider release |
| Name-based OIDC subjects, custom `deploy_scope` and roles, audit logs | Covered by unit tests only, not live. | Live test if a client needs them |
| Approval after the 7-day artifact retention | Expected to fail safely at the download step. | Documented; not worth waiting 7 days to test |
| **Re-run failed jobs** after a stale plan | Expected to fail again with the same stale plan. | Documented as "don't"; low risk |
| Pull requests from forks | Fork PRs get no OIDC token, so `Plan` fails. Expected for an internal infrastructure repository. | Don't accept fork PRs |

