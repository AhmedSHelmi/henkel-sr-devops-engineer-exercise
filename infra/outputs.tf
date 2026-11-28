output "resource_group_name" {
  description = "Resource group holding all resources."
  value       = azurerm_resource_group.this.name
}

output "acr_name" {
  description = "Container registry name (for az acr login)."
  value       = azurerm_container_registry.this.name
}

output "acr_login_server" {
  description = "Registry hostname used in image references."
  value       = azurerm_container_registry.this.login_server
}

output "aks_name" {
  description = "AKS cluster name."
  value       = azurerm_kubernetes_cluster.this.name
}

output "aks_oidc_issuer_url" {
  description = "Cluster OIDC issuer, for future workload identity federation."
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "app_namespace" {
  description = "Namespace the pipeline deploys into."
  value       = var.app_namespace
}

# None of these values are secret: OIDC means there is no client secret.
# Copy them into GitHub repository variables (Settings > Secrets and
# variables > Actions > Variables), or run scripts/set-github-vars.sh.
output "github_actions_variables" {
  description = "Values the GitHub Actions workflow needs as repository variables."
  value = {
    AZURE_CLIENT_ID       = azurerm_user_assigned_identity.github.client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = data.azurerm_client_config.current.subscription_id
    ACR_NAME              = azurerm_container_registry.this.name
    ACR_LOGIN_SERVER      = azurerm_container_registry.this.login_server
    AKS_RESOURCE_GROUP    = azurerm_resource_group.this.name
    AKS_NAME              = azurerm_kubernetes_cluster.this.name
    APP_NAMESPACE         = var.app_namespace
  }
}
