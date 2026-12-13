# Security

## Principles

1. **No stored credentials.** Azure access uses GitHub OIDC tokens, which last minutes and are issued per job. There are no client secrets or certificates anywhere, so there's nothing to rotate or leak.
2. **Least privilege per stage.** Each stage gets the narrowest identity that can do its job:
   - read-only for PRs;
   - read plus a state lock for post-merge plans;
   - write access only after human approval.
3. **Environment isolation.** Each environment has its own identities, subscription, state container, pipeline and approvers, with no cross-environment roles.
4. **What is approved is what is applied.** Approvers review a saved plan, and only that plan file can be applied.
5. **Policy before approval.** Checkov must pass on the code and on the plan before anyone is asked to approve.
6. **The pipeline can't change its own permissions.** Identities, roles, approvers and required checks are created by the tfpipeline folders, which an admin applies with their own credentials. The pipeline never applies them.

## Controls

| Risk | Control |
|---|---|
| Leaked long-lived cloud credentials | None exist: OIDC federation to managed identities only. |
| PR modifies workflows to get write access | The PR job's token subject is `…:pull_request`, which only the `pr` identity trusts (Reader + read-only state). Write identities trust only `…:environment:<env>`. |
| PR edits a tfpipeline folder to grant itself rights | The pipeline never applies tfpipeline folders: no pipeline identity can create identities, assign roles outside its environment or change GitHub settings. An admin applies the change after it has been reviewed. |
| Deploying from an unreviewed branch | GitHub environments only accept deployments from `main`; `main` requires a PR, review and passing checks (rulesets); deploy and destroy workflows also refuse to run from any other ref. |
| Unreviewed apply | Every apply and destroy waits for a required reviewer on the environment. With `prevent_self_review`, the person who triggered the run can't approve it. |
| Applying something other than what was reviewed | The apply runs the saved plan artifact from the same run. Terraform rejects stale plans. The artifact is checked against its digest on download. |
| Policy violations reaching approval | Checkov scans the code and each plan. Findings fail the job before approval is requested. |
| Dev pipeline affecting prod | Dev identities have no roles on prod's subscription or state container. Each environment has its own pipeline, trigger and approvers. |
| Accidental destroy | Manual dispatch from `main` only, the environment name typed twice, the destroy plan reviewed and approved. `prevent_destroy` is recommended on critical resources. |
| Losing the client's code | Destroying the foundation **archives** the repository instead of deleting it. |
| State tampering or loss | Entra ID-only access (shared keys disabled), RBAC per container, versioning, soft delete, `CanNotDelete` lock, optional audit logs. |
| Concurrent applies corrupting state | Workflow concurrency group per environment plus Terraform state locking (blob lease). |
| Supply chain: CI tooling | Actions pinned to major versions, Checkov image pinned by digest, provider versions pinned by committed lock files. |
| Supply chain: the `environment-pipeline` module | Client repositories call it pinned to a commit hash, which can't be moved (Checkov `CKV_TF_1` enforces this). Upgrades are a reviewed PR. |
| Force-push or branch deletion | Blocked by the `deploy-branch` ruleset, which has no bypass actors, so admins included. |

## Who can do what

| Actor | Can | Cannot |
|---|---|---|
| Anyone opening a PR **from a fork** | Run Validate/Checkov | Get an OIDC token: GitHub doesn't issue `id-token` to fork PRs. In public repos, first-time contributors' runs also need maintainer approval. |
| Repository **writer** (can push branches) | Run PR plans: Reader on the environment subscriptions and **read access to Terraform state** | Write to Azure or state; merge without review and checks; deploy |
| PR **reviewer** | Approve merges to `main` | Deploy; merging only starts plans |
| Environment **approver** | Approve applies and destroys of reviewed plans | Change what the plan contains |
| Repository **admin** | Change repository settings by hand (the next apply of the foundation or tfpipeline reverts the ones they manage) | Bypass the rulesets |
| **Pipeline admin** (applies tfpipeline folders: Azure Owner on the subscriptions, GitHub admin) | Everything an environment's tfpipeline manages: identities, roles, approvers, required check | — |
| **Foundation operator** (us) | The repository, the state storage, the deploy-branch ruleset | — |

## Residual risks and recommendations

- **Terraform state can contain secrets.** Anyone with write access to the repository can read state through a PR plan. They could also read the plan output, but Terraform redacts values marked `sensitive`.
  - Don't put secrets in state when it can be avoided. Generate them in Key Vault, or use managed identities.
  - Mark sensitive variables and outputs `sensitive = true`.
  - Limit write access to the repository.
- **Plan artifacts contain unredacted values.** The saved plan file (`tfplan`) is kept for 7 days.
  - **In a public repository**, artifacts and logs can be downloaded by anyone. **Use a private repository for client work** (the foundation's default), which needs GitHub Team or Enterprise for approvals and rulesets.
- **Post-merge plans run merged code with the `plan` identity** (Reader + state write) **before approval.** Terraform can run code during a plan, through `external` data sources and provider plugins. That code has already been through PR review and passed Checkov, so PR review is the control here. Keep `required_approving_review_count ≥ 1` and limit who can merge.
- **A merged tfpipeline change isn't applied until an admin applies it.** The repository can show settings that aren't live yet. Apply tfpipeline changes from the PR branch before merging, and re-plan the folders now and then to catch drift.
- **The deploy identity is broad by default:** Contributor on the whole subscription. Narrow it per environment with `deploy_scope` (e.g. a resource group) and `deploy_role_definition_names` where the client's workload allows.
- **Actions are pinned to major tags, not commit SHAs.** For stricter supply-chain requirements, pin every `uses:` to a full SHA and let Dependabot update them.
- **The state storage account has a public endpoint,** because GitHub-hosted runners need it. Access still requires Entra ID and RBAC. For private networking, use self-hosted runners in the client's virtual network, and add a private endpoint and firewall to the state account.
- **Approvals can be self-approved if `prevent_self_review = false`.** That setting is only meant for single-person testing.
- **Repository admins can change the approval rules, and changes apply to runs already waiting.** In testing, turning off `prevent_self_review` let the person who triggered a waiting run approve it straight away. Keep the number of repository admins small, and keep the tfpipeline folders as the only way rules change. A re-plan shows any manual edit as drift.
- **This repository must stay readable to client admins and runners,** because they fetch `environment-pipeline` from it. Anyone who can push to it can publish a new commit, but clients only run commits they pin.

## Policy: Checkov

| Where | Scans | Fails |
|---|---|---|
| Client PR: `Checkov` job (required check) | all Terraform (`environments/*/azure`, `environments/*/tfpipeline`, `modules`) and the GitHub workflows | the PR |
| Client PR: inside `Plan (<env>)` | each environment's speculative plan (resolved values) | the PR |
| Client deploy: `<env> / Plan` | the saved plan, before approval | the run, before an approval is requested |
| This repository: `ci.yml` | the modules and the bootstrap | the PR |

Destroy plans are not scanned, since they create nothing.

### Accepted findings

Each accepted finding is suppressed on the resource, with a reason, except the one repo-wide skip:

| Check | Where | Reason |
|---|---|---|
| `CKV_GHA_7` | `.checkov.yaml` (repo-wide, both repositories) | SLSA build-provenance rule ("workflow_dispatch inputs must be empty"). The destroy workflow's environment and confirmation inputs are intentional. |
| `CKV_AZURE_59`, `CKV2_AZURE_33` | state storage account | Public endpoint needed by GitHub-hosted runners; access is Entra ID only. |
| `CKV2_AZURE_1` | state storage account | Microsoft-managed keys with infrastructure encryption are sufficient for state. |
| `CKV_AZURE_33` | state storage account | The queue service isn't used. |
| `CKV2_AZURE_41` | state storage account | Shared keys are disabled, so no SAS tokens can be issued. |
| `CKV_AZURE_206` | state storage account | Replication is an input (default ZRS). |
| `CKV2_AZURE_21` | state containers | Blob audit logging is configured at account level via `state_log_analytics_workspace_id`. |
| `CKV_GIT_1` | the client repository | Visibility is an input (`private` by default). |

`CKV_TF_1` (module sources pinned to a commit) is **not** accepted: it's why tfpipeline folders pin `environment-pipeline` to a commit.

## Reporting

Report security issues with the pipeline privately to the repository owners, not in a public issue.
