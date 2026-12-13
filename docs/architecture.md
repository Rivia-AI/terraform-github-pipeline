# Architecture

## Overview

```mermaid
flowchart LR
  dev[Engineer] -->|feature branch + PR| gh[GitHub repo]
  gh -->|pull_request| pr[pr-plan.yml]
  gh -->|merge to main| dep[deploy.yml]
  gh -->|manual| des[destroy.yml]
  dep --> unit[_terraform.yml<br/>plan → approve → apply]
  des --> unit
  pr -->|OIDC: pr identity| az[(Azure)]
  unit -->|OIDC: plan identity| az
  unit -->|OIDC: deploy identity<br/>after approval| az
  az --- state[(State storage<br/>one container per env)]
```

There are three parts:

1. **The repository** (this template): Terraform code (`environments/`, `modules/`), the workflows (`.github/`) and policy config (`.checkov.yaml`). It contains nothing client-specific.
2. **The bootstrap** (`bootstrap/` → `modules/github-azure-pipeline`): applied once per client. It creates the Azure state storage and identities, and configures the GitHub repository.
3. **The workflows**, which run every change through validation, policy checks, planning, human approval and apply.

## Repository layout

```
bootstrap/                        one-time setup root (applied from an admin machine)
modules/
  github-azure-pipeline/          bootstrap module: state storage, OIDC identities, GitHub settings
  <infrastructure modules>/       reusable building blocks (e.g. resource-group)
environments/
  dev/  prod/                     one Terraform root per environment, each with its own state
.github/workflows/
  pr-plan.yml                     PR checks
  deploy.yml                      merge → per-environment plan/approve/apply
  destroy.yml                     manual destroy
  _terraform.yml                  shared plan → approve → apply unit (workflow_call)
.github/actions/
  terraform-init/                 install Terraform + init with the right backend
  checkov/                        pinned Checkov scan + run summary
.checkov.yaml                     Checkov config
docs/                             this documentation
```

Branching is flat: `feature/*` → PR → `main`. Each `environments/<env>` folder is an independent root: it has its own state, it can call different module versions or a different set of modules, and it's promoted independently.

## Change lifecycle

```mermaid
sequenceDiagram
  actor Eng as Engineer
  actor Rev as Approver
  participant GH as GitHub Actions
  participant AZ as Azure

  Eng->>GH: open PR
  GH->>GH: fmt + validate, Checkov static scan
  GH->>AZ: speculative plan per env (pr identity, read-only, no lock)
  GH->>GH: Checkov scan of each plan
  GH-->>Eng: plan comment on PR + required checks
  Eng->>GH: merge (branch protection: checks green, up to date)
  loop each environment in order (dev, then prod)
    GH->>AZ: plan, saved as artifact (plan identity, locks state)
    GH->>GH: Checkov plan scan (fails the run before approval)
    alt plan has changes
      GH-->>Rev: "Waiting for review" (plan in run Summary)
      Rev->>GH: approve
      GH->>AZ: apply saved plan (deploy identity)
    else no changes
      GH->>GH: apply skipped, no approval requested
    end
  end
```

Key properties:
- **The approved plan is the applied plan.** The apply job downloads the plan file made in the same run and applies it. If state changed in between, Terraform rejects the plan as stale and changes nothing.
- **Every environment is planned on every merge.** A change in `modules/` can affect all environments. An environment with no changes costs nothing: its apply and approval are skipped.
- **Order:** prod runs only after dev succeeded, or had nothing to apply. A failure, cancellation or rejection in dev stops prod.
- **Serialisation:** deploy and destroy share the concurrency group `terraform-infra`, and a running run is never cancelled. A run waiting for approval holds the slot. GitHub keeps only **one** pending run per group: a newer run cancels the one already pending. Between deploys that is harmless, because the newest run plans the latest `main`. Between a deploy and a destroy, see [Operations: queued and cancelled runs](operations.md#queued-and-cancelled-runs).

### Workflows

| Workflow | Trigger | Jobs |
|---|---|---|
| `pr-plan.yml` | every PR to `main` (no path filter, because its checks are required) | `Validate`, `Checkov`, `Plan (<env>)` per environment |
| `deploy.yml` | push to `main` touching `environments/` or `modules/`, or manual | `Guard` (must be `main`), then `<env> / Plan` and `<env> / Apply` per environment, in order |
| `destroy.yml` | manual: pick the environment and type its name to confirm | `Guard` (must be `main`, confirmation must match), `<env> / Plan` (destroy), `<env> / Apply` |
| `_terraform.yml` | called by deploy and destroy | `Plan` (plan, publish, Checkov, upload) → `Apply` (environment-gated) |

## Azure identity model

The pipeline never stores a credential. Each job asks GitHub for a short-lived OIDC token. Azure exchanges it for an access token only if the token's **subject** matches a federated credential on one of the pipeline's managed identities.

Each environment has three user-assigned managed identities, and each trusts **exactly one** subject:

| Identity | Trusted subject | Used by | Azure roles |
|---|---|---|---|
| `id-<prefix>-<env>-pr` | `<prefix>:pull_request` | PR speculative plans | Reader on the env subscription; **Storage Blob Data Reader** on the env state container |
| `id-<prefix>-<env>-plan` | `<prefix>:ref:refs/heads/main` | post-merge plans, before approval | Reader on the env subscription; Storage Blob Data Contributor on the env state container (needed to lock state) |
| `id-<prefix>-<env>-deploy` | `<prefix>:environment:<env>` | apply/destroy, after approval | `deploy_role_definition_names` at `deploy_scope` (default: Contributor on the env subscription); Storage Blob Data Contributor on the env state container |

`<prefix>` is the repository's subject prefix. For new GitHub repositories this is the immutable form `repo:<owner>@<owner_id>/<repo>@<repo_id>`. See [Client onboarding: verify the OIDC subject](client-onboarding.md#4-verify).

Consequences:
- **A pull request can never get write access.** That holds even if the PR edits the workflows: its token subject is `pull_request`, which only the read-only identity trusts.
- **Write credentials exist only inside an approved environment job.** GitHub environments only accept deployments from `main`, so `environment:<env>` tokens can only come from `main`.
- **Environments are isolated.** The dev identities have no role in prod's subscription or on prod's state container.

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

- **One storage account** in the state subscription, created by the bootstrap:
  - Entra ID auth only (shared keys and local users disabled), TLS 1.2, infrastructure encryption;
  - blob versioning, and 30-day soft delete for blobs and containers;
  - a `CanNotDelete` lock;
  - optional read/write/delete audit logs to Log Analytics.
- **One container per environment** (`tfstate-<env>`), holding the key `<env>.tfstate`. Each environment's identities are scoped to their own container. There's also `tfstate-bootstrap`, for optionally moving the bootstrap's own state.
- **Partial backend:**
  - `environments/<env>/backend.tf` sets only `key` and `use_azuread_auth`.
  - The storage account and container are passed to `terraform init` from `AZURE_ENVIRONMENTS` in CI, or from the bootstrap output `local_init_commands` locally.
  - So nothing client-specific is committed.
- **Locking:** post-merge plans and applies take the state lock (blob lease). PR plans run with `-lock=false`, so they never block a deploy.
- **First run:** before an environment's first deploy there's no state blob, and the read-only PR identity can't create one. PR plans then plan against an empty local state and show a warning. The first post-merge plan, using the plan identity, creates the state.

## GitHub configuration (set by the bootstrap)

| Setting | Value |
|---|---|
| Repository variable `AZURE_ENVIRONMENTS` | JSON, per environment: `tenant_id`, `subscription_id`, `pr_client_id`, `plan_client_id`, `deploy_client_id`, `state_storage_account`, `state_container` |
| Environments `dev`, `prod`, … | required reviewers (users/teams), `prevent_self_review`, optional wait timer, deployments only from `main` |
| Branch protection on `main` | PR required (configurable approval count, stale approvals dismissed); required checks `Validate`, `Checkov`, `Plan (<env>)`, branch up to date; conversation resolution; no force-push or deletion; admins included; optional signed commits |

## Policy: Checkov

Checkov runs at three points:
1. a static scan of all Terraform and workflows on PRs (required check `Checkov`);
2. a scan of each environment's plan on PRs, inside `Plan (<env>)`;
3. a scan of each post-merge plan **before** approval is requested.

Findings fail the job. The image is pinned by tag and digest. See [Security: Checkov](security.md#policy-checkov).

## Technology versions

| Component | Version / constraint |
|---|---|
| Terraform | `>= 1.9` (CI installs the latest 1.x; tested with 1.17.3) |
| azurerm provider | `~> 5.0` (tested with 5.16.0) |
| github provider | `~> 6.0` (tested with 6.13.0) |
| Checkov | 3.4.14 (digest-pinned) |
| GitHub Actions | checkout v7, setup-terraform v4, github-script v9, upload-artifact v7, download-artifact v8 (all Node 24) |
