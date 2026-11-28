#!/usr/bin/env bash
# One-time: create the Azure Storage backend for Terraform state and write
# infra/backend.hcl. Safe to re-run: every step is idempotent.
#
# Usage: scripts/bootstrap-tfstate.sh [location]
set -euo pipefail

LOCATION="${1:-northeurope}"
RG="rg-platformex-tfstate"
CONTAINER="tfstate"
SUB_ID="$(az account show --query id -o tsv)"
# Storage account names are global; derive a stable one from the subscription.
SA="stplatformex$(echo -n "$SUB_ID" | sha1sum | cut -c1-8)"
ME="$(az ad signed-in-user show --query id -o tsv)"

echo ">> Resource group $RG"
az group create -n "$RG" -l "$LOCATION" -o none

echo ">> Storage account $SA"
if ! az storage account show -n "$SA" -g "$RG" -o none 2>/dev/null; then
  az storage account create -n "$SA" -g "$RG" -l "$LOCATION" \
    --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    -o none
fi

# Versioning + soft delete make a corrupted or deleted state file recoverable.
az storage account blob-service-properties update -n "$SA" -g "$RG" \
  --enable-versioning true \
  --enable-delete-retention true --delete-retention-days 14 -o none

echo ">> Granting Storage Blob Data Contributor to the signed-in user"
SA_ID="$(az storage account show -n "$SA" -g "$RG" --query id -o tsv)"
az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
  --role "Storage Blob Data Contributor" --scope "$SA_ID" -o none 2>/dev/null || true

echo ">> Container $CONTAINER"
# Role assignments can take a minute to apply; retry briefly.
for i in {1..6}; do
  if az storage container create -n "$CONTAINER" --account-name "$SA" --auth-mode login -o none 2>/dev/null; then
    break
  fi
  echo "   waiting for role assignment to apply ($i/6)..."; sleep 15
done

cat > "$(dirname "$0")/../infra/backend.hcl" <<EOF
resource_group_name  = "$RG"
storage_account_name = "$SA"
container_name       = "$CONTAINER"
key                  = "platformex-dev.tfstate"
use_azuread_auth     = true
EOF

echo ">> Done. Next: cd infra && terraform init -backend-config=backend.hcl"
