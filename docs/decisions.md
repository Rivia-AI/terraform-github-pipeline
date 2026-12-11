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
- **Decision:** use user-assigned managed identities with federated credentials. They're ordinary Azure resources, so the bootstrap only needs Azure Owner rights.
- **Consequences:**
  - No Entra admin is involved.
  - The identities live in the state resource group and are deleted with it.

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
- **Decision:** each `environments/<env>/` is an independent root with its own state. Every merge plans every environment, and no-change environments skip approval.
- **Alternatives:**
  - Workspaces: less visible per-environment configuration.
  - A single root with per-environment tfvars: environments can't diverge.
- **Consequences:**
  - Some duplicated wiring between environment folders.
  - Environments can be promoted one at a time.

## 6. Bootstrap as a Terraform module (replacing a bash script)

- **Context:** the setup must be repeatable for each client and reviewable.
- **Decision:** `modules/github-azure-pipeline` (applied through `bootstrap/`) manages the Azure state storage, identities and roles, plus the GitHub settings. The workflow files ship as a template repository; the module doesn't create the repo or its files.
- **Consequences:**
  - The bootstrap has its own small state: local by default, and can be migrated.
  - GitHub settings managed by it must not be edited by hand.

## 7. No client-specific values in the repository

- **Decision:**
  - The backend is a partial configuration: only `key` and `use_azuread_auth`.
  - Every client value (tenant, subscriptions, client IDs, state account and container) lives in one repository variable, `AZURE_ENVIRONMENTS`, written by the bootstrap.
- **Consequences:**
  - The template moves between clients unchanged.
  - Local `init` needs `-backend-config` flags; the bootstrap outputs them.

## 8. Immutable OIDC subjects by default

- **Context:** the live test showed that GitHub issues immutable subjects for new repositories: `repo:<owner>@<owner_id>/<repo>@<repo_id>`.
- **Decision:** the module builds the immutable form by default, from the repository and owner IDs. `oidc_subject_format = "name"` and `oidc_subject_prefix` cover older repositories and custom templates. The `oidc_subject_prefix` output is there so it can be compared with the API.
- **Consequences:**
  - A deleted-and-recreated or transferred repository can't inherit access; it needs a bootstrap re-apply.
  - Checking the prefix is a step in onboarding.

## 9. PR plans tolerate a missing state

- **Context:** before an environment's first deploy there's no state blob. The read-only PR identity can't create it, and branch protection requires `Plan (<env>)` to pass. That deadlocks the first PR.
- **Decision:** in PR plans only, when `init` fails because the state blob doesn't exist, plan against an empty local state and show a warning. Post-merge plans, which have state write access, create the real state.
- **Alternatives:**
  - Giving the PR identity state write access: a PR could tamper with state.
  - Having the bootstrap write empty state blobs: needs data-plane rights for the operator.

## 10. Checkov at three points, failing before approval

- **Decision:** scan in three places:
  1. a static scan of the code, as a required check;
  2. each speculative plan, on PRs;
  3. each saved plan, before approval is requested.
  
  Findings are accepted only inline, with a reason. The image is pinned by digest.
- **Consequences:** approvers are never asked to approve a plan that breaks policy.

## 11. azurerm provider v5

- **Context:** v5 was current when the bootstrap module was built (December 2026).
- **Decision:** `~> 5.0` everywhere.
- **Consequences:**
  - No automatic resource-provider registration (`resource_provider_registrations` now defaults to `none`), which suits Reader-only plan identities.
  - Storage container IDs are resource-manager IDs, so per-container RBAC is simple.
  - Required resource providers have to be registered once per subscription.
