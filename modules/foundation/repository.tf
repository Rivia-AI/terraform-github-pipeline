data "azurerm_client_config" "current" {}

# The existing repository, when the module doesn't create it.
data "github_repository" "this" {
  count = var.create_repository == null ? 1 : 0

  name = var.github_repository
}

locals {
  creates_repo   = var.create_repository != null
  repo_full_name = "${var.github_owner}/${var.github_repository}"
  repo_name      = local.creates_repo ? github_repository.this[0].name : var.github_repository

  tags = merge(
    {
      managed_by = "terraform"
      purpose    = "github-actions-terraform-pipeline"
      repository = local.repo_full_name
    },
    var.tags,
  )
}

# The client's repository, created from the template with the shared pipeline already in it.
resource "github_repository" "this" {
  #checkov:skip=CKV_GIT_1:Visibility is a per-client input (create_repository.visibility), private by default
  count = local.creates_repo ? 1 : 0

  name                   = var.github_repository
  description            = var.create_repository.description
  visibility             = var.create_repository.visibility
  archive_on_destroy     = true
  delete_branch_on_merge = true
  has_issues             = true

  template {
    owner      = var.create_repository.template_owner
    repository = var.create_repository.template_repository
  }

  lifecycle {
    # The template is only used when the repository is created.
    ignore_changes = [template]
  }
}

resource "github_repository_vulnerability_alerts" "this" {
  count = local.creates_repo ? 1 : 0

  repository = github_repository.this[0].name
  enabled    = true
}

resource "github_team_repository" "this" {
  for_each = var.team_access

  team_id    = each.key
  repository = local.repo_name
  permission = each.value
}

# GitHub fills a repository created from a template in the background: wait for its main branch.
resource "time_sleep" "template_copy" {
  count = local.creates_repo ? 1 : 0

  create_duration = "20s"
  triggers = {
    repository = github_repository.this[0].node_id
  }
}

# Rules for every change to the deploy branch. Each environment's tfpipeline adds a ruleset requiring Plan (<env>).
# No bypass actors: admins follow the rules too.
resource "github_repository_ruleset" "branch" {
  count = var.ruleset.enabled ? 1 : 0

  name        = "deploy-branch"
  repository  = local.repo_name
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["refs/heads/${var.branch}"]
      exclude = []
    }
  }

  rules {
    deletion            = true
    non_fast_forward    = true
    required_signatures = var.ruleset.require_signed_commits

    pull_request {
      required_approving_review_count   = var.ruleset.required_approving_review_count
      dismiss_stale_reviews_on_push     = true
      required_review_thread_resolution = true
    }

    required_status_checks {
      strict_required_status_checks_policy = true

      dynamic "required_check" {
        for_each = concat(["Validate", "Checkov"], var.ruleset.extra_status_checks)
        content {
          context = required_check.value
        }
      }
    }
  }

  # The first environments' files are committed before the branch is protected.
  depends_on = [github_repository_file.environment]
}
