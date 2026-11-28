terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.14"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial backend configuration: the values live in backend.hcl, which
  # scripts/bootstrap-tfstate.sh generates.
  #   terraform init -backend-config=backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  features {}
  # The subscription is taken from ARM_SUBSCRIPTION_ID or the current
  # `az login` context, so nothing environment-specific is hard-coded.
  # Entra ID auth for the state blob means no storage account keys are used.
  storage_use_azuread = true
}
