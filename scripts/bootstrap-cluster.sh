#!/usr/bin/env bash
# One-time after `terraform apply`: create the app namespace as a cluster
# admin. The pipeline identity can only write inside this namespace, so it
# cannot create it itself. Safe to re-run.
#
# Needs: az, kubectl, kubelogin (az aks install-cli installs both)
set -euo pipefail

cd "$(dirname "$0")/../infra"
RG="$(terraform output -raw resource_group_name)"
AKS="$(terraform output -raw aks_name)"
NS="$(terraform output -raw app_namespace)"

az aks get-credentials -g "$RG" -n "$AKS" --overwrite-existing
# Local accounts are disabled, so kubectl must authenticate with Entra ID.
kubelogin convert-kubeconfig -l azurecli

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
# Pod Security Admission: reject pods that do not meet the "restricted" profile.
kubectl label namespace "$NS" \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/warn=restricted --overwrite

echo ">> Namespace $NS ready"
