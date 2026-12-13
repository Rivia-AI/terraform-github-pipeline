# terraform-github-pipeline

Terraform for Azure, delivered by GitHub Actions:
- **Planned** on every pull request.
- **Re-planned** after merge.
- **Approved** by a person.
- **Applied** exactly as approved.

Azure access uses GitHub OIDC with no stored secrets. The repository is a **template**: each client gets a copy, set up by one Terraform bootstrap. Nothing client-specific is committed.

```
PR ──► Validate + Checkov ──► speculative plan per env (PR comment) + Checkov plan scan
merge to main ──► dev:  plan ─► Checkov ─► ⏸ approval ─► apply saved plan
                  prod: plan ─► Checkov ─► ⏸ approval ─► apply saved plan
manual destroy ──► guard (main + typed confirmation) ─► destroy plan ─► ⏸ approval ─► destroy
```

## Documentation

| | |
|---|---|
| [Architecture](docs/architecture.md) | How it fits together: workflows, identities, state, GitHub settings |
| [Client onboarding](docs/client-onboarding.md) | Setting it up for a new client, step by step |
| [Operations runbook](docs/operations.md) | Making changes, approving, destroying, adding environments, recovering state |
| [Security](docs/security.md) | Trust model, controls, residual risks, Checkov policy |
| [Bootstrap module reference](docs/bootstrap-module-reference.md) | Every input and output |
| [Troubleshooting](docs/troubleshooting.md) | Errors and fixes |
| [Testing](docs/testing.md) | Static checks, the end-to-end test procedure, and results |
| [Design decisions](docs/decisions.md) | Why it's built this way |

## Quick start (new client)

```bash
gh repo create <org>/<repo> --private --template <this-repo>
git clone git@github.com:<org>/<repo>.git && cd <repo>/bootstrap
cp terraform.tfvars.example terraform.tfvars      # fill in: repo, subscriptions, approvers
az login && export GITHUB_TOKEN="$(gh auth token)"
terraform init && terraform apply
```

Then verify the OIDC subject and run a first PR. See [Client onboarding](docs/client-onboarding.md).

## Layout

```
bootstrap/            one-time setup root (per client)
modules/              github-azure-pipeline (bootstrap module) + infrastructure modules
environments/<env>/   one Terraform root per environment, each with its own state
.github/              workflows (pr-plan, deploy, destroy, _terraform) and composite actions
.checkov.yaml         policy configuration
docs/                 documentation
```
