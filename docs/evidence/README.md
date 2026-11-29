# Evidence

Outputs from real runs, collected while following [`docs/TESTING.md`](../TESTING.md).
Text evidence (`*.txt`) is written by `scripts/evidence.sh`; screenshots are
added where a terminal or portal view is the clearest proof.

**Redaction:** subscription, tenant and client IDs, Azure resource IDs that
contain them, the AKS OIDC issuer URL and the local Windows username are
blacked out. They are not secrets, but there is no need to publish them.

## Section 1 – Infrastructure as Code (2026-11-29, Windows / PowerShell)

| # | Screenshot | Shows | TESTING.md step |
|---|---|---|---|
| 1 | [`01-terraform-init.png`](s1/screenshots/01-terraform-init.png) | `terraform init` with the **azurerm remote backend** configured; providers `azurerm v4.81.0` and `random v3.9.1` installed and locked | B2 |
| 2 | [`02-tfstate-resource-group.png`](s1/screenshots/02-tfstate-resource-group.png) | State backend resource group `rg-platformex-tfstate` (North Europe) created by `scripts/bootstrap-tfstate.sh` | B1 |
| 3 | [`03-terraform-apply-progress.png`](s1/screenshots/03-terraform-apply-progress.png) | `terraform apply`: resource group, GitHub deploy identity, **two federated credentials** (`ref:refs/heads/main`, `environment:dev`), ACR and the `AcrPush` role assignment being created | B3 |
| 4 | [`04-terraform-apply-progress-2.png`](s1/screenshots/04-terraform-apply-progress-2.png) | Continuation: `AcrPush` assignment complete, AKS cluster still creating | B3 |
| 5 | [`05-terraform-apply-complete.png`](s1/screenshots/05-terraform-apply-complete.png) | **`Apply complete! Resources: 12 added, 0 changed, 0 destroyed`** and the outputs used as GitHub Actions variables | B3 |

## Notes from this run

- `terraform init` first failed with `403 AuthorizationPermissionMismatch`
  on the state container: the signed-in user had no data-plane role
  (Storage Blob Data Contributor) on the state storage account. Fixed by
  assigning the role and waiting for it to take effect. Root cause: the
  bootstrap script hid a failed role assignment instead of stopping (to be
  fixed so it fails loudly).
- On Windows PowerShell, `-backend-config=backend.hcl` must be quoted
  (`"-backend-config=backend.hcl"`), otherwise PowerShell splits it at the dot.
