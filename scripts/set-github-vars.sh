#!/usr/bin/env bash
# Copy the Terraform outputs into GitHub Actions repository variables.
# They are identifiers, not secrets: with OIDC there is no client secret.
#
# Needs: gh (authenticated), jq. Usage: scripts/set-github-vars.sh owner/repo
set -euo pipefail

REPO="${1:?usage: $0 owner/repo}"
cd "$(dirname "$0")/../infra"

terraform output -json github_actions_variables |
  jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
  while IFS=$'\t' read -r key value; do
    echo ">> $key"
    gh variable set "$key" --repo "$REPO" --body "$value"
  done
