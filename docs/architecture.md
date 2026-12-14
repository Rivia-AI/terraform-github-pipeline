# Architecture

## Overview

```mermaid
flowchart LR
  subgraph prov["terraform-github-pipeline (provisioner)"]
    boot[bootstrap/ → foundation]
    envmod[modules/environment-pipeline]
  end
  subgraph client["client repository (from the template)"]
    tfp["environments/&lt;env&gt;/tfpipeline"]
    az["environments/&lt;env&gt;/azure"]
    wf[".github/workflows<br/>pr-plan, deploy-&lt;env&gt;, destroy, _terraform"]
  end
  boot -->|creates repo, state storage,<br/>ruleset, first env files| client
  tfp -->|module call, pinned commit| envmod
  admin[Admin] -->|terraform apply| tfp
  tfp -->|identities, roles, container,<br/>GitHub environment, variable, check| azure[(Azure + GitHub settings)]
  eng[Engineer] -->|PR| wf
  wf -->|OIDC| azure
  wf -->|deploys| az
```

There are four parts:

1. **The template** (`Rivia-AI/terraform-pipeline-template`): the shared workflows (`pr-plan.yml`, `_terraform.yml`, `destroy.yml`), the composite actions, `.checkov.yaml`, an example module and the client-facing docs. It has no environments.
2. **The foundation** (`bootstrap/` → `modules/foundation`), applied once per client by us. It creates the client's repository from the template and everything shared by its environments, and commits the first environments' files.
3. **Each environment's tfpipeline** (`environments/<env>/tfpipeline/` in the client's repository), applied by an admin. It calls `modules/environment-pipeline` from this repository, pinned to a commit, and creates everything that belongs to that one environment.
4. **The workflows** in the client's repository, which run every change through validation, policy checks, planning, human approval and apply.

## What each part creates

| | Foundation (once) | `environment-pipeline` (per environment) |
|---|---|---|
| **GitHub** | the repository, from the template (private by default; archived on destroy); vulnerability alerts; `team_access`; the `deploy-branch` ruleset (PR approvals, `Validate`, `Checkov`, no deletion or force-push, no bypass) | the GitHub environment (reviewers, `prevent_self_review`, wait timer, deployments only from `main`); the `AZURE_ENV_<ENV>` variable; the `plan-<env>` ruleset requiring `Plan (<env>)` |
| **Azure** | `rg-<prefix>-tfstate`; the state storage account (Entra ID only, versioning, soft delete, `CanNotDelete` lock, optional audit logs); container `tfstate-pipeline`; Storage Blob Data Contributor on it for the runner and `pipeline_admins` | three managed identities with federated credentials (in the foundation's resource group); their roles in the environment's subscription; container `tfstate-<env>` |
| **Files** | for each starting environment: `.github/workflows/deploy-<env>.yml`, `environments/<env>/tfpipeline/*`, `environments/<env>/azure/*` | output `deploy_workflow`: the pipeline file, for environments added later |

The foundation's files are committed before the ruleset exists, with `[skip ci]` in the commit message so they start no runs. They're created once: from then on they belong to the client's repository and change there, through PRs.

## Client repository layout

```
environments/
  <env>/
    tfpipeline/                   calls environment-pipeline; applied by an admin (state: pipeline-<env>.tfstate)
    azure/                        the environment's Terraform; deployed by deploy-<env> (state: <env>.tfstate)
modules/                          the client's reusable modules
.github/workflows/
  pr-plan.yml                     PR checks
  deploy-<env>.yml                one per environment: merge → plan/approve/apply
  destroy.yml                     manual destroy of any environment
  _terraform.yml                  shared plan → approve → apply unit (workflow_call)
.github/actions/
  terraform-init/                 install Terraform + init with the right backend
  checkov/                        pinned Checkov scan + run summary
.checkov.yaml                     Checkov config
```

Branching is flat: `feature/*` → PR → `main`. Each `environments/<env>/azure` is an independent root with its own state. Each environment is promoted on its own: a change to `environments/qa/azure` deploys qa only.

GitHub only runs workflows from `.github/workflows/`, so each environment's pipeline file lives there rather than in its folder.

## Change lifecycle

```mermaid
sequenceDiagram
  actor Eng as Engineer
  actor Rev as Approver
  participant GH as GitHub Actions
  participant AZ as Azure

  Eng->>GH: open PR
  GH->>GH: fmt + validate, Checkov static scan
  GH->>AZ: speculative plan per environment (pr identity, read-only, no lock)
  GH->>GH: Checkov scan of each plan
  GH-->>Eng: plan comment on PR + required checks
  Eng->>GH: merge (ruleset: checks green, up to date, approved)
  Note over GH: deploy-<env> starts for each environment whose folder changed
  GH->>AZ: plan, saved as artifact (plan identity, locks state)
  GH->>GH: Checkov plan scan (fails the run before approval)
  alt plan has changes
    GH-->>Rev: "Waiting for review" (plan in run Summary)
    Rev->>GH: approve
    GH->>AZ: apply saved plan (deploy identity)
  else no changes
    GH->>GH: apply skipped, no approval requested
  end
```

Key properties:
- **The approved plan is the applied plan.** The apply job downloads the plan file made in the same run and applies it. If state changed in between, Terraform rejects the plan as stale and changes nothing.
- **Each environment has its own trigger.** `deploy-<env>` runs on a push to `main` that changes `environments/<env>/azure/`. With `deploy_on_module_changes = true`, a change to `modules/` also runs it. It can always be run by hand.
- **PRs plan every environment.** The environments are found from the `environments/*/tfpipeline` folders, so `pr-plan.yml` never needs editing.
- **Serialisation per environment:** an environment's deploy and destroy runs share the concurrency group `terraform-<env>`, and a running run is never cancelled. A run waiting for approval holds the slot. GitHub keeps only **one** pending run per group: a newer run cancels the one already pending. Different environments run independently.

### Workflows

| Workflow | Trigger | Jobs |
|---|---|---|
| `pr-plan.yml` | every PR to `main` (no path filter, because its checks are required) | `Validate` (fmt, validate every module, `environments/*/azure` and `environments/*/tfpipeline`, module tests), `Checkov`, `Environments` (lists the environments), `Plan (<env>)` per environment |
| `deploy-<env>.yml` | push to `main` touching `environments/<env>/azure/` (and `modules/` if `deploy_on_module_changes`), or manual | `Guard` (must be `main`), then `<env> / Plan` and `<env> / Apply` |
| `destroy.yml` | manual: type the environment and confirm it | `Guard` (must be `main`, folder and `AZURE_ENV_<ENV>` must exist, confirmation must match), `<env> / Plan` (destroy), `<env> / Apply` |
| `_terraform.yml` | called by deploy and destroy, with `environment` and `config_variable` | `Plan` (plan, publish, Checkov, upload) → `Apply` (environment-gated) |

## Azure identity model

The pipeline never stores a credential. Each job asks GitHub for a short-lived OIDC token. Azure exchanges it for an access token only if the token's **subject** matches a federated credential on one of the pipeline's managed identities.

Each environment has three user-assigned managed identities, and each trusts **exactly one** subject:

| Identity | Trusted subject | Used by | Azure roles |
|---|---|---|---|
| `id-<prefix>-<env>-pr` | `<prefix>:pull_request` | PR speculative plans | Reader on the environment's subscription; **Storage Blob Data Reader** on `tfstate-<env>` |
| `id-<prefix>-<env>-plan` | `<prefix>:ref:refs/heads/main` | post-merge plans, before approval | Reader on the environment's subscription; Storage Blob Data Contributor on `tfstate-<env>` (needed to lock state) |
| `id-<prefix>-<env>-deploy` | `<prefix>:environment:<env>` | apply/destroy, after approval | `deploy_role_definition_names` at `deploy_scope` (default: Contributor on the subscription); Storage Blob Data Contributor on `tfstate-<env>` |

`<prefix>` is the repository's subject prefix. For new GitHub repositories this is the immutable form `repo:<owner>@<owner_id>/<repo>@<repo_id>`. See [Client onboarding: verify](client-onboarding.md#5-verify).

Consequences:
- **A pull request can never get write access.** That holds even if the PR edits the workflows: its token subject is `pull_request`, which only the read-only identity trusts.
- **Write credentials exist only inside an approved environment job.** GitHub environments only accept deployments from `main`, so `environment:<env>` tokens can only come from `main`.
- **Environments are isolated.** The dev identities have no role in prod's subscription or on prod's state container.
- **The pipeline can't change its own permissions.** Identities, roles, approvers and required checks are created by the tfpipeline folders, which an admin applies with their own credentials. No pipeline identity can create identities, assign roles outside its environment or edit GitHub settings.

```mermaid
flowchart TB
  subgraph GitHub
    PRJ[PR job<br/>sub=…:pull_request]
    PLJ[Plan job on main<br/>sub=…:ref:refs/heads/main]
    APJ[Apply job in environment prod<br/>sub=…:environment:prod]
  end
  subgraph "Azure (state subscription)"
    PRI[id-…-prod-pr]
    PLI[id-…-prod-plan]
    DPI[id-…-prod-deploy]
    C[(tfstate-prod container)]
  end
  subgraph "Azure (prod subscription)"
    SUB[resources]
  end
  PRJ -- federated credential --> PRI
  PLJ -- federated credential --> PLI
  APJ -- federated credential --> DPI
  PRI -- Reader --> SUB
  PLI -- Reader --> SUB
  DPI -- Contributor --> SUB
  PRI -- Blob Data Reader --> C
  PLI -- Blob Data Contributor --> C
  DPI -- Blob Data Contributor --> C
```

## Terraform state

- **One storage account** in the state subscription, created by the foundation:
  - Entra ID auth only (shared keys and local users disabled), TLS 1.2, infrastructure encryption;
  - blob versioning, and 30-day soft delete for blobs and containers;
  - a `CanNotDelete` lock;
  - optional read/write/delete audit logs to Log Analytics.
- **Containers:**

  | Container | Created by | Holds | Access |
  |---|---|---|---|
  | `tfstate-<env>` | the environment's tfpipeline | `<env>.tfstate`: the environment's infrastructure | that environment's three identities |
  | `tfstate-pipeline` | the foundation | `pipeline-<env>.tfstate`: each tfpipeline's own state; optionally the foundation's | the person who ran the foundation and `pipeline_admins` |

- **Partial backend for the infrastructure:**
  - `environments/<env>/azure/backend.tf` sets only `key` and `use_azuread_auth`.
  - The storage account and container are passed to `terraform init` from `AZURE_ENV_<ENV>` in CI, or from the tfpipeline output `local_init_command` locally.
- **The tfpipeline backend is complete** (`environments/<env>/tfpipeline/backend.tf` names the account and container), since only admins use it.
- **Locking:** post-merge plans and applies take the state lock (blob lease). PR plans run with `-lock=false`, so they never block a deploy.
- **First run:** before an environment's first deploy there's no state blob, and the read-only PR identity can't create one. PR plans then plan against an empty local state and show a warning. The first post-merge plan, using the plan identity, creates the state.

## Repository variable `AZURE_ENV_<ENV>`

One per environment, written by its tfpipeline. The name is the environment in upper case, with hyphens as underscores (`pre-prod` → `AZURE_ENV_PRE_PROD`).

```json
{
  "tenant_id": "…",
  "subscription_id": "…",
  "pr_client_id": "…",
  "plan_client_id": "…",
  "deploy_client_id": "…",
  "state_storage_account": "st…",
  "state_container": "tfstate-dev"
}
```

The workflows read it with `vars[<name>]`. Client IDs and subscription IDs aren't secrets, so a variable is appropriate.

## Policy: Checkov

Checkov runs at three points:
1. a static scan of all Terraform and workflows on PRs (required check `Checkov`);
2. a scan of each environment's plan on PRs, inside `Plan (<env>)`;
3. a scan of each post-merge plan **before** approval is requested.

Findings fail the job. The image is pinned by tag and digest.

## Technology versions

| Component | Version / constraint |
|---|---|
| Terraform | `>= 1.9` (CI installs the latest 1.x; tested with 1.17.3) |
| azurerm provider | `~> 5.0` (tested with 5.16.0) |
| github provider | `~> 6.0` (tested with 6.13.0) |
| time provider | `~> 0.13` (foundation only) |
| Checkov | 3.4.14 (digest-pinned) |
| GitHub Actions | checkout v7, setup-terraform v4, github-script v9, upload-artifact v7, download-artifact v8 (all Node 24) |

## Glossary

| Term | Meaning |
|---|---|
| **Provisioner** | This repository. It doesn't deploy client infrastructure; it sets up the repositories and pipelines that do. |
| **Template** | `Rivia-AI/terraform-pipeline-template`. Client repositories are created from it. It has no environments of its own. |
| **Foundation** | The run-once part, applied from `bootstrap/` with `modules/foundation`: the client's repository, the shared state storage, the deploy-branch ruleset and the first environments' files. |
| **Environment** | A deployment target, with any name the client uses (`dev`, `qa`, `uat`, `staging`, `prod`…). In the client's repository it is a folder `environments/<env>/` with two parts, `tfpipeline/` and `azure/`, plus a pipeline `.github/workflows/deploy-<env>.yml`. In GitHub it is an environment (the approval gate); in Azure, a subscription. |
| **tfpipeline** | `environments/<env>/tfpipeline/`: a small Terraform root that calls the `environment-pipeline` module. An admin applies it; the pipeline never does. |
| **Speculative plan** | The plan run on a PR. It's for code review only: it is not saved, not applied and doesn't lock state. |
| **Saved plan** | The plan made after merge. The approver reviews this exact plan, and the apply job runs it. |
| **State subscription** | The Azure subscription holding the state storage and every environment's managed identities. It can be one of the environment subscriptions. |
| **OIDC subject** | The `sub` claim in the token GitHub issues to a job, e.g. `repo:<owner>@<id>/<repo>@<id>:environment:prod`. Azure only trusts a token whose subject matches a federated credential exactly. |
| **`AZURE_ENV_<ENV>`** | The repository variable each environment's tfpipeline writes (e.g. `AZURE_ENV_DEV`, `AZURE_ENV_PRE_PROD`): the tenant, subscription, identity client IDs and state location the workflows need for that environment. |
