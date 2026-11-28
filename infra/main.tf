data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  tags = merge(
    {
      project     = var.project
      environment = var.environment
      managed_by  = "terraform"
    },
    var.tags,
  )
}

# ACR names are global, so a short random suffix avoids collisions.
resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

# ---- Container registry ------------------------------------------------------

resource "azurerm_container_registry" "this" {
  # Accepted for the PoC – these need the Premium SKU (~10x Basic cost):
  #checkov:skip=CKV_AZURE_139:Public network access; private endpoint needs Premium + self-hosted runners
  #checkov:skip=CKV_AZURE_233:Zone redundancy is Premium-only; not needed for dev
  #checkov:skip=CKV_AZURE_237:Dedicated data endpoints are Premium-only
  #checkov:skip=CKV_AZURE_165:Geo-replication is Premium-only; single-region deployment
  #checkov:skip=CKV_AZURE_167:Retention policy is Premium-only; untagged manifests are rare (deploy by digest)
  #checkov:skip=CKV_AZURE_164:Content trust is Premium-only and being retired; image signing (cosign) listed as follow-up
  #checkov:skip=CKV_AZURE_166:Quarantine is Premium-only; the pipeline scans before push instead
  #checkov:skip=CKV_AZURE_163:Defender for Containers is a paid plan; the pipeline gates on Trivy instead
  name               = "acr${var.project}${var.environment}${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = var.acr_sku

  # No shared admin username/password: all access goes through Entra ID roles.
  admin_enabled = false

  tags = local.tags
}

# ---- AKS ---------------------------------------------------------------------

resource "azurerm_kubernetes_cluster" "this" {
  #checkov:skip=CKV_AZURE_115:Private cluster needs self-hosted runners; mitigated by Entra-only auth and no local accounts
  #checkov:skip=CKV_AZURE_170:Paid control plane SLA is not needed for a dev PoC
  #checkov:skip=CKV_AZURE_117:Customer-managed disk keys add Key Vault + DES; platform-managed encryption is on by default
  #checkov:skip=CKV_AZURE_227:Encryption at host needs a subscription feature registration; listed as follow-up
  #checkov:skip=CKV_AZURE_226:Standard_B2s cache is too small for ephemeral OS disks
  #checkov:skip=CKV_AZURE_232:A separate user node pool doubles node cost; single pool for the PoC
  #checkov:skip=CKV_AZURE_4:Azure Monitor (Log Analytics) costs; observability is designed in Section 4
  #checkov:skip=CKV_AZURE_172:Secrets Store CSI driver not used: the app has no secrets
  name               = "aks-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  dns_prefix          = "aks-${local.name}"
  kubernetes_version  = var.kubernetes_version

  # Free tier: no control plane uptime SLA, which is fine for a PoC.
  sku_tier = "Free"

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  # Entra ID is the only way in: no static kubeconfig client certificates.
  local_account_disabled = true
  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true
  }

  # Azure Policy add-on (free): audits/enforces pod security baselines at
  # admission, in addition to the namespace Pod Security labels.
  azure_policy_enabled = true

  # Prepares the cluster for workload identity (pods using managed identities).
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  dynamic "api_server_access_profile" {
    for_each = length(var.api_authorized_ip_ranges) > 0 ? [1] : []
    content {
      authorized_ip_ranges = var.api_authorized_ip_ranges
    }
  }

  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_vm_size
    node_count                  = var.node_count
    temporary_name_for_rotation = "systemtmp"
    max_pods                    = 110 # explicit; overlay does not consume VNet IPs per pod

    upgrade_settings {
      max_surge = "10%"
    }
  }

  # The cluster identity manages Azure resources such as load balancers.
  # AKS also creates a separate kubelet identity, used below for ACR pulls.
  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium" # enforces Kubernetes NetworkPolicies
    pod_cidr            = var.pod_cidr
    load_balancer_sku   = "standard"
  }

  tags = local.tags
}

# Nodes pull images from ACR with the kubelet managed identity, so there are
# no imagePullSecrets in the cluster.
resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                            = azurerm_container_registry.this.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "cluster_admins" {
  for_each = toset(var.cluster_admin_object_ids)

  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = each.value
}

# ---- GitHub Actions deploy identity (OIDC, no secrets) ----------------------

resource "azurerm_user_assigned_identity" "github" {
  name                = "id-${local.name}-github"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}

# Trust GitHub's OIDC tokens only for the listed repo/branch/environment
# subjects. A workflow from a fork or a pull request gets no Azure access.
resource "azurerm_federated_identity_credential" "github" {
  for_each = toset(var.github_oidc_subjects)

  name                = "github-${substr(sha1(each.value), 0, 12)}"
  resource_group_name = azurerm_resource_group.this.name
  parent_id           = azurerm_user_assigned_identity.github.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repository}:${each.value}"
}

# Least privilege for the pipeline:
#   push images to this ACR only
resource "azurerm_role_assignment" "github_acr_push" {
  scope                            = azurerm_container_registry.this.id
  role_definition_name             = "AcrPush"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

#   fetch a (non-admin) kubeconfig for this cluster
resource "azurerm_role_assignment" "github_aks_user" {
  scope                            = azurerm_kubernetes_cluster.this.id
  role_definition_name             = "Azure Kubernetes Service Cluster User Role"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

#   write workloads in the app namespace only, not cluster-wide
resource "azurerm_role_assignment" "github_aks_namespace_writer" {
  scope                            = "${azurerm_kubernetes_cluster.this.id}/namespaces/${var.app_namespace}"
  role_definition_name             = "Azure Kubernetes Service RBAC Writer"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}
