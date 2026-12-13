# terraform-github-pipeline

Sets up a Terraform pipeline for Azure in a client's GitHub organisation. Every change to the client's infrastructure is:
- **Planned** on every pull request.
- **Re-planned** after merge.
- **Approved** by a person.
- **Applied** exactly as approved.

Azure access uses GitHub OIDC with no stored secrets. Each environment (any names: dev, qa, uat, staging, prod…) has its own pipeline, folder, Azure identities, state and approvers.

This repository is the **provisioner**. It doesn't deploy anything itself. It holds:

| Part | What it does | Who runs it |
|---|---|---|
| `bootstrap/` → `modules/foundation` | Once per client: creates the client's repository from [terraform-pipeline-template](https://github.com/Rivia-AI/terraform-pipeline-template), the shared state storage, the deploy-branch ruleset and the first environments' folders | us, from this repository |
| `modules/environment-pipeline` | One environment's pipeline: identities, roles, state container, GitHub environment and approvers, settings variable, required check | an admin, from `environments/<env>/tfpipeline` in the client's repository, which calls this module pinned to a commit |

```
terraform-github-pipeline (this repo)             <client-org>/<repo> (created from the template)
  bootstrap/ ── foundation ──────────────────────►  .github/workflows/  pr-plan, destroy, _terraform, deploy-<env>
  modules/environment-pipeline ◄── module call ───  environments/<env>/tfpipeline/   (applied by an admin)
                                                    environments/<env>/azure/        (deployed by deploy-<env>)
                                                    modules/                         (the client's modules)
```

In the client's repository:

```
PR ──► Validate + Checkov ──► speculative plan per environment (PR comment) + Checkov plan scan
merge to main ──► deploy-<env>, for each environment whose folder changed:
                  plan ─► Checkov ─► ⏸ approval ─► apply saved plan
manual destroy ──► guard (main + typed confirmation) ─► destroy plan ─► ⏸ approval ─► destroy
```

## Documentation

| | |
|---|---|
| [Architecture](docs/architecture.md) | How it fits together: the two repositories, the modules, workflows, identities, state |
| [Client onboarding](docs/client-onboarding.md) | Setting it up for a new client, step by step |
| [Module reference](docs/module-reference.md) | Every input and output of `foundation` and `environment-pipeline` |
| [Security](docs/security.md) | Trust model, controls, residual risks, Checkov policy |
| [Testing](docs/testing.md) | Static checks, the end-to-end test procedure, and results |
| [Design decisions](docs/decisions.md) | Why it's built this way |
| [Operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md) *(template)* | Day-to-day use in a client's repository: changes, approvals, environments, upgrades |
| [Troubleshooting](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/troubleshooting.md) *(template)* | Errors and fixes |

The template repository is private: you need read access to it to open the last two links.

## Quick start (new client)

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # repository, subscriptions, environments, approvers, release commit
az login && export GITHUB_TOKEN="$(gh auth token)"
terraform init && terraform apply              # creates the repository with each environment's folders

# then, for each environment, from a clone of the new repository:
cd environments/<env>/tfpipeline && terraform init && terraform apply
```

Then verify the OIDC subject and run a first PR. See [Client onboarding](docs/client-onboarding.md).

## Layout

```
bootstrap/                      root for the foundation (per client; tfvars and state are git-ignored)
modules/foundation/             repository, shared state storage, ruleset, first environments' files
modules/environment-pipeline/   one environment's pipeline (called from the client's tfpipeline folders)
.github/workflows/ci.yml        validate, unit tests and Checkov for the modules
.checkov.yaml                   policy configuration
docs/                           documentation
```

## Releases

Client repositories pin `environment-pipeline` to a commit of this repository (`?ref=<commit> # <tag>`). Tag every release (`v1.0.0`, …) and give the foundation that tag's commit (`environment_module`). See [Module reference: versioning](docs/module-reference.md#versioning).
