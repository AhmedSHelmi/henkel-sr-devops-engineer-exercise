# Platform Engineer / DevOps Engineer – Interview Exercise

A small Go HTTP service, containerised, provisioned on Azure with Terraform and
delivered through a CI/CD pipeline. Later sections add security hardening, a
multi-cloud network design and an observability design.

## Repository layout

```
.
├── app/                  # Go service + Dockerfile
├── infra/                # Terraform (main.tf, variables.tf, outputs.tf)
├── k8s/                  # Kubernetes manifests
├── scripts/              # Idempotent one-time bootstrap scripts
├── .github/workflows/    # CI/CD pipeline (GitHub Actions)
└── docs/                 # network-design.md, observability.md, security evidence
```

## Deviation from the brief: GitHub Actions instead of Azure DevOps

The brief gives `.azuredevops/pipeline.yaml` as an example. For this proof of
concept the pipeline is implemented in **GitHub Actions**
(`.github/workflows/`) instead, because:

- **Easier PoC setup:** the code and the pipeline live in one place; there is
  no separate Azure DevOps organisation, project, agent pool or service
  connection to create and grant reviewers access to.
- **Cost:** GitHub-hosted runners are free for public repositories and include
  free minutes for private ones. Azure DevOps needs a free parallel-job grant
  request or a paid parallel job for Microsoft-hosted agents.
- **Same security model:** GitHub Actions authenticates to Azure with OIDC
  (workload identity federation) exactly like an Azure DevOps service
  connection would, so no long-lived secrets are stored in either case.

The target cloud is still **Azure** (ACR + AKS). The pipeline design (stages,
templates/reusable workflows, caching, OIDC) maps 1:1 onto Azure DevOps YAML
if that is required later.

## Part 1 – The application

| Item | Value |
|---|---|
| Language | Go 1.24, standard library only (no third-party dependencies) |
| Endpoints | `GET /health` → `{"status":"ok","version":"<sha>"}`, `GET /` → hello |
| Port | `8080` (overridable with `PORT`) |
| Logging | JSON to stdout (`log/slog`), ready for log collection |
| Shutdown | Graceful on `SIGTERM`, 10 s drain, for Kubernetes rolling updates |

### Run locally

```bash
# Tests
cd app && go test -v ./...

# Container
docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/
docker run --rm -p 8080:8080 platform-exercise:local
curl -s localhost:8080/health
```

### Dockerfile design decisions

- **Multi-stage build:** the Go toolchain (~250 MB) stays in the build stage;
  only the static binary is copied into the runtime image.
- **`distroless/static-debian12:nonroot` runtime:** no shell, no package
  manager, runs as UID 65532. Expected image size is ~8 MB (~2 MB base + ~6 MB
  binary).
- **Layer caching:** `go.mod` is copied and downloaded before the source, so
  dependency layers are rebuilt only when dependencies change. BuildKit cache
  mounts keep the Go module and build caches across builds without adding them
  to image layers.
- **Small binary:** `CGO_ENABLED=0`, `-trimpath`, `-ldflags "-s -w"` (no debug
  symbols); the version is injected at build time.
- **Self health check:** the image has no `curl`, so the binary has a
  `-healthcheck` flag used by Docker `HEALTHCHECK`. Kubernetes uses its own
  HTTP probes instead.
- **Server timeouts:** explicit read, write and idle timeouts protect against
  slow-client (Slowloris-style) connections.

## Part 2 – Infrastructure as Code

Terraform in `infra/` (`versions.tf`, `main.tf`, `variables.tf`, `outputs.tf`)
provisions:

| Resource | Notes |
|---|---|
| Resource group | `rg-<project>-<env>`, all resources tagged |
| Azure Container Registry | Admin user **disabled**; Entra ID roles only |
| AKS | Free tier, 1 × `Standard_B2s`, Azure CNI Overlay + Cilium (NetworkPolicy enforced), local accounts disabled, Entra ID + Azure RBAC, OIDC issuer + workload identity on, automatic patch upgrades |
| User-assigned identity `id-<name>-github` | Used by GitHub Actions through **OIDC federated credentials**: no client secret exists |

### Identities and permissions

| Identity | Role | Scope | Why |
|---|---|---|---|
| AKS kubelet identity | `AcrPull` | ACR | Nodes pull images with no `imagePullSecrets` |
| GitHub deploy identity | `AcrPush` | ACR | Push images |
| GitHub deploy identity | `AKS Cluster User Role` | AKS | Fetch a non-admin kubeconfig |
| GitHub deploy identity | `AKS RBAC Writer` | **app namespace only** | Deploy workloads, nothing cluster-wide |
| Cluster admins (variable) | `AKS RBAC Cluster Admin` | AKS | Human break-glass and bootstrap, because local accounts are disabled |

The federated credentials trust only `repo:<owner>/<repo>:ref:refs/heads/main`
and `repo:<owner>/<repo>:environment:dev`, so pull requests and forks cannot
get Azure tokens.

### Bootstrap and run (one time, as an admin)

Prerequisites: `az`, `terraform >= 1.9`, `kubectl`, `kubelogin`, `gh`, `jq`,
and **Owner** (or Contributor + User Access Administrator) on the
subscription, because Terraform creates role assignments.

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

# 1. Remote state: storage account with Entra ID auth, versioning, soft delete
scripts/bootstrap-tfstate.sh

# 2. Infrastructure
cd infra
cp terraform.tfvars.example terraform.tfvars   # set github_repository + your object ID
terraform init -backend-config=backend.hcl
terraform plan -out=tfplan
terraform apply tfplan
cd ..

# 3. Namespace (the pipeline identity is namespace-scoped, so it cannot create it)
scripts/bootstrap-cluster.sh

# 4. Hand the (non-secret) identifiers to GitHub Actions
scripts/set-github-vars.sh <owner>/<repo>
```

Every step is idempotent and can be re-run safely.

### IaC design decisions

- **Remote state with no keys:** the azurerm backend uses `use_azuread_auth`.
  The state storage account has shared-key access and public blob access
  disabled, with versioning and soft delete so state can be recovered.
- **Infrastructure is applied by a human, the app by the pipeline.** Creating
  role assignments needs Owner-level rights; giving those to CI would make
  the pipeline the most privileged identity in the subscription. A separate
  plan-on-PR / apply-with-approval infra workflow with its own identity is
  listed as an improvement.
- **Azure CNI Overlay:** pods get IPs from `100.64.0.0/16`, which is never
  routed outside the cluster, so pod ranges cannot overlap with other
  networks (relevant to the multi-cloud design in Section 3).
- **Public API server, Entra-only auth:** GitHub-hosted runners have changing
  IPs, so a private cluster or IP allow-list would need self-hosted runners.
  See the Security section for this trade-off.
- **Variables with validation** for names, environment, node count and CIDRs,
  so bad input fails at `plan` rather than halfway through `apply`.

## Part 3 – CI/CD pipeline

Two workflows in `.github/workflows/`:

```
ci-cd.yaml                                         deploy.yaml (reusable)
┌──────────┐   ┌────────────────────────────┐    ┌─────────────────────────────────┐
│  test    │──▶│ build                      │──▶ │ deploy (environment: dev)       │
│ vet      │   │ build + load (gha cache)   │    │ OIDC login → kubelogin          │
│ go test  │   │ non-root check             │    │ kustomize set image @digest     │
│ -race    │   │ run container, /health     │    │ server-side dry run → apply     │
└──────────┘   │ ── main only ──            │    │ rollout status (auto-rollback)  │
               │ OIDC login → push → digest │    │ smoke test /health + version    │
               └────────────────────────────┘    └─────────────────────────────────┘
```

| Trigger | What runs |
|---|---|
| Pull request | test + build + container smoke test. **No Azure login, no push, no deploy.** |
| Push to `main` / manual | everything, ending in a verified deploy to `dev` |

### Pipeline design decisions

- **Build once, promote the digest:** the image is built and tested in the
  runner, then pushed; the deploy uses `image@sha256:…`, so exactly the
  tested bytes reach the cluster.
- **Caching:** Go module/build cache via `setup-go`, Docker layer cache via
  BuildKit's `type=gha` backend, plus cache mounts inside the Dockerfile.
- **Secret handling:** there are **no secrets** in the repository or in
  GitHub. The workflow exchanges a GitHub OIDC token for an Azure token
  (federated credential on a user-assigned identity). ACR access uses a
  short-lived token from `az acr login`; kubectl uses Entra ID through
  `kubelogin`. All IDs are stored as non-secret repository **variables**.
- **Least privilege:** the workflow defaults to `contents: read`; only the
  build and deploy jobs request `id-token: write`.
- **Reusability:** deployment is a reusable workflow parameterised by
  environment, so test/prod is one more `uses:` block with its own GitHub
  environment protection rules (required reviewers, branch restrictions).
- **Validation, not just "apply succeeded":**
  - the container is started in CI and `/health` is checked;
  - the image is checked to not run as root;
  - `kubectl apply --dry-run=server` catches admission errors (for example
    Pod Security) before changing anything;
  - `rollout status` waits for ready pods and **rolls back automatically** if
    the rollout fails;
  - a smoke test through the Service confirms `/health` reports the **new
    version**, so a rollout that silently kept old pods is caught.
- **Safe re-runs:** `kubectl apply` is declarative, deployments are
  serialised per environment with `concurrency`, and re-running a workflow
  redeploys the same digest.

### Kubernetes manifests (`k8s/base`)

Kustomize base with a Deployment (2 replicas, `maxUnavailable: 0`, readiness
and liveness probes on `/health`, memory limit, no CPU limit to avoid
throttling) and a **ClusterIP** Service. The pod already meets the
namespace's Pod Security `restricted` profile (non-root, read-only root
filesystem, all capabilities dropped, seccomp `RuntimeDefault`, no service
account token).

## Assumptions

- The target cloud is Azure; the reviewers have an Azure subscription or are
  satisfied with plan output and pipeline logs as evidence.

## Known limitations / missing improvements

- Base images are pinned by tag, not digest; Dependabot or Renovate should pin
  and update digests.
- GitHub Actions are pinned by major version tag, not commit SHA.
- Only a `dev` environment is wired up; test/prod would be extra calls of
  the reusable deploy workflow.
- No ingress: the app is reachable only inside the cluster (validated through
  `kubectl port-forward`).
- No infrastructure pipeline: Terraform is applied manually by an admin (see
  Part 2 for why).
