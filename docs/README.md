# Documentation

Terraform for Azure, delivered through GitHub Actions. Every change is planned on a pull request, planned again after merge, approved by a person, and only then applied. Azure access uses GitHub OIDC with no stored secrets. The repository is a template: each client gets their own copy, set up by one Terraform bootstrap.

## Start here

| If you want to… | Read |
|---|---|
| Understand how it works | [Architecture](architecture.md) |
| Set it up for a new client | [Client onboarding](client-onboarding.md) |
| Make, review, approve or destroy changes day to day | [Operations runbook](operations.md) |
| Review the security model | [Security](security.md) |
| Look up a bootstrap input or output | [Bootstrap module reference](bootstrap-module-reference.md) |
| Fix a failing run | [Troubleshooting](troubleshooting.md) |
| Re-run the end-to-end test, or see past results | [Testing](testing.md) |
| Know why it was built this way | [Design decisions](decisions.md) |

## Glossary

| Term | Meaning |
|---|---|
| **Environment** | A deployment target such as `dev` or `prod`. It is three things with the same name: a folder under `environments/`, a GitHub environment (the approval gate), and an Azure subscription. |
| **Speculative plan** | The plan run on a PR. It's for code review only: it is not saved, not applied and doesn't lock state. |
| **Saved plan** | The plan made after merge. The approver reviews this exact plan, and the apply job runs it. |
| **Bootstrap** | The one-time Terraform root (`bootstrap/`) that prepares Azure and GitHub for the pipeline. It uses the module `modules/github-azure-pipeline`. |
| **State subscription** | The Azure subscription holding the Terraform state storage and the pipeline's managed identities. It can be one of the environment subscriptions. |
| **OIDC subject** | The `sub` claim in the token GitHub issues to a job, e.g. `repo:<owner>@<id>/<repo>@<id>:environment:prod`. Azure only trusts a token whose subject matches a federated credential exactly. |
| **`AZURE_ENVIRONMENTS`** | The GitHub repository variable, written by the bootstrap, that tells the workflows each environment's tenant, subscription, identity client IDs and state location. |
