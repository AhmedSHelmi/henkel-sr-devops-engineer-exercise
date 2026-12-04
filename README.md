# Platform Engineer / DevOps Engineer – Interview Exercise

_Submitted as a part of the technical interview._

A small Go HTTP service, containerised, provisioned on Azure with Terraform and
delivered through a CI/CD pipeline. Later sections add security hardening, a
multi-cloud network design and an observability design.

**Start here:** [`docs/RUN.md`](docs/RUN.md) (step-by-step run guide) ·
[`docs/TESTING.md`](docs/TESTING.md) (tests and evidence) ·
[`docs/REFERENCES.md`](docs/REFERENCES.md) (documentation used, per step) ·
[`docs/SOLUTION.md`](docs/SOLUTION.md) (all four sections in one document).

## Repository layout

```
.
├── app/                  # Go service + Dockerfile
├── infra/                # Terraform (main.tf, variables.tf, outputs.tf)
├── k8s/                  # Kubernetes manifests
├── scripts/              # Idempotent bootstrap, scan and doc-build scripts
├── .github/workflows/    # CI/CD pipeline (GitHub Actions)
├── .claude/              # Claude project rules (CLAUDE.md) and skills
└── docs/
    ├── RUN.md            # step-by-step run guide (start here)
    ├── TESTING.md        # tests that produce every evidence file
    ├── REFERENCES.md     # documentation links per step (network in depth)
    ├── evidence/         # test outputs (created by TESTING.md)
    ├── SOLUTION.md       # all four sections in one file (generated)
    ├── network-design.md # Section 3
    ├── observability.md  # Section 4
    ├── alerts.yaml       # Section 4 alert rules
    └── security/         # Section 2 scan evidence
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

## Deviation from the brief: Mermaid instead of draw.io

Diagrams are written in **Mermaid** rather than draw.io. Mermaid is text, so
diagrams are reviewed and versioned in pull requests like code, and GitHub
renders them directly in the Markdown. PNG exports are committed next to
them (`docs/network-diagram.png`, rendered with `mermaid-cli`).

## Part 1 – The application

| Item | Value |
|---|---|
| Language | Go 1.27, standard library only (no third-party dependencies) |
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
ci-cd.yaml                                                  deploy.yaml (reusable)
┌───────────────┐
│ test          │
│ vet, go test, │─┐   ┌─────────────────────────────┐   ┌──────────────────────────────────┐
│ govulncheck   │ │   │ build                       │   │ deploy (environment: dev)        │
├───────────────┤ ├──▶│ build + load (gha cache)    │──▶│ render @digest → Checkov k8s     │
│ sca           │ │   │ non-root check, /health     │   │ OIDC login → kubelogin           │
│ Trivy fs      │─┤   │ Trivy image gate + SBOM     │   │ server-side dry run → apply      │
├───────────────┤ │   │ ── main only ──             │   │ rollout status (auto-rollback)   │
│ iac           │ │   │ OIDC login → push → digest  │   │ smoke test /health + version     │
│ Checkov       │─┘   └─────────────────────────────┘   └──────────────────────────────────┘
└───────────────┘
```

| Trigger | What runs |
|---|---|
| Pull request | test + all scans + build + container smoke test + image scan. **No Azure login, no push, no deploy.** |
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

## Security

Approach: under a time limit, fix what **reduces the blast radius of a
compromise** first (identity, credentials, what reaches production), then
harden the runtime, then document the rest honestly. Every accepted risk is
written next to the code it affects, so the scanners fail on anything new.

### What was hardened, and why

**1. Credentials and identity (highest priority)**

| Control | Why |
|---|---|
| **OIDC workload identity federation**, no client secret, no ACR password, no kubeconfig secret | Nothing long-lived exists that could leak from GitHub, logs or a fork |
| Federated credential trusts only `main` and the `dev` environment | Pull requests and forks cannot obtain Azure tokens |
| Deploy identity: `AcrPush` on one registry + `RBAC Writer` on **one namespace** | A compromised pipeline cannot touch other namespaces, the cluster config or the subscription |
| ACR admin user disabled; AKS local accounts disabled; Entra ID + Azure RBAC | No shared or static credentials anywhere |
| Kubelet identity `AcrPull`; no `imagePullSecrets` | No registry secrets inside the cluster |
| Terraform state: Entra ID auth, shared keys disabled, versioning + soft delete | State often contains sensitive values; no storage key to leak |
| Workflow `permissions: contents: read` by default; `id-token: write` only where needed; `persist-credentials: false` | Limits what a malicious step can do with the GitHub token |

**2. Supply chain: what is allowed to reach the cluster**

| Control | Why |
|---|---|
| **Scan before push**: the image is built, scanned, then pushed | A vulnerable image never lands in the registry |
| Deploy by **digest**; the deploy workflow rejects non-digest references | The deployed bytes are exactly the scanned bytes |
| All GitHub Actions pinned to **full commit SHAs**; Dependabot updates them | A moved or compromised tag (as in the 2025 `tj-actions` incident) cannot inject code |
| Workflow inputs passed via `env`, never inline in `run:` | Prevents script injection |
| SBOM (CycloneDX) generated per build | Lets future CVEs be checked against what was shipped |
| No third-party Go dependencies | The smallest possible dependency attack surface |

**3. Container and runtime**

| Control | Why |
|---|---|
| `distroless/static:nonroot`, UID 65532, no shell or package manager | Little for an attacker to use after a compromise; also tiny image |
| CI asserts the image user is not root and runs it `--read-only --cap-drop ALL` | Proves the image works under hardened settings, not only claims it |
| Pod: `runAsNonRoot`, read-only root FS, `drop: [ALL]`, no privilege escalation, seccomp `RuntimeDefault`, no SA token | Pod Security **restricted** profile |
| Namespace enforces Pod Security `restricted`; Azure Policy add-on enabled | A non-compliant manifest is rejected at admission (and caught earlier by the server-side dry run) |
| **Default-deny NetworkPolicy** (ingress + egress); only TCP 8080 inbound | The app makes no outbound calls, so even a compromised pod cannot reach anything |
| HTTP server timeouts, memory limit, PDB | Basic resilience against slow clients and disruption |

### Pipeline security gates

| Scan | Tool | Where | Fails the build on |
|---|---|---|---|
| Go dependencies + stdlib (reachability-aware) | `govulncheck` | `test` job | any called vulnerable function |
| Dependencies + committed secrets | Trivy `fs` | `sca` job | fixable **HIGH/CRITICAL**, any secret |
| Terraform, workflows, secrets | Checkov | `iac` job | any check not explicitly skipped |
| Container image | Trivy `image` | `build` job, **before push** | fixable **HIGH/CRITICAL** |
| Rendered Kubernetes manifests | Checkov | `deploy` job, **before apply** | any check not explicitly skipped |

**Policy for High/Critical findings: the build fails.** The `build` job
`needs` all scan jobs, so nothing is pushed or deployed. Details:

- **Fixable HIGH/CRITICAL → fail.** These are actionable now: bump the base
  image or dependency.
- **Unfixed HIGH/CRITICAL → reported, not blocking** (`--ignore-unfixed`).
  Blocking on something nobody can fix only teaches teams to disable the
  scanner. They remain visible in the SARIF report and code scanning.
- **Exceptions** go in `.trivyignore.yaml` with a justification and an
  `expired_at` date, after which the finding fails the build again, so
  accepted risk cannot become permanent by accident.
- Full reports (all severities) are kept as SARIF artifacts and uploaded to
  GitHub code scanning where available.

### Evidence

Scan output is committed under `docs/security/`:

| File | Content |
|---|---|
| `checkov-terraform.txt` | 14 passed, 0 failed, **16 skipped with reasons** |
| `checkov-k8s.txt` | Rendered manifests: 89 passed, 0 failed, 1 skipped (no CPU limit, by design) |
| `checkov-workflows.txt` | GitHub Actions + secrets: 180 passed, 0 failed |
| `trivy-image.txt`, `trivy-fs.txt`, `govulncheck.txt`, `image-info.txt` | Generated by `scripts/security-scan.sh`; the same scans run on every pipeline run (see the artifacts) |

### Trade-offs made under the time limit

Each one is a `#checkov:skip` with its reason in `infra/main.tf`.

| Accepted | Why | Compensating control |
|---|---|---|
| **Public AKS API server** | A private cluster or IP allow-list needs self-hosted runners in the VNet (more cost and setup than the PoC justifies) | Entra-only auth, local accounts off, namespace-scoped deploy identity |
| **Public ACR endpoint (Basic SKU)** | Private endpoints, retention, quarantine and geo-replication need Premium (~10× cost) | Entra-only access, scan-before-push, deploy by digest |
| No Defender for Containers | Paid plan | Pipeline Trivy gate + SBOM |
| No CMK / encryption at host / ephemeral OS disk | Key Vault + disk encryption set, a subscription feature flag, and a bigger VM size respectively | Platform-managed encryption at rest is on by default |
| Single node pool, Free tier | Cost | PDB + 2 replicas |
| Unfixed CVEs do not block | See the policy above | Visible in reports; re-evaluated when a fix ships |

### What I would fix next, in order

1. **Private AKS + private ACR** (Premium) with self-hosted runners (or
   managed runners in the VNet); removes both public endpoints.
2. **Image signing** with cosign / Notation, and admission that **only
   allows signed images from this ACR** (Ratify + Azure Policy, or Kyverno).
3. **Pin base images by digest** (Dependabot/Renovate keeps them updated).
4. **Separate identities** for push and deploy, and a separate Terraform
   pipeline identity with plan-on-PR and approval-gated apply.
5. **Branch protection**: required reviews, required status checks, signed
   commits; GitHub environment reviewers for anything above `dev`.
6. Defender for Containers / runtime detection (Falco or Tetragon with
   Cilium), and Azure Monitor audit logs for the control plane.
7. Encryption at host, a dedicated user node pool, `step-security/harden-runner`
   for egress control on CI runners.

## Section 3 – Network design

See [`docs/network-design.md`](docs/network-design.md): topology, CIDR plan,
connectivity selection, DNS flow, traffic flow and security controls for
EKS frontend → AKS backend → Azure PostgreSQL with no public endpoints.

## Section 4 – Observability

See [`docs/observability.md`](docs/observability.md) (OpenTelemetry + Grafana
stack, golden signals, SLOs and error budget policy, three dashboards,
logging with W3C trace correlation, retention, and a plan for finding the
current latency spikes) and [`docs/alerts.yaml`](docs/alerts.yaml)
(multi-window burn-rate alerts for availability, latency and error rate,
plus cause-based tickets).

## AI assistance

The brief allows AI assistants. Claude was used as a pair programmer; the
project rules it follows (taken from the brief: own and understood work,
honest evidence, documented attempts) and the reusable skills are in
[`.claude/`](.claude/CLAUDE.md).

## Assumptions

- The target cloud is Azure; the reviewers have an Azure subscription or are
  satisfied with plan output and pipeline logs as evidence.

## Known limitations / missing improvements

- Problems hit during the work and how they were resolved are logged in
  [`docs/ATTEMPTS.md`](docs/ATTEMPTS.md).

- Base images are pinned by tag, not digest (Dependabot keeps the tags
  current; digest pinning is a follow-up, see Security).
- Only a `dev` environment is wired up; test/prod would be extra calls of
  the reusable deploy workflow.
- No ingress: the app is reachable only inside the cluster (validated through
  `kubectl port-forward`).
- No infrastructure pipeline: Terraform is applied manually by an admin (see
  Part 2 for why).
