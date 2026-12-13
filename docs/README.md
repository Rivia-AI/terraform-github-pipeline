# Documentation

Terraform for Azure, delivered through GitHub Actions. Every change is planned on a pull request, planned again after merge, approved by a person, and only then applied. Azure access uses GitHub OIDC with no stored secrets.

Two repositories are involved:
- **terraform-github-pipeline** (this one): the provisioner. Its foundation creates each client's repository and shared state storage; its `environment-pipeline` module sets up each environment's pipeline.
- **[terraform-pipeline-template](https://github.com/Rivia-AI/terraform-pipeline-template)**: what each client's repository is created from. It holds the shared workflows and the client-facing docs.

## Start here

| If you want to… | Read |
|---|---|
| Understand how it works | [Architecture](architecture.md) |
| Set it up for a new client | [Client onboarding](client-onboarding.md) |
| Look up a module input or output | [Module reference](module-reference.md) |
| Review the security model | [Security](security.md) |
| Re-run the end-to-end test, or see past results | [Testing](testing.md) |
| Know why it was built this way | [Design decisions](decisions.md) |
| Make, review, approve or destroy changes day to day, add or remove an environment | [Operations runbook](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/operations.md) (template) |
| Fix a failing run | [Troubleshooting](https://github.com/Rivia-AI/terraform-pipeline-template/blob/main/docs/troubleshooting.md) (template) |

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
