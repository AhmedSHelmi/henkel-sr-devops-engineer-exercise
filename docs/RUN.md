# Step-by-step run guide

Everything needed to run, verify and tear down the solution, in order.
Steps 1–3 need only your laptop. Steps 4–9 deploy to Azure and cost a
little money (one small AKS node), so finish with step 11.

| Step | What | Needs Azure? | Time |
|---|---|---|---|
| 0 | Install tools | no | 10 min |
| 1 | Get the code | no | 1 min |
| 2 | Run and test the app locally | no | 5 min |
| 3 | Run the security scans locally | no | 5 min |
| 4 | Sign in to Azure | yes | 2 min |
| 5 | Create the Terraform state backend | yes | 3 min |
| 6 | Provision the infrastructure | yes | 10–15 min |
| 7 | Prepare the cluster namespace | yes | 2 min |
| 8 | Connect GitHub Actions | yes | 5 min |
| 9 | Run the pipeline and verify | yes | 10 min |
| 10 | Regenerate diagrams and the combined doc | no | 2 min |
| 11 | Tear everything down | yes | 10 min |

---

## 0. Install tools

| Tool | Version | Used for |
|---|---|---|
| Git | any | clone, commit hash for the image version |
| Go | 1.24+ | tests, govulncheck |
| Docker (with BuildKit) | 24+ | image build |
| Azure CLI (`az`) | 2.60+ | login, bootstrap |
| Terraform | 1.9+ | infrastructure |
| kubectl + kubelogin | recent | cluster access (`az aks install-cli` installs both) |
| GitHub CLI (`gh`) + `jq` | recent | repository variables |
| Trivy | 0.60+ | vulnerability scans |
| Checkov | 3.x (`pipx install checkov`) | IaC / workflow scans |
| actionlint | 1.7+ | workflow lint (optional) |
| mermaid-cli (`mmdc`) | 11+ (`npm i -g @mermaid-js/mermaid-cli`) | diagram PNG (optional) |

Check:

```bash
go version && docker version --format '{{.Server.Version}}' && az version -o tsv \
  && terraform version && kubectl version --client && kubelogin --version \
  && gh --version && trivy --version && checkov --version
```

## 1. Get the code

```bash
git clone https://github.com/<your-user>/platform-exercise.git
cd platform-exercise
```

Or unzip the provided archive and `cd` into it, then create the GitHub
repository in step 8.

## 2. Run and test the app locally

```bash
# Unit tests
(cd app && go test -v ./...)

# Build the image (version = current commit)
docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/

# Check size and user (expected: ~8 MB, user 65532:65532)
docker image inspect platform-exercise:local --format '{{.Size}} bytes, user={{.Config.User}}'

# Run it with the same hardening Kubernetes uses
docker run -d --rm --name pe -p 8080:8080 --read-only --cap-drop ALL platform-exercise:local
curl -s localhost:8080/health          # {"status":"ok","version":"<sha>"}
docker inspect --format '{{.State.Health.Status}}' pe   # "healthy" after ~30 s
docker stop pe
```

✅ **Expected:** tests pass, `/health` returns `ok` with your commit hash,
the container reports `healthy`.

## 3. Run the security scans locally

```bash
scripts/security-scan.sh
ls docs/security/
```

✅ **Expected:** the Trivy gate prints `GATE: PASS`; Checkov shows
`Failed checks: 0`. Commit the new files in `docs/security/`: they are the
Section 2 evidence.

If the gate fails, follow the policy in the README Security section (fix
if a fix exists; otherwise document it in `.trivyignore.yaml` with a reason
and an expiry date).

## 4. Sign in to Azure

You need **Owner** (or Contributor + User Access Administrator) on the
subscription, because Terraform creates role assignments.

```bash
az login
az account set --subscription "<subscription name or id>"
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

# Required resource providers (safe to re-run)
for p in Microsoft.ContainerService Microsoft.ContainerRegistry Microsoft.ManagedIdentity Microsoft.Storage; do
  az provider register --namespace $p
done
```

## 5. Create the Terraform state backend

```bash
scripts/bootstrap-tfstate.sh northeurope
cat infra/backend.hcl
```

✅ **Expected:** `infra/backend.hcl` exists (git-ignored) with your storage
account name. Re-running the script changes nothing.

## 6. Provision the infrastructure

```bash
cd infra
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars:
#   github_repository        = "<your-user>/platform-exercise"
#   cluster_admin_object_ids = ["<output of: az ad signed-in-user show --query id -o tsv>"]

terraform init -backend-config=backend.hcl
terraform fmt -check && terraform validate
terraform plan -out=tfplan
terraform apply tfplan
terraform output
cd ..
```

✅ **Expected:** about 12 resources created; outputs show `acr_login_server`,
`aks_name` and the `github_actions_variables` map.

> If `Standard_B2s` is not available in your region or subscription, set
> `node_vm_size` (for example `Standard_B2als_v2`) or `location` in
> `terraform.tfvars` and re-run `plan`.

## 7. Prepare the cluster namespace

```bash
scripts/bootstrap-cluster.sh
kubectl get ns platform-exercise --show-labels
```

✅ **Expected:** the namespace exists with
`pod-security.kubernetes.io/enforce=restricted`.

## 8. Connect GitHub Actions

```bash
# Create the repository (skip if it exists) and push
gh repo create <your-user>/platform-exercise --private --source . --push

# Copy the non-secret IDs into repository variables
scripts/set-github-vars.sh <your-user>/platform-exercise
gh variable list --repo <your-user>/platform-exercise
```

Then in GitHub → **Settings → Environments**, create an environment named
**`dev`** (optionally add yourself as a required reviewer). The OIDC trust
in Terraform only accepts `main` and `environment:dev`.

✅ **Expected:** 8 variables listed (`AZURE_CLIENT_ID`, `ACR_NAME`, …).
**No secrets** are needed.

## 9. Run the pipeline and verify

```bash
gh workflow run ci-cd.yaml --repo <your-user>/platform-exercise --ref main
gh run watch --repo <your-user>/platform-exercise
```

✅ **Expected:** jobs `test`, `sca`, `iac` → `build` → `deploy-dev` all
green. The run summary shows the image size, the pushed digest and
"Deployed … to dev ✅".

Verify yourself:

```bash
kubectl -n platform-exercise get deploy,pods,svc,networkpolicy,pdb
kubectl -n platform-exercise port-forward svc/platform-exercise 18080:80 &
curl -s localhost:18080/health      # version = latest commit
kill %1
```

Also try a pull request: it should run tests, scans and the build, but
**skip** the Azure login, push and deploy.

Save evidence for the reviewers: links to the green run, the run summary,
and the `trivy-fs-report`, `checkov-report` and `image-scan-and-sbom`
artifacts.

## 10. Regenerate diagrams and the combined doc

Only needed after changing the docs:

```bash
mmdc -i docs/network-diagram.mmd -o docs/network-diagram.png -b white -s 2
python3 scripts/build-solution.py
git add docs && git commit -m "docs: regenerate diagram and SOLUTION.md"
```

## 11. Tear everything down

```bash
cd infra && terraform destroy && cd ..
# State backend (only when you no longer need the state history)
az group delete -n rg-platformex-tfstate --yes --no-wait
```

✅ **Expected:** `rg-platformex-dev` and the state resource group are gone.
Note in the README that the environment was torn down on purpose, to save
cost.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `AADSTS70021: No matching federated identity record` in `azure/login` | Workflow ran from a ref/environment not in `github_oidc_subjects`, or the repository name differs | Check `github_repository` in tfvars matches `owner/name` exactly; deploy job must use environment `dev` |
| `az acr login` unauthorized right after apply | Role assignments can take a few minutes to apply | Re-run the job after ~5 minutes |
| `kubectl` asks for a device code in CI | kubeconfig not converted | The `kubelogin convert-kubeconfig -l azurecli` step must run after `get-credentials` |
| `forbidden: ... cannot create resource "namespaces"` | Expected: the deploy identity is namespace-scoped | Run `scripts/bootstrap-cluster.sh` as an admin (step 7) |
| Server-side dry run rejects the pod | Pod Security `restricted` violation | Check `securityContext` in `k8s/base/deployment.yaml` |
| Rollout times out and rolls back | Image pull or probe failure | `kubectl -n platform-exercise describe pod` / `get events`; check the kubelet `AcrPull` assignment |
| Trivy gate fails | New fixable HIGH/CRITICAL | Bump the base image or Go version; see README policy |
| `terraform apply` fails on `vm_size` | SKU not available in region/subscription | Change `node_vm_size` or `location` |

If you hit something not listed and fix it (or not), record it with the
`log-attempt` skill in `docs/ATTEMPTS.md`: the brief explicitly values that.
