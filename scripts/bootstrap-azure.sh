#!/usr/bin/env bash
# One-time setup for the Terraform pipeline. Safe to re-run.
#
# Creates:
#   - Resource group + storage account + container for Terraform state (Entra ID auth only, versioned)
#   - Plan identity  (Reader on subscription)      trusted for: pull_request, refs/heads/main
#   - Deploy identity (Contributor on subscription) trusted for: environment:dev, environment:prod
#   - GitHub repo variables
#   - GitHub environments dev/prod: deployable from main only, required reviewers on both
#   - Branch protection on main: PR + passing Validate/Checkov/Plan checks required
#   - environments/*/backend.tf with the real state settings
#
# Requires: az (logged in to the target subscription with Owner or User Access Administrator),
#           gh (logged in with admin rights on the repo), jq.
#
# Usage: scripts/bootstrap-azure.sh [--location eastus2]
#          [--reviewers user1,user2]      GitHub users who can approve deployments (default: you)
#          [--allow-self-review]          let the person who triggered a run approve it
#                                         (default: blocked; needs >= 2 reviewers to be workable)
set -euo pipefail

LOCATION="eastus2"
REVIEWERS=""
PREVENT_SELF_REVIEW=true
STATE_RG="rg-tfstate"
STATE_CONTAINER="tfstate"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --location) LOCATION="$2"; shift 2 ;;
    --reviewers) REVIEWERS="$2"; shift 2 ;;
    --allow-self-review) PREVENT_SELF_REVIEW=false; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for bin in az gh jq; do
  command -v "$bin" >/dev/null || { echo "Missing required tool: $bin" >&2; exit 1; }
done

REPO_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
REPO_SLUG="$(echo "${REPO##*/}" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')"
SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
TENANT_ID="$(az account show --query tenantId -o tsv)"
REVIEWERS="${REVIEWERS:-$(gh api user -q .login)}"

# Storage account names: 3-24 lowercase alphanumerics, globally unique. Deterministic per subscription+repo.
SA_SUFFIX="$(echo -n "${SUBSCRIPTION_ID}${REPO}" | sha256sum | cut -c1-6)"
STATE_SA="st${REPO_SLUG:0:10}tf${SA_SUFFIX}"

echo "Repo:         $REPO"
echo "Subscription: $SUBSCRIPTION_ID"
echo "Tenant:       $TENANT_ID"
echo "State:        $STATE_RG / $STATE_SA / $STATE_CONTAINER ($LOCATION)"
echo "Approvers:    $REVIEWERS (self-approval blocked: $PREVENT_SELF_REVIEW)"
if [[ "$PREVENT_SELF_REVIEW" == true && "$REVIEWERS" != *,* ]]; then
  echo "WARNING: only one reviewer and self-approval is blocked: that reviewer cannot approve runs they trigger" \
       "(including merges they push). Add reviewers or pass --allow-self-review."
fi
read -r -p "Continue? [y/N] " ok
[[ "$ok" =~ ^[Yy]$ ]] || exit 1

# --- State storage -----------------------------------------------------------
echo "==> State storage"
az group create -n "$STATE_RG" -l "$LOCATION" -o none
if ! az storage account show -n "$STATE_SA" -g "$STATE_RG" -o none 2>/dev/null; then
  az storage account create -n "$STATE_SA" -g "$STATE_RG" -l "$LOCATION" \
    --sku Standard_ZRS --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    -o none
fi
az storage account blob-service-properties update -n "$STATE_SA" -g "$STATE_RG" \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 30 -o none
# Control-plane create: works without data-plane permissions for the caller.
if [[ "$(az storage container-rm exists --storage-account "$STATE_SA" -g "$STATE_RG" -n "$STATE_CONTAINER" --query exists -o tsv)" != "true" ]]; then
  az storage container-rm create --storage-account "$STATE_SA" -g "$STATE_RG" -n "$STATE_CONTAINER" -o none
fi
az lock create -n tfstate-nodelete -t CanNotDelete -g "$STATE_RG" -o none
STATE_SA_ID="$(az storage account show -n "$STATE_SA" -g "$STATE_RG" --query id -o tsv)"

# --- Identities --------------------------------------------------------------
ensure_app() { # name -> prints appId
  local name="$1" app_id
  app_id="$(az ad app list --display-name "$name" --query '[0].appId' -o tsv)"
  if [[ -z "$app_id" ]]; then
    app_id="$(az ad app create --display-name "$name" --query appId -o tsv)"
  fi
  az ad sp show --id "$app_id" -o none 2>/dev/null || az ad sp create --id "$app_id" -o none
  echo "$app_id"
}

ensure_fic() { # appId name subject
  local app_id="$1" name="$2" subject="$3"
  if ! az ad app federated-credential list --id "$app_id" --query "[?name=='$name']" -o tsv | grep -q .; then
    az ad app federated-credential create --id "$app_id" -o none --parameters "$(jq -n \
      --arg name "$name" --arg subject "$subject" \
      '{name: $name, issuer: "https://token.actions.githubusercontent.com", subject: $subject, audiences: ["api://AzureADTokenExchange"]}')"
  fi
}

ensure_role() { # appId role scope
  local sp_id
  sp_id="$(az ad sp show --id "$1" --query id -o tsv)"
  if [[ -z "$(az role assignment list --assignee "$sp_id" --role "$2" --scope "$3" --query '[0].id' -o tsv)" ]]; then
    az role assignment create --assignee-object-id "$sp_id" --assignee-principal-type ServicePrincipal \
      --role "$2" --scope "$3" -o none
  fi
}

echo "==> Plan identity"
PLAN_APP_ID="$(ensure_app "gh-${REPO_SLUG}-terraform-plan")"
ensure_fic "$PLAN_APP_ID" "pull-request" "repo:${REPO}:pull_request"
ensure_fic "$PLAN_APP_ID" "main-branch"  "repo:${REPO}:ref:refs/heads/main"
ensure_role "$PLAN_APP_ID" "Reader" "/subscriptions/${SUBSCRIPTION_ID}"
ensure_role "$PLAN_APP_ID" "Storage Blob Data Contributor" "$STATE_SA_ID"   # state locking writes a lease

echo "==> Deploy identity"
DEPLOY_APP_ID="$(ensure_app "gh-${REPO_SLUG}-terraform-deploy")"
ensure_fic "$DEPLOY_APP_ID" "env-dev"  "repo:${REPO}:environment:dev"
ensure_fic "$DEPLOY_APP_ID" "env-prod" "repo:${REPO}:environment:prod"
ensure_role "$DEPLOY_APP_ID" "Contributor" "/subscriptions/${SUBSCRIPTION_ID}"
ensure_role "$DEPLOY_APP_ID" "Storage Blob Data Contributor" "$STATE_SA_ID"

# --- Backend config ----------------------------------------------------------
echo "==> Writing environments/*/backend.tf"
for dir in "${REPO_ROOT}"/environments/*/; do
  env="$(basename "$dir")"
  cat > "${dir}backend.tf" <<EOF
# Remote state. Written by scripts/bootstrap-azure.sh.
# Auth: Entra ID (no storage keys). CI sets ARM_USE_OIDC=true; locally 'az login' is used.
terraform {
  backend "azurerm" {
    resource_group_name  = "${STATE_RG}"
    storage_account_name = "${STATE_SA}"
    container_name       = "${STATE_CONTAINER}"
    key                  = "${env}.tfstate"
    use_azuread_auth     = true
  }
}
EOF
done

# --- GitHub ------------------------------------------------------------------
echo "==> GitHub variables"
gh variable set AZURE_TENANT_ID       --repo "$REPO" --body "$TENANT_ID"
gh variable set AZURE_SUBSCRIPTION_ID --repo "$REPO" --body "$SUBSCRIPTION_ID"
gh variable set AZURE_CLIENT_ID_PLAN  --repo "$REPO" --body "$PLAN_APP_ID"
gh variable set AZURE_CLIENT_ID       --repo "$REPO" --body "$DEPLOY_APP_ID"

echo "==> GitHub environments (approval gates)"
REVIEWERS_JSON="$(
  IFS=',' read -ra users <<< "$REVIEWERS"
  for u in "${users[@]}"; do
    jq -n --argjson id "$(gh api "users/${u}" -q .id)" '{type: "User", id: $id}'
  done | jq -s .
)"
for env in dev prod; do
  jq -n --argjson reviewers "$REVIEWERS_JSON" --argjson psr "$PREVENT_SELF_REVIEW" \
    '{reviewers: $reviewers, prevent_self_review: $psr,
      deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}}' \
  | gh api -X PUT "repos/${REPO}/environments/${env}" --input - >/dev/null
  if ! gh api "repos/${REPO}/environments/${env}/deployment-branch-policies" -q '.branch_policies[].name' | grep -qx main; then
    gh api -X POST "repos/${REPO}/environments/${env}/deployment-branch-policies" -f name=main -f type=branch >/dev/null
  fi
done

echo "==> Branch protection on main"
if gh api "repos/${REPO}/branches/main" >/dev/null 2>&1; then
  jq -n '{
    required_status_checks: {strict: true, contexts: ["Validate", "Checkov", "Plan (dev)", "Plan (prod)"]},
    enforce_admins: true,
    required_pull_request_reviews: {required_approving_review_count: 1, dismiss_stale_reviews: true},
    restrictions: null,
    required_conversation_resolution: true,
    allow_force_pushes: false,
    allow_deletions: false
  }' | gh api -X PUT "repos/${REPO}/branches/main/protection" --input - >/dev/null
else
  echo "main does not exist on GitHub yet: push it, then re-run this script to apply branch protection."
fi

echo
echo "Done. Commit the updated environments/*/backend.tf files (via a PR)."
