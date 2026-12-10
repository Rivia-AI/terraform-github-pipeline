# Testing

## Static checks (every PR)

| Check | Tool |
|---|---|
| Formatting | `terraform fmt -check -recursive` |
| Configuration validity | `terraform validate` in every `modules/*`, `environments/*` and `bootstrap/` |
| Policy | Checkov static scan, plus a scan of each plan |
| Workflow syntax | `actionlint` (run locally; not in CI) |

Run them locally:

```bash
terraform fmt -check -recursive
for d in modules/*/ environments/*/ bootstrap/; do (cd "$d" && terraform init -backend=false -input=false >/dev/null && terraform validate); done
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
| 3 | Pre-bootstrap safety | the deploy run triggered by the initial push to `main` | Fails with "No Azure settings…" and touches nothing |
| 4 | PR checks | PR with a small change, e.g. a tag in dev tfvars | `Validate`, `Checkov`, `Plan (dev)`, `Plan (prod)` pass; plan comments posted; "No Terraform state exists yet" warning before the first deploy |
| 5 | Merge gate | merge the PR | Allowed only with green checks |
| 6 | Deploy with approval | watch **deploy** | dev: Plan → Checkov → waits; after approval, applies the saved plan; then prod the same; resources in the **correct subscriptions** |
| 7 | No-change run | run **deploy** manually | Plans succeed; both applies skipped; no approval requested |
| 8 | Destroy guard | **destroy** with `environment=prod`, `confirm=dev` | `Guard` fails; nothing planned |
| 9 | Rejection | **destroy** prod, reject at the gate | Run fails; resources still exist |
| 10 | Destroy | **destroy** dev, then prod, approve | Destroy plan lists only the expected resources; resources gone |
| 11 | Bootstrap teardown | `terraform destroy -var-file=test.tfvars` | All resources destroyed; lock removed first; no orphaned role assignments |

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
