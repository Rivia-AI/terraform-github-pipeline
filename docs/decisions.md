# Design decisions

Short records of the main decisions: the context, the choice and its consequences.

## 1. Plan on PR, re-plan and approve after merge

- **Context:** reviewers must see the change before it's applied, but by merge time `main` or the live infrastructure may have changed since the PR's plan.
- **Decision:**
  - PRs get a speculative plan, for code review.
  - After merge, a fresh plan is made per environment and saved. A person approves it through a GitHub environment, and the apply job runs exactly that saved plan.
- **Alternatives:**
  - Applying `-auto-approve` on merge: no human review of the actual plan.
  - Apply-before-merge tools such as Atlantis or Spacelift: need extra infrastructure and PR-lock coordination.
- **Consequences:**
  - Two plans per change.
  - Stale plans are rejected by Terraform rather than applied.
  - Approval happens in the Actions run, not on the PR.

## 2. GitHub Actions + GitHub environments as the approval gate

- **Context:** the requirement was "GitHub only", with a manual approval before apply.
- **Decision:** use required reviewers on GitHub environments, with deployments restricted to `main`.
- **Consequences:**
  - The GitHub approval screen doesn't show the plan; approvers read it in the run Summary.
  - Private repositories need GitHub Team or Enterprise.

## 3. OIDC with user-assigned managed identities (not app registrations)

- **Context:** no long-lived secrets. Clients often restrict who can create Entra ID app registrations.
- **Decision:** use user-assigned managed identities with federated credentials. They're ordinary Azure resources, so whoever applies the foundation and tfpipeline folders only needs Azure Owner rights.
- **Consequences:**
  - No Entra admin is involved.
  - The identities live in the foundation's state resource group, created by each tfpipeline. Destroy the tfpipeline folders before the foundation.

## 4. Three identities per environment, one OIDC subject each

- **Context:** one identity for everything would let any PR (which can edit workflows) obtain write access.
- **Decision:** separate identities:
  - `pr`: Reader and read-only state;
  - `plan`: Reader and state write for locking;
  - `deploy`: write access, trusting only `environment:<env>`.
  
  Each environment has its own set, scoped to its own subscription and state container.
- **Consequences:**
  - 3 identities per environment.
  - PR plans can't lock state, so they use `-lock=false` and need the first-run fallback (decision 9).

## 5. One Terraform root per environment, shared modules

- **Context:** the team's convention is flat branching (feature → main), with each environment's lifecycle in its own folder and reusable code in `modules/`.
- **Decision:** each `environments/<env>/azure/` is an independent root with its own state. Each environment has its own pipeline (`deploy-<env>`), triggered by changes to its own folder, and optionally by `modules/` (`deploy_on_module_changes`).
- **Alternatives:**
  - Workspaces: less visible per-environment configuration.
  - A single root with per-environment tfvars: environments can't diverge.
  - One deploy workflow running every environment in order (the first design): every merge planned every environment, and environment names were hard-coded in the workflows.
- **Consequences:**
  - Some duplicated wiring between environment folders.
  - Environments are promoted one at a time, by changing the next environment's folder.
  - A `modules/` change reaches an environment with `deploy_on_module_changes = false` only when its folder changes or its pipeline is run by hand.

## 6. A provisioner, a template, and a module per environment

- **Context:** the first design shipped the bootstrap module inside every client repository (a copy of this one), with all environments in one bootstrap apply. Client repositories then held setup code that had nothing to do with their infrastructure, the repository had to be created and pushed by hand, and adding an environment meant editing several workflows.
- **Decision:**
  - **Template** (`terraform-pipeline-template`): what a client repository contains: the shared workflows, the actions, an example module. No environments, no setup code.
  - **Foundation** (`modules/foundation`, applied from `bootstrap/` here, once per client): creates the repository from the template, the shared state storage, the deploy-branch ruleset, and the first environments' folders.
  - **`environment-pipeline`** (called from `environments/<env>/tfpipeline/` in the client repository): one environment's identities, roles, state container, GitHub environment, approvers, settings variable and required check.
- **Consequences:**
  - The client repository is created with the pipeline in place, in one apply.
  - Everything about an environment lives in its folder: `tfpipeline/` (its pipeline) and `azure/` (its infrastructure). Adding one is a copy of a folder, not an edit of shared workflows.
  - Environment names are free: the workflows find environments from their folders.
  - Clients fetch the module from this repository, so it must stay readable to them.

## 7. Per-environment settings variables

- **Decision:**
  - The infrastructure backend is a partial configuration: only `key` and `use_azuread_auth`.
  - Each environment's client values (tenant, subscription, client IDs, state account and container) live in its own repository variable, `AZURE_ENV_<ENV>`, written by its tfpipeline. The first design used one `AZURE_ENVIRONMENTS` variable for all environments, which a per-environment state couldn't own.
- **Consequences:**
  - Each tfpipeline state owns exactly its environment's variable.
  - The workflows compute the variable name from the environment name (upper case, hyphens as underscores).
  - Local `init` needs `-backend-config` flags; the tfpipeline output `local_init_command` gives them.

## 8. Immutable OIDC subjects by default

- **Context:** the live test showed that GitHub issues immutable subjects for new repositories: `repo:<owner>@<owner_id>/<repo>@<repo_id>`.
- **Decision:** the module builds the immutable form by default, from the repository and owner IDs. `oidc_subject_format = "name"` and `oidc_subject_prefix` cover older repositories and custom templates. The `oidc_subject_prefix` output is there so it can be compared with the API.
- **Consequences:**
  - A deleted-and-recreated or transferred repository can't inherit access; each tfpipeline needs a re-apply.
  - Checking the prefix is a step in onboarding.

## 9. PR plans tolerate a missing state

- **Context:** before an environment's first deploy there's no state blob. The read-only PR identity can't create it, and the ruleset requires `Plan (<env>)` to pass. That deadlocks the first PR.
- **Decision:** in PR plans only, when `init` fails because the state blob doesn't exist, plan against an empty local state and show a warning. Post-merge plans, which have state write access, create the real state.
- **Alternatives:**
  - Giving the PR identity state write access: a PR could tamper with state.
  - Having the tfpipeline write empty state blobs: needs data-plane rights for the admin.

## 10. Checkov at three points, failing before approval

- **Decision:** scan in three places:
  1. a static scan of the code, as a required check;
  2. each speculative plan, on PRs;
  3. each saved plan, before approval is requested.
  
  Findings are accepted only inline, with a reason. The image is pinned by digest.
- **Consequences:** approvers are never asked to approve a plan that breaks policy.

## 11. azurerm provider v5

- **Context:** v5 was current when the modules were built (December 2026).
- **Decision:** `~> 5.0` everywhere.
- **Consequences:**
  - No automatic resource-provider registration (`resource_provider_registrations` now defaults to `none`), which suits Reader-only plan identities.
  - Storage container IDs are resource-manager IDs, so per-container RBAC is simple.
  - Required resource providers have to be registered once per subscription.

## 12. Rulesets instead of branch protection

- **Context:** each environment's tfpipeline must add its own required check (`Plan (<env>)`) without owning the rules every PR shares. Classic branch protection is one object per branch, so only one state could own it.
- **Decision:** repository rulesets. The foundation owns `deploy-branch` (PR approvals, `Validate`, `Checkov`, no deletion or force-push); each environment owns `plan-<env>`. No ruleset has bypass actors, so admins follow the rules, as `enforce_admins` did before.
- **Consequences:**
  - Adding or removing an environment adds or removes its required check in the same apply. The round 4 deadlock (a PR waiting for a check of an environment it removed) can't happen in the same way.
  - Rulesets have the same plan limits as branch protection: a public repository, or GitHub Team/Enterprise.

## 13. tfpipeline folders are applied by an admin, never by the pipeline

- **Context:** the tfpipeline creates identities, assigns roles and sets approvers. Whoever applies it needs Azure Owner-level rights and GitHub admin.
- **Decision:** an admin applies each tfpipeline folder from their own machine, with `az login` and their own GitHub token. No pipeline identity gets those rights.
- **Alternatives:** applying tfpipeline from a workflow: anyone who can merge could then grant themselves any role or remove the approval gate.
- **Consequences:**
  - Changes to a tfpipeline folder are applied from the PR branch, before merging. Until then the repository can show settings that aren't live.
  - The foundation grants the admins (`pipeline_admins`) access to the tfpipeline state container.

## 14. The module is pinned to a commit

- **Context:** client repositories call `environment-pipeline` from this repository. In the live test, Checkov failed the first PR because the source was a branch (`CKV_TF_1`, `CKV_TF_2`). A tag passes `CKV_TF_2` but not `CKV_TF_1`, and a tag can be moved to other code.
- **Decision:** the source is `?ref=<commit>`, with the release tag as a comment. The foundation takes both (`environment_module`) and rejects anything that isn't a 40-character hash.
- **Consequences:**
  - A client runs exactly the code they reviewed, until they change the pin in a PR.
  - A commit can't contain its own hash, so the foundation can't default to the release it belongs to: the operator passes `git rev-parse <tag>`.

## 15. Generated files are created once

- **Decision:** the foundation commits the first environments' files (pipeline, tfpipeline, azure starter) before the ruleset exists, with `[skip ci]`, and ignores later changes to them. Environments added later get their pipeline file from the `deploy_workflow` output, committed in a PR.
- **Alternatives:** keeping the files managed by the foundation: later commits would be refused by the ruleset (no bypass), or need a bypass for admins.
- **Consequences:**
  - The files are the client's from the first commit. The foundation's `environments` input only matters on the first apply.
  - The foundation's commits start no pipeline runs.

## 16. The repository is archived on destroy

- **Decision:** `archive_on_destroy = true` on the repository the foundation creates.
- **Consequences:** destroying the foundation can't lose the client's code. Deleting the repository is a separate, deliberate step. Confirmed in testing.

