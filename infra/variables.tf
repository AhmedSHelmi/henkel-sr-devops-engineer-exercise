variable "project" {
  description = "Short project name, used as a prefix for all resource names."
  type        = string
  default     = "platformex"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.project))
    error_message = "project must be 3-12 lowercase letters or digits, starting with a letter (it is reused in the ACR name)."
  }
}

variable "environment" {
  description = "Deployment environment."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be one of: dev, test, prod."
  }
}

variable "location" {
  description = "Azure region for all resources."
  type        = string
  default     = "northeurope"
}

variable "tags" {
  description = "Extra tags merged into the default tags on every resource."
  type        = map(string)
  default     = {}
}

# ---- Container registry ------------------------------------------------------

variable "acr_sku" {
  description = "ACR SKU. Basic is enough for a PoC; Premium is needed for private endpoints and geo-replication."
  type        = string
  default     = "Basic"

  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.acr_sku)
    error_message = "acr_sku must be Basic, Standard or Premium."
  }
}

# ---- AKS ---------------------------------------------------------------------

variable "kubernetes_version" {
  description = "AKS Kubernetes version (minor, e.g. \"1.33\"). null uses the region default."
  type        = string
  default     = null
}

variable "node_vm_size" {
  description = "VM size for the system node pool."
  type        = string
  default     = "Standard_B2s"
}

variable "node_count" {
  description = "Number of nodes in the system node pool."
  type        = number
  default     = 1

  validation {
    condition     = var.node_count >= 1 && var.node_count <= 5
    error_message = "node_count must be between 1 and 5 for this PoC."
  }
}

variable "pod_cidr" {
  description = "Pod CIDR for Azure CNI Overlay. Pods do not consume VNet IPs and this range is never routed outside the cluster."
  type        = string
  default     = "100.64.0.0/16"

  validation {
    condition     = can(cidrhost(var.pod_cidr, 0))
    error_message = "pod_cidr must be a valid CIDR block."
  }
}

variable "api_authorized_ip_ranges" {
  description = "CIDRs allowed to reach the AKS API server. Empty means open to all (auth is still Entra ID only). GitHub-hosted runners use changing IPs, so restricting this needs self-hosted runners."
  type        = list(string)
  default     = []
}

variable "cluster_admin_object_ids" {
  description = "Entra ID object IDs (users or groups) granted AKS RBAC Cluster Admin. Needed because local accounts are disabled."
  type        = list(string)
  default     = []
}

variable "app_namespace" {
  description = "Kubernetes namespace the application is deployed into. The deploy identity can only write here."
  type        = string
  default     = "platform-exercise"
}

# ---- GitHub Actions OIDC -----------------------------------------------------

variable "github_repository" {
  description = "GitHub repository in owner/name form that is allowed to log in to Azure."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must be in the form owner/name."
  }
}

variable "github_oidc_subjects" {
  description = "Parts of the GitHub OIDC subject claim (after repo:<owner>/<name>:) that may use the deploy identity. Pull requests are deliberately not included."
  type        = list(string)
  default = [
    "ref:refs/heads/main",
    "environment:dev",
  ]
}
