# Platform Engineer / DevOps Engineer – Combined Solution

> **Generated file.** Built by `scripts/build-solution.py` from `README.md` and `docs/`. Edit those sources, then re-run the script.

## Contents

1. [Overview and deviations from the brief](#overview-and-deviations-from-the-brief)
2. [Section 1 – Platform Engineering Baseline](#section-1--platform-engineering-baseline)
3. [Section 2 – Security Hardening](#section-2--security-hardening)
4. [Section 3 – Connectivity & Network Engineering](#section-3--connectivity--network-engineering)
5. [Section 4 – SRE, Observability & Reliability](#section-4--sre-observability--reliability)
6. [Assumptions and known limitations](#assumptions-and-known-limitations)
7. [How to run](#how-to-run)
8. [How to test and produce evidence](#how-to-test-and-produce-evidence)
9. [Appendix – key files](#appendix--key-files)

## Overview and deviations from the brief

_Submitted as a part of the technical interview._

A small Go HTTP service, containerised, provisioned on Azure with Terraform and
delivered through a CI/CD pipeline. Later sections add security hardening, a
multi-cloud network design and an observability design.

**Start here:** [`docs/RUN.md`](RUN.md) (step-by-step run guide) ·
[`docs/TESTING.md`](TESTING.md) (tests and evidence) ·
[`docs/REFERENCES.md`](REFERENCES.md) (documentation used, per step) ·
[`docs/SOLUTION.md`](SOLUTION.md) (all four sections in one document).

### Repository layout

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

### GitHub Actions instead of Azure DevOps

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

### Mermaid instead of draw.io

Diagrams are written in **Mermaid** rather than draw.io. Mermaid is text, so
diagrams are reviewed and versioned in pull requests like code, and GitHub
renders them directly in the Markdown. PNG exports are committed next to
them (`docs/network-diagram.png`, rendered with `mermaid-cli`).

## Section 1 – Platform Engineering Baseline

### Part 1 – Containerize an application

| Item | Value |
|---|---|
| Language | Go 1.27, standard library only (no third-party dependencies) |
| Endpoints | `GET /health` → `{"status":"ok","version":"<sha>"}`, `GET /` → hello |
| Port | `8080` (overridable with `PORT`) |
| Logging | JSON to stdout (`log/slog`), ready for log collection |
| Shutdown | Graceful on `SIGTERM`, 10 s drain, for Kubernetes rolling updates |

#### Run locally

```bash
# Tests
cd app && go test -v ./...

# Container
docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/
docker run --rm -p 8080:8080 platform-exercise:local
curl -s localhost:8080/health
```

#### Dockerfile design decisions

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

### Part 2 – Infrastructure as Code

Terraform in `infra/` (`versions.tf`, `main.tf`, `variables.tf`, `outputs.tf`)
provisions:

| Resource | Notes |
|---|---|
| Resource group | `rg-<project>-<env>`, all resources tagged |
| Azure Container Registry | Admin user **disabled**; Entra ID roles only |
| AKS | Free tier, 1 × `Standard_B2s`, Azure CNI Overlay + Cilium (NetworkPolicy enforced), local accounts disabled, Entra ID + Azure RBAC, OIDC issuer + workload identity on, automatic patch upgrades |
| User-assigned identity `id-<name>-github` | Used by GitHub Actions through **OIDC federated credentials**: no client secret exists |

#### Identities and permissions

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

#### Bootstrap and run (one time, as an admin)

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

#### IaC design decisions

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

### Part 3 – CI/CD pipeline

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

#### Pipeline design decisions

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

#### Kubernetes manifests (`k8s/base`)

Kustomize base with a Deployment (2 replicas, `maxUnavailable: 0`, readiness
and liveness probes on `/health`, memory limit, no CPU limit to avoid
throttling) and a **ClusterIP** Service. The pod already meets the
namespace's Pod Security `restricted` profile (non-root, read-only root
filesystem, all capabilities dropped, seccomp `RuntimeDefault`, no service
account token).

## Section 2 – Security Hardening

Approach: under a time limit, fix what **reduces the blast radius of a
compromise** first (identity, credentials, what reaches production), then
harden the runtime, then document the rest honestly. Every accepted risk is
written next to the code it affects, so the scanners fail on anything new.

#### What was hardened, and why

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

#### Pipeline security gates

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

#### Evidence

Scan output is committed under `docs/security/`:

| File | Content |
|---|---|
| `checkov-terraform.txt` | 14 passed, 0 failed, **16 skipped with reasons** |
| `checkov-k8s.txt` | Rendered manifests: 89 passed, 0 failed, 1 skipped (no CPU limit, by design) |
| `checkov-workflows.txt` | GitHub Actions + secrets: 180 passed, 0 failed |
| `trivy-image.txt`, `trivy-fs.txt`, `govulncheck.txt`, `image-info.txt` | Generated by `scripts/security-scan.sh`; the same scans run on every pipeline run (see the artifacts) |

#### Trade-offs made under the time limit

Each one is a `#checkov:skip` with its reason in `infra/main.tf`.

| Accepted | Why | Compensating control |
|---|---|---|
| **Public AKS API server** | A private cluster or IP allow-list needs self-hosted runners in the VNet (more cost and setup than the PoC justifies) | Entra-only auth, local accounts off, namespace-scoped deploy identity |
| **Public ACR endpoint (Basic SKU)** | Private endpoints, retention, quarantine and geo-replication need Premium (~10× cost) | Entra-only access, scan-before-push, deploy by digest |
| No Defender for Containers | Paid plan | Pipeline Trivy gate + SBOM |
| No CMK / encryption at host / ephemeral OS disk | Key Vault + disk encryption set, a subscription feature flag, and a bigger VM size respectively | Platform-managed encryption at rest is on by default |
| Single node pool, Free tier | Cost | PDB + 2 replicas |
| Unfixed CVEs do not block | See the policy above | Visible in reports; re-evaluated when a fix ships |

#### What I would fix next, in order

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

## Section 3 – Connectivity & Network Engineering

**Scope:** frontend on AWS EKS, backend API on Azure AKS, PostgreSQL on Azure,
connected privately with **no public endpoints**.

### 1. Assumptions

| # | Assumption |
|---|---|
| A1 | Users are internal and reach the frontend over the corporate WAN (already connected to AWS). If public users were needed, the only exception would be one controlled entry point: CloudFront + WAF → **internal** ALB. |
| A2 | The frontend is server-side (SSR/BFF): **pods** call the backend, browsers never do. So only the EKS VPC needs routes to Azure, not every user. |
| A3 | Regions: AWS `eu-central-1` and Azure `germanywestcentral`, both in Frankfurt. This keeps the cross-cloud round trip to a few milliseconds. |
| A4 | Enterprise IPAM owns `10.0.0.0/8`; this application gets the ranges below. `100.64.0.0/10` is reserved for pod ranges that are never routed. |
| A5 | One production region per cloud; a DR region repeats the same pattern with its own CIDRs. |

### 2. Topology

```mermaid
flowchart LR
  subgraph CORP["Corporate network"]
    U["Internal users"]
    CDNS["Corporate DNS<br/>conditional forwarders"]
  end

  subgraph AWS["AWS eu-central-1"]
    DXGW["Direct Connect<br/>Gateway"]
    TGW["Transit Gateway"]
    subgraph VPC["EKS VPC 10.10.0.0/16"]
      ALB["Internal ALB<br/>(private subnets)"]
      subgraph EKS["EKS (private API)"]
        FE["Frontend pods<br/>100.66.0.0/16 (custom networking)"]
      end
      R53IN["Route 53 Resolver<br/>inbound 10.10.250.10"]
      R53OUT["Route 53 Resolver<br/>outbound + forward rules"]
    end
  end

  subgraph EX["Cloud exchange (Frankfurt)<br/>2 x Megaport MCR, diverse sites"]
    MCR["Virtual routers<br/>BGP + BFD"]
  end

  subgraph AZ["Azure Germany West Central"]
    subgraph HUB["Hub VNet 10.20.0.0/22"]
      ERGW["ExpressRoute GW<br/>(zone-redundant)"]
      VPNGW["VPN GW<br/>(backup path)"]
      AFW["Azure Firewall<br/>10.20.0.68"]
      DNSR["DNS Private Resolver<br/>in 10.20.1.4 / out"]
    end
    subgraph SPOKE["AKS spoke VNet 10.21.0.0/16"]
      ILB["Internal LB 10.21.16.10<br/>Istio ingress gateway"]
      subgraph AKS["AKS (private cluster)"]
        BE["Backend API pods<br/>overlay 100.64.0.0/16"]
      end
      PE["Private Endpoint<br/>10.21.17.4"]
    end
    PG[("PostgreSQL<br/>Flexible Server<br/>public access disabled")]
    PDZ["Private DNS zones<br/>privatelink.postgres…<br/>azure.internal.example.com"]
  end

  U -->|"WAN"| TGW
  TGW --> ALB --> FE
  FE -->|"HTTPS + JWT<br/>api.azure.internal.example.com"| TGW
  TGW --- DXGW
  DXGW ===|"Transit VIF (private)"| MCR
  MCR ===|"ER private peering"| ERGW
  TGW -.->|"Site-to-site IPsec (backup)"| VPNGW
  ERGW --> AFW
  VPNGW --> AFW
  AFW -->|"allow 10.10.0.0/17 → 10.21.16.10:443"| ILB --> BE
  BE -->|"TLS 5432, Entra auth"| PE --> PG
  R53OUT -.->|"DNS over private link"| DNSR
  DNSR -.-> PDZ
  CDNS -.-> R53IN
  CDNS -.-> DNSR
```

PNG export: [`network-diagram.png`](network-diagram.png)
(source: [`network-diagram.mmd`](network-diagram.mmd)).

**Why hub-and-spoke on both sides:** Transit Gateway and the Azure hub are
the single place where cross-cloud routes, inspection and DNS forwarding
live. Adding another app is a new spoke/attachment, not another link.
Azure Virtual WAN is the managed alternative to a self-built hub once there
are more than about 5 spokes or regions.

### 3. CIDR plan

| Network | CIDR | Routed cross-cloud? | Notes |
|---|---|---|---|
| **AWS EKS VPC** | `10.10.0.0/16` | ✅ advertised | |
| ├ Node subnets (3 AZ) | `10.10.0.0/19`, `.32.0/19`, `.64.0/19` | ✅ | Nodes, internal ALB |
| ├ TGW attachment subnets | `10.10.240.0/28` ×3 | ✅ | Dedicated, so route tables stay simple |
| ├ Endpoint subnets | `10.10.250.0/24` | ✅ | Route 53 Resolver endpoints, VPC endpoints |
| ├ EKS pods (secondary CIDR) | `100.66.0.0/16` | ❌ | VPC CNI custom networking; SNAT to node IP when leaving the VPC |
| └ EKS service CIDR | `172.20.0.0/16` | ❌ | Inside the cluster only |
| **Azure hub VNet** | `10.20.0.0/22` | ✅ advertised | |
| ├ `GatewaySubnet` | `10.20.0.0/26` | ✅ | ExpressRoute + VPN gateways |
| ├ `AzureFirewallSubnet` | `10.20.0.64/26` | ✅ | |
| ├ DNS resolver inbound / outbound | `10.20.1.0/28`, `10.20.1.16/28` | ✅ | Delegated subnets |
| **Azure AKS spoke VNet** | `10.21.0.0/16` | ✅ advertised | Peered to hub (uses hub gateways) |
| ├ AKS nodes | `10.21.0.0/20` | ✅ | |
| ├ Internal ingress | `10.21.16.0/24` | ✅ | Static ILB IP `10.21.16.10` |
| ├ Private endpoints | `10.21.17.0/24` | ❌ not needed by AWS | Postgres PE `10.21.17.4` |
| ├ AKS pods (CNI Overlay) | `100.64.0.0/16` | ❌ | Matches Section 1 Terraform `pod_cidr` |
| └ AKS service CIDR | `172.16.0.0/16` | ❌ | Set explicitly: the AKS default `10.0.0.0/16` would collide with enterprise 10/8 space |

Design rules:

- **Only node and ingress ranges are routable.** Pod ranges come from
  `100.64.0.0/10` and are never advertised. This conserves enterprise space
  and makes overlapping pod ranges harmless. Different pod ranges per cluster
  are still used so that logs and flow records stay unambiguous.
- **Summarised BGP advertisements:** AWS advertises `10.10.0.0/16`; Azure
  advertises `10.20.0.0/22` and `10.21.0.0/16`. **No default route** is
  exchanged, so neither cloud can become the other's internet egress.
- Each spoke is sized for 3–4× growth: `/19` per AZ allows EKS prefix
  delegation; `/20` of AKS nodes is about 4,000 nodes, far more than needed.

### 4. Connectivity selection

| Option | Pros | Cons | Verdict |
|---|---|---|---|
| **Site-to-site IPsec VPN** (TGW VPN ↔ Azure VPN GW, BGP, 4 tunnels) | Hours to set up, low cost, encrypted by default | Runs over the internet: variable latency/jitter, about 1.25 Gbps per tunnel, public tunnel endpoints | **Day-1 path and permanent backup** |
| **Direct Connect + ExpressRoute via cloud exchange** (Megaport / Equinix Fabric virtual router) | Private, predictable latency, up to 10 Gbps, SLA-backed, cheaper per GB than internet egress | Weeks of lead time, monthly port/circuit cost, **not encrypted by default** | **Primary path** |
| Public endpoints + TLS + IP allow-lists | Simplest | Violates "no public endpoint"; large attack surface | Rejected |
| Managed multicloud network overlay (e.g. Aviatrix, Alkira) | Single control plane, strong abstraction for a platform team | Licence cost, another vendor in the data path | Revisit when there are many clouds/regions |

**Decision:** two virtual routers at **diverse** Frankfurt sites, each with a
Direct Connect *transit* VIF to the DX Gateway → TGW and an ExpressRoute
private peering to a zone-redundant ER gateway. BGP with BFD gives sub-second
failover between the two. The IPsec VPN stays connected with **AS-path
prepending**, so it only carries traffic if both private paths fail.

**Encryption over the private link:** DX/ER are private but not encrypted.
Instead of an IPsec overlay (CPU-bound, MTU overhead), every flow is
**TLS end to end** (section 6). If compliance requires link-layer encryption,
use MACsec on dedicated 10G+ ports or IPsec over the private VIF.

### 5. DNS flow

Each cloud is authoritative for its own private zones; queries for the other
cloud are **forwarded over the private link**, never resolved publicly.

| Zone | Hosted in | Example record |
|---|---|---|
| `aws.internal.example.com` | Route 53 private hosted zone | `app` → internal ALB |
| `azure.internal.example.com` | Azure Private DNS zone (hub + spoke linked) | `api` → `10.21.16.10` |
| `privatelink.postgres.database.azure.com` | Azure Private DNS zone (spoke linked) | `pg-prod` → `10.21.17.4` |

```mermaid
sequenceDiagram
  autonumber
  participant Pod as Frontend pod (EKS)
  participant Core as CoreDNS
  participant VPCR as VPC resolver (.2)
  participant Out as R53 Resolver outbound
  participant In as Azure DNS Private Resolver inbound 10.20.1.4
  participant Zone as Azure Private DNS zone

  Pod->>Core: api.azure.internal.example.com?
  Core->>VPCR: forward (not cluster.local)
  VPCR->>Out: forwarding rule matches azure.internal.example.com
  Out->>In: UDP/TCP 53 over DX → ER (private)
  In->>Zone: lookup
  Zone-->>In: A 10.21.16.10
  In-->>Out: answer
  Out-->>Pod: 10.21.16.10 (cached by CoreDNS, TTL 60s)
```

- **Reverse direction:** a DNS forwarding ruleset on the Azure resolver's
  outbound endpoint, linked to the spoke, sends `aws.internal.example.com` to
  the Route 53 inbound endpoint. It is only needed if the backend calls AWS.
- **PostgreSQL:** the backend resolves `pg-prod.postgres.database.azure.com`,
  which is a CNAME to `privatelink…`, answered by the private zone with the
  PE address. The zone is **not** forwarded to AWS: the frontend never needs
  to reach the database.
- **Corporate DNS** has conditional forwarders to both inbound endpoints.
- **Failure mode:** DNS forwarding follows the same BGP paths as data, so it
  fails over with them. Short TTLs (60 s) plus CoreDNS caching balance
  failover speed against query load.

### 6. Traffic flow and security controls

```mermaid
sequenceDiagram
  autonumber
  participant User as Internal user
  participant ALB as Internal ALB (AWS)
  participant FE as Frontend pod
  participant Path as TGW → DX → MCR → ER
  participant FW as Azure Firewall (hub)
  participant GW as Istio ingress (ILB 10.21.16.10)
  participant BE as Backend pod
  participant PG as PostgreSQL (PE 10.21.17.4)

  User->>ALB: HTTPS (corp WAN)
  ALB->>FE: HTTPS, SG allows ALB only
  FE->>FE: get Entra token via workload identity federation (EKS SA token)
  FE->>Path: HTTPS + Bearer JWT, src = node IP 10.10.x (SNAT)
  Path->>FW: ER gateway → UDR → firewall
  FW->>GW: allow 10.10.0.0/17 → 10.21.16.10:443, IDPS on
  GW->>BE: mTLS inside mesh, NetworkPolicy allows gateway only
  BE->>BE: validate JWT (issuer, audience, app role)
  BE->>PG: TLS 1.2+, Entra auth via AKS workload identity
  PG-->>User: response back on the same (symmetric) path
```

| Layer | Control |
|---|---|
| **No public exposure** | Internal ALB; private EKS and AKS API servers; AKS `outboundType: userDefinedRouting` (no public LB); Postgres `publicNetworkAccess: Disabled`. Enforced by Azure Policy (deny public IPs / public PaaS access) and an AWS SCP (deny `ec2:AttachInternetGateway` in workload accounts). |
| **Routing** | Only summarised prefixes exchanged; no default route; Postgres PE subnet not advertised to AWS. |
| **Perimeter inspection** | Azure Firewall Premium in the hub. UDRs on `GatewaySubnet` and the AKS subnet force **both directions** through it, avoiding asymmetric drops. Rules allow only EKS node ranges → ILB:443. TLS-aware IDPS. |
| **Segmentation** | AWS security groups (ALB → nodes; nodes → TGW only on 443); Azure NSGs on every subnet; Kubernetes NetworkPolicies on both clusters (VPC CNI network policy, Cilium on AKS) with default deny. |
| **Service identity, no shared secrets** | The frontend's EKS service account token is **federated to an Entra app** (workload identity federation). It gets a short-lived Entra token for the backend API; the backend authorises it by app role. Same pattern backend → Postgres with AKS workload identity. |
| **Encryption in transit** | TLS at the ALB, TLS from frontend to backend (internal CA, certificates from Key Vault via cert-manager), mTLS inside the AKS mesh, TLS to Postgres (`require_secure_transport`). |
| **Visibility** | VPC Flow Logs, VNet flow logs, Azure Firewall logs and DNS resolver query logs feed the SIEM (and the Section 4 dashboards). |

### 7. Scalability, resilience and operations

- **Bandwidth:** start with 1 Gbps hosted connections and an ER gateway sized
  to match; both scale without redesign (larger circuits or ports, a larger
  gateway SKU, ECMP across both MCRs).
- **Availability:** two diverse exchange sites × (DX + ER), plus the VPN
  backup. No single device, site or provider link takes the service down.
- **MTU:** clamp TCP MSS to 1360 on the VPN path. DX/ER carry 1500, so both
  paths behave the same under failover.
- **Cost drivers:** exchange ports and virtual routers, DX/ER circuit fees,
  Azure Firewall hours, cross-cloud egress. Egress over DX is billed at a
  lower rate than internet egress, which also favours the private path.
- **Ownership:** the platform team owns hubs, exchange, DNS forwarding and
  firewall policy as code (Terraform). App teams only request a spoke or
  attachment and get routing, DNS and security baselines by default.

### 8. Risks and open questions

| Risk / question | Mitigation |
|---|---|
| Cross-cloud dependency adds latency and a failure domain to every request | Same metro (A3); timeouts, retries with jitter, and circuit breaking in the frontend; monitored in Section 4 |
| Exchange provider is a shared dependency | Two sites; the VPN backup uses a different provider (the internet) |
| Firewall becomes a throughput bottleneck | Premium SKU autoscale; monitor SNAT/throughput metrics |
| Do external users ever need access? | If yes, add CloudFront + WAF → internal ALB as the single public edge (A1) |

## Section 4 – SRE, Observability & Reliability

**System:** frontend on AWS EKS → backend API on Azure AKS → Azure PostgreSQL,
connected privately (see [network-design.md](network-design.md)).
**Problem:** no observability today; users see **latency spikes and
intermittent failures**. Goal: detect user impact quickly, find the cause
fast, and stop paging on noise.

### 1. Approach and tooling

**Choice: OpenTelemetry for collection + the Grafana stack (Prometheus /
Mimir for metrics, Loki for logs, Tempo for traces, Grafana for dashboards
and alerting).**

| Option | Verdict |
|---|---|
| **OpenTelemetry + Grafana stack** | ✅ One view across both clouds; vendor-neutral instrumentation; metrics, logs and traces linked by `trace_id` and exemplars. Can be self-hosted or bought as Grafana Cloud. |
| Native per cloud (CloudWatch + Azure Monitor) | ❌ as the primary tool: a single request crosses both clouds, so the trace and the dashboards would be split in two. Still used as a **source** for managed-service metrics (DX, ER, Firewall, PostgreSQL). |
| Commercial APM (Datadog, Dynatrace, New Relic) | Strong alternative with less to operate; higher licence cost. OTel instrumentation keeps this option open later. |

```mermaid
flowchart LR
  subgraph AWS["AWS EKS"]
    FE["Frontend<br/>OTel SDK"] --> AGA["OTel Collector<br/>(DaemonSet)"]
    KA["kubelet / cAdvisor<br/>kube-state-metrics"] --> AGA
    AGA --> GWA["OTel Collector<br/>gateway (tail sampling)"]
    CW["CloudWatch<br/>(ALB, DX, TGW)"] --> GWA
  end
  subgraph AZ["Azure AKS"]
    BE["Backend<br/>OTel SDK"] --> AGZ["OTel Collector<br/>(DaemonSet)"]
    KZ["kubelet / cAdvisor<br/>kube-state-metrics<br/>postgres_exporter"] --> AGZ
    AGZ --> GWZ["OTel Collector<br/>gateway (tail sampling)"]
    AM["Azure Monitor<br/>(ER, Firewall, PostgreSQL)"] --> GWZ
  end
  BB["Blackbox probes<br/>corp → frontend<br/>EKS → backend"] --> GWA
  GWA -->|"private link"| OBS
  GWZ -->|"private link"| OBS
  subgraph OBS["Observability backend"]
    M[("Mimir / Prometheus<br/>metrics")]
    L[("Loki<br/>logs")]
    T[("Tempo<br/>traces")]
    G["Grafana<br/>dashboards + alerting"]
  end
  G --> AL["Alertmanager"] --> PD["On-call (PagerDuty/Opsgenie)<br/>+ tickets (Jira)"]
```

- **Instrumentation:** OTel SDK auto-instrumentation for HTTP server/client
  and the database driver; W3C `traceparent` propagation across the
  EKS → AKS hop. Resource attributes: `service.name`, `service.version`
  (git SHA, as in the Section 1 app), `deployment.environment`,
  `cloud.provider`, `k8s.*`.
- **Collectors:** per-node agents gather telemetry and Kubernetes metadata;
  a gateway per cluster does tail sampling, drops PII and batches. Telemetry
  leaves each cloud **over the private link**, never the internet (Section 3).
- **Managed services** (DX, ER, Azure Firewall, PostgreSQL) are scraped from
  CloudWatch and Azure Monitor. Their health and BGP alerts can also stay as
  native cloud alerts, routed to the same on-call system.

### 2. Metrics: the four golden signals

Measured for **each service** (frontend, backend-api) and **each
dependency** (frontend → backend client, backend → PostgreSQL client).

| Signal | Metric (OTel name → Prometheus) | Query basis |
|---|---|---|
| **Request rate** | `http.server.request.duration` → `http_server_request_duration_seconds_count` | `sum by (service, http_route) (rate(...[5m]))` |
| **Error rate** | same, `http_response_status_code=~"5.."` / all | 5xx ratio. 4xx is tracked separately (client errors do not burn the SLO but a spike often means a bad deploy). |
| **Latency** | `..._bucket` (histogram) | p50/p95/p99 via `histogram_quantile`; the SLI is the share of requests under 500 ms |
| **Saturation** | CPU throttling (`container_cpu_cfs_throttled_periods_total`), memory vs limit, **DB pool use** (`db.client.connection.count` / `.max`), PostgreSQL connections/CPU/IOPS, Azure Firewall throughput and SNAT, DX/ER bandwidth use, HPA at max replicas | ratios against limits |

Labels are kept to a bounded set (`service`, `http_route` template, method,
status code, `k8s_namespace`, `cloud`). **Never** user IDs or raw URLs, to
avoid cardinality explosions.

### 3. SLOs and error budgets

| SLO (30-day rolling) | SLI | Target | Error budget |
|---|---|---|---|
| **Availability** | non-5xx requests / all requests, at the frontend and at backend-api (`/health` excluded) | **99.9%** | 0.1% ≈ 43 min of full outage |
| **Latency** | requests served in < 500 ms / all requests | **99%** | 1% of requests may be slower |

Why these numbers: 99.9% is realistic for a two-cloud request path, since a
99.99% target would leave about 4 minutes a month, less than one DX/ER
failover. 500 ms is a default OTel histogram boundary, so the SLI is exact
rather than interpolated; p95 is shown on dashboards with a 250 ms target.

**Error budget policy:** if a service has used **more than 50%** of its
budget, risky changes go behind a feature flag and reliability work is
prioritised. **Budget exhausted:** feature releases freeze for that service
until the budget recovers, except fixes. This gives product and engineering
a shared, objective rule instead of arguments.

### 4. Dashboards

#### 4.1 Executive service health (management KPIs)

Audience: management and product. One screen, no Kubernetes terms.

- Current status per user journey (green / amber / red) from the SLO alerts
- **Availability and latency SLO, 30 days**, against target
- **Error budget remaining** (%) and burn-rate trend
- Request volume (business activity) with week-over-week comparison
- Incidents this month: count, **MTTD / MTTR**, link to postmortems
- Deployment frequency and change failure rate (DORA), from pipeline events

#### 4.2 Application observability

Audience: developers and on-call. Variables: `service`, `route`, `cloud`.

- RED per service and per route: rate, 5xx/4xx ratio, p50/p95/p99
- **Latency heatmap** with **exemplars**: click a slow point → open its trace
  in Tempo, to see whether the time was spent in the frontend, the
  cross-cloud hop, the backend or PostgreSQL
- **Dependency panels:** frontend → backend client latency vs backend server
  latency. The difference is the **network + firewall + ingress** time,
  which separates "the app is slow" from "the path is slow".
- Backend → PostgreSQL: query latency, pool use, wait time for a connection
- Top errors by route and exception type (Loki), linked by `trace_id`
- **Deployment annotations** (git SHA): most incidents start with a change

#### 4.3 Infrastructure observability

Audience: platform team.

- **Clusters (EKS + AKS):** node CPU/memory/disk, pod restarts and OOM kills,
  **CPU throttling by container**, pending pods, HPA replicas vs max
- **Cross-cloud path:** blackbox probe latency and success (EKS → backend),
  DX and ER throughput and BGP state, active path (private vs VPN backup),
  Azure Firewall throughput, latency and SNAT port use
- **DNS:** CoreDNS and resolver query rate, latency, SERVFAIL ratio
- **PostgreSQL:** CPU, memory, IOPS, connections vs `max_connections`,
  replication lag, slow-query count
- Telemetry pipeline health: collector queue length, dropped spans and logs

### 5. Logging

**Format:** structured JSON to stdout, one event per line, collected by the
OTel agent (no log files in containers). Required fields:

```json
{
  "timestamp": "2026-11-28T21:04:05.123Z",
  "level": "ERROR",
  "service": "backend-api",
  "version": "9d65e83",
  "environment": "prod",
  "trace_id": "4bf92f3577b34da6a3ce929d0e0e4736",
  "span_id": "00f067aa0ba902b7",
  "request_id": "4bf92f3577b34da6a3ce929d0e0e4736",
  "http": { "method": "GET", "route": "/orders/{id}", "status": 503, "duration_ms": 1840 },
  "message": "upstream timeout acquiring db connection",
  "error": { "type": "PoolTimeout", "stack": "..." }
}
```

**Correlation IDs:**

- The **W3C `traceparent` header is the correlation ID**. The frontend
  starts (or continues) the trace, passes `traceparent` on the call to the
  backend, and the backend passes it to its database spans. Every log line
  carries `trace_id` and `span_id`, so logs, traces and metric exemplars join
  on one key across both clouds.
- The trace ID is also returned to the client as `X-Request-ID`, so a user's
  support ticket leads straight to the full request trace. The ALB's
  `X-Amzn-Trace-Id` is logged too, to link ALB access logs.

**Rules:** no PII, tokens or passwords in logs (masked by an SDK processor
and again at the gateway collector). `DEBUG` is off in production, or
sampled. Log levels have a meaning: `ERROR` means a request failed and needs
attention, not "something unusual happened".

**Retention:**

| Data | Hot (searchable) | Archive | Why |
|---|---|---|---|
| Application logs | 30 days | 1 year in object storage (cold) | Debugging; compliance look-back |
| Audit and security logs (API server, Entra, firewall, flow logs) | 90 days in SIEM | 1+ year (per policy) | Investigations, regulation |
| Metrics | 30 days at full resolution | 13 months downsampled (5 min) | Year-over-year capacity and SLO trends |
| Traces | 14 days | none | Tail sampling keeps **100% of errors and requests > 500 ms** and about 10% of the rest |

### 6. Alerting

Full rules: [`alerts.yaml`](alerts.yaml) (PrometheusRule; all 31 PromQL
expressions syntax-checked).

**Principle: page on symptoms (users are affected now), ticket on causes.**
CPU at 90% is not an emergency; 5% of checkouts failing is.

| Alert | Type | Condition | Severity |
|---|---|---|---|
| `ErrorBudgetBurnFast` | **Error rate** | 5xx ratio > 14.4× budget over 1 h **and** 5 m | page |
| `ErrorBudgetBurnMedium` | Error rate | > 6× budget over 6 h and 30 m (catches **intermittent** failures) | page |
| `ErrorBudgetBurnSlow` | Error rate | > 3× over 1 d / 1× over 3 d | ticket |
| `LatencyBudgetBurnFast` / `Medium` / `Slow` | **Latency** | same model on "requests slower than 500 ms" (catches **spikes** that averages hide) | page / page / ticket |
| `EndpointDown` | **Availability** | synthetic probe success < 50% for 3 m (corp → frontend, EKS → backend) | page |
| `NoTrafficOrMetrics` | Availability | backend reports zero requests or no metrics for 15 m | ticket |
| `CrossCloudLatencyHigh` | Cause | p90 cross-cloud probe > 50 ms for 10 m (baseline a few ms) | ticket |
| `ContainerCPUThrottling`, `MemoryNearLimit`, `PodRestartingFrequently` | Cause | throttling > 25%, memory > 90% of limit, > 3 restarts / 30 m | ticket |
| `DBConnectionPoolSaturated`, `PostgresConnectionsHigh` | Cause | > 80% used for 10 m | ticket |
| `DNSErrorsHigh` | Cause | > 1% SERVFAIL/REFUSED | ticket |

Why multi-window burn rates instead of "error rate > 1% for 5 minutes":
the long window shows the problem is significant for the SLO, the short
window shows it is **still** happening, so alerts resolve quickly after a
fix. A **traffic guard** (> 0.1 req/s) stops 1 failure in 3 requests at 3
a.m. from paging. Every alert has a runbook link, and pages also link to the
dashboard.

### 7. Investigating the current latency spikes and intermittent failures

With the above in place, these are the hypotheses I would check first, in
order of likelihood for this architecture, and the signal that confirms
each:

| Hypothesis | Confirming signal |
|---|---|
| **CPU throttling** from tight CPU limits: p99 spikes while average CPU looks low | `ContainerCPUThrottling`, spikes match throttled periods (the Section 1 app sets no CPU limit for this reason) |
| **DB connection pool exhaustion**: requests queue for a connection, then time out as 5xx | Pool use near 100%, "wait for connection" spans in traces, PostgreSQL connections high |
| **Cross-cloud path events**: BGP flap or failover to the VPN backup, or DX/ER congestion | Client-vs-server latency gap jumps; probe latency step-change; BGP events in CloudWatch/Azure Monitor |
| **DNS**: cross-cloud forwarding timeouts, Kubernetes `ndots:5` causing many lookups per call | CoreDNS SERVFAIL or latency, DNS spans in traces; fix with FQDNs (trailing dot) or lower `ndots` |
| **Azure Firewall SNAT or throughput limits** | Firewall SNAT port use and latency metrics |
| **Pod restarts / rollouts** without proper draining | Restart counter, errors aligned with deploy annotations; check readiness probes, `preStop`, PDB |
| **Retry storms**: clients retry on timeout and multiply load | Request rate rises while user traffic is flat; add retry budgets, jitter and circuit breakers |

Process: start from the SLO alert → application dashboard → exemplar trace →
the slowest span tells which layer to open. Every incident gets a blameless
postmortem with action items tracked against the error budget.

### 8. Operational practices and rollout

1. **Week 1:** OTel collectors in both clusters, golden-signal dashboards,
   blackbox probes, the `EndpointDown` page. This gets detection in place
   before any deeper analysis.
2. **Week 2:** tracing with cross-cloud propagation, structured logging with
   `trace_id`, SLO recording rules; burn-rate alerts first as **tickets**
   for a week to tune thresholds against real traffic.
3. **Week 3:** promote burn-rate alerts to pages, write runbooks, add the
   executive dashboard and the error budget policy.
4. **Ongoing:** monthly alert review (every page must have been actionable;
   delete or fix noisy ones), quarterly SLO review with product, game days
   that fail over DX/ER to VPN to prove the alerts and runbooks work.

### 9. Trade-offs and limitations

- **Operating cost of the stack:** self-hosting Mimir/Loki/Tempo is real
  work; Grafana Cloud or a commercial APM trades that for licence cost.
- **Sampling:** tail sampling can miss rare non-error paths; errors and slow
  requests are always kept.
- **Request-based SLIs miss "no traffic" outages**, so synthetic probes and
  `NoTrafficOrMetrics` cover that gap.
- **Thresholds are starting points** (500 ms, 99.9%, 25% throttling); they
  should be tuned on a few weeks of real data before paging on them.

### Alert rules summary

| Alert | Group | Severity |
|---|---|---|
| `ErrorBudgetBurnFast` | slo-error-rate | page |
| `ErrorBudgetBurnMedium` | slo-error-rate | page |
| `ErrorBudgetBurnSlow` | slo-error-rate | ticket |
| `LatencyBudgetBurnFast` | slo-latency | page |
| `LatencyBudgetBurnMedium` | slo-latency | page |
| `LatencyBudgetBurnSlow` | slo-latency | ticket |
| `EndpointDown` | availability | page |
| `NoTrafficOrMetrics` | availability | ticket |
| `CrossCloudLatencyHigh` | availability | ticket |
| `ContainerCPUThrottling` | saturation | ticket |
| `MemoryNearLimit` | saturation | ticket |
| `PodRestartingFrequently` | saturation | ticket |
| `DBConnectionPoolSaturated` | saturation | ticket |
| `PostgresConnectionsHigh` | saturation | ticket |
| `DNSErrorsHigh` | saturation | ticket |

The full rules are in the appendix and in [`alerts.yaml`](alerts.yaml).

## Assumptions and known limitations

### Assumptions

- The target cloud is Azure; the reviewers have an Azure subscription or are
  satisfied with plan output and pipeline logs as evidence.

### Known limitations / missing improvements

- Problems hit during the work and how they were resolved are logged in
  [`docs/ATTEMPTS.md`](ATTEMPTS.md).

- Base images are pinned by tag, not digest (Dependabot keeps the tags
  current; digest pinning is a follow-up, see Security).
- Only a `dev` environment is wired up; test/prod would be extra calls of
  the reusable deploy workflow.
- No ingress: the app is reachable only inside the cluster (validated through
  `kubectl port-forward`).
- No infrastructure pipeline: Terraform is applied manually by an admin (see
  Part 2 for why).

## How to run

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

### 0. Install tools

| Tool | Version | Used for |
|---|---|---|
| Git | any | clone, commit hash for the image version |
| Go | 1.27+ | tests, govulncheck |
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

### 1. Get the code

```bash
git clone https://github.com/<your-user>/platform-exercise.git
cd platform-exercise
```

Or unzip the provided archive and `cd` into it, then create the GitHub
repository in step 8.

### 2. Run and test the app locally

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

### 3. Run the security scans locally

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

### 4. Sign in to Azure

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

### 5. Create the Terraform state backend

```bash
scripts/bootstrap-tfstate.sh northeurope
cat infra/backend.hcl
```

✅ **Expected:** `infra/backend.hcl` exists (git-ignored) with your storage
account name. Re-running the script changes nothing.

### 6. Provision the infrastructure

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

### 7. Prepare the cluster namespace

```bash
scripts/bootstrap-cluster.sh
kubectl get ns platform-exercise --show-labels
```

✅ **Expected:** the namespace exists with
`pod-security.kubernetes.io/enforce=restricted`.

### 8. Connect GitHub Actions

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

### 9. Run the pipeline and verify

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

### 10. Regenerate diagrams and the combined doc

Only needed after changing the docs:

```bash
mmdc -i docs/network-diagram.mmd -o docs/network-diagram.png -b white -s 2
python3 scripts/build-solution.py
git add docs && git commit -m "docs: regenerate diagram and SOLUTION.md"
```

### 11. Tear everything down

```bash
cd infra && terraform destroy && cd ..
# State backend (only when you no longer need the state history)
az group delete -n rg-platformex-tfstate --yes --no-wait
```

✅ **Expected:** `rg-platformex-dev` and the state resource group are gone.
Note in the README that the environment was torn down on purpose, to save
cost.

---

### Troubleshooting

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

## How to test and produce evidence

This guide runs each test and **saves its output as evidence** in
`docs/evidence/`. Every evidence file records the command, the time and the
exit code, so reviewers can see what was run and whether it passed.

`docs/RUN.md` explains how to run the system; this guide is about
**proving** it works, including tests that are **meant to fail** (negative
tests show the controls actually block things).

### How to use it

```bash
cd platform-exercise
source scripts/evidence.sh     # loads `ev` and `redact`
```

Each test is one `ev <file> '<command>'` line. Run the tests in order;
**Expected** says what a pass looks like. If a result differs, stop, fix
it, and record what happened with the `log-attempt` skill
(`docs/ATTEMPTS.md`): the brief values that.

### Checklist: brief requirement → evidence

| Brief requirement | Evidence file(s) | Test |
|---|---|---|
| **S1** App exposes `/health` on 8080 | `s1/04-run-health.txt` | A4 |
| **S1** Efficient Dockerfile, small image | `s1/02-image-size.txt`, `s1/03-cache-proof.txt` | A2, A3 |
| **S1** Simple test in pipeline | `s1/01-go-test.txt`, `s1/30-pipeline-main.txt` | A1, C3 |
| **S1** IaC incl. identities | `s1/10-tf-validate.txt` … `s1/16-identities.txt` | A6, B1–B5 |
| **S1** Build, push, deploy, validate | `s1/30-pipeline-main.txt`, `s1/32-deployed.txt` | C3, C4 |
| **S1** Secret handling (no secrets) | `s1/16-identities.txt`, `s1/21-gh-secrets.txt` | B4, C1 |
| **S2** Non-root, minimal base image | `s1/02-image-size.txt`, `s2/05-pod-security.txt` | A2, C4 |
| **S2** Vulnerability scan output | `docs/security/*.txt` | A5 |
| **S2** SCA + image scan as pipeline steps | `s2/01-pipeline-artifacts.txt` | C3 |
| **S2** High/Critical policy enforced | `s2/10-gate-fails.txt` | D1 |
| **S2** Credentials via OIDC | `s1/16-identities.txt`, `s2/02-pr-no-azure.txt` | B4, C2 |
| **S2** Runtime hardening works | `s2/11-psa-rejects-root.txt`, `s2/12-netpol-denies.txt` | D2, D3 |
| **S3** Network diagram | `docs/network-diagram.png`, `s3/01-mermaid.txt` | A11 |
| **S4** Alert rules valid | `s4/01-promtool.txt` | A10 |
| **All** Combined doc regenerates identically | `all/01-solution-doc.txt` | A12 |

---

### Phase A – Local tests (no Azure, about 20 minutes)

#### A1. Unit tests

```bash
ev s1/01-go-test.txt 'cd app && go vet ./... && go test -race -count=1 -v ./...'
```

**Expected:** 3 tests `PASS`, exit code 0.

#### A2. Build the image; check size, user and layers

```bash
ev s1/02-image-size.txt '
  docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/ &&
  docker image ls platform-exercise:local &&
  docker image inspect platform-exercise:local --format "size={{.Size}} bytes user={{.Config.User}}" &&
  docker history --no-trunc --format "{{.Size}}\t{{.CreatedBy}}" platform-exercise:local'
```

**Expected:** about 8 MB; `user=65532:65532`; history shows only the
distroless base plus one `COPY` of the binary (no Go toolchain).

#### A3. Prove the layer cache works

Change only source code; the dependency step must come from cache.

```bash
echo "// cache test" >> app/main.go
ev s1/03-cache-proof.txt 'docker build --progress=plain -t platform-exercise:local app/ 2>&1 | grep -E "go mod download|go build|CACHED"'
git checkout app/main.go
```

**Expected:** `go mod download` shows **CACHED**; only the `go build` step
re-runs.

#### A4. Run the container and check `/health`

```bash
ev s1/04-run-health.txt '
  docker rm -f pe >/dev/null 2>&1; docker run -d --name pe -p 8080:8080 --read-only --cap-drop ALL platform-exercise:local &&
  sleep 35 &&
  curl -fsS -i localhost:8080/health && echo &&
  curl -s -o /dev/null -w "POST /health -> %{http_code}\n" -X POST localhost:8080/health &&
  docker inspect --format "health={{.State.Health.Status}} user={{.Config.User}}" pe &&
  docker stop -t 15 pe && docker logs pe; docker rm pe'
```

**Expected:** `HTTP/1.1 200`, body `{"status":"ok","version":"<sha>"}`;
POST → `405`; `health=healthy`; logs end with `server stopped` (graceful
shutdown on SIGTERM).

#### A5. Security scans (Section 2 evidence)

```bash
scripts/security-scan.sh
```

**Expected:** `docs/security/` contains `trivy-image.txt` ending with
`GATE: PASS`, plus `trivy-fs.txt`, `govulncheck.txt` ("No vulnerabilities
found") and `checkov-terraform.txt` (`Failed checks: 0`).

#### A6. Terraform format and validation (no Azure access needed)

```bash
ev s1/10-tf-validate.txt '
  terraform -chdir=infra fmt -check -recursive -diff &&
  terraform -chdir=infra init -backend=false -input=false -no-color &&
  terraform -chdir=infra validate -no-color'
```

**Expected:** no format diff; `Success! The configuration is valid.`
If `validate` reports an attribute error, fix it and record it with
`log-attempt`.

#### A7. Checkov on Terraform, workflows and secrets

```bash
ev s2/20-checkov-repo.txt 'checkov -d . --framework terraform,github_actions,secrets --compact --quiet'
```

**Expected:** `Failed checks: 0`; 16 skipped (each with a reason in `infra/main.tf`).

#### A8. Render the Kubernetes manifests and scan them

```bash
ev s2/21-k8s-render.txt 'kubectl kustomize k8s/base'
ev s2/22-checkov-k8s.txt 'kubectl kustomize k8s/base > /tmp/rendered.yaml && checkov -f /tmp/rendered.yaml --framework kubernetes --compact --quiet'
```

**Expected:** 5 objects rendered (Deployment, Service, 2 NetworkPolicies,
PDB) in namespace `platform-exercise`. Locally, Checkov fails only
`CKV_K8S_43` (image not pinned by digest), because the digest is set by the
pipeline; C3 shows the pipeline version passing.

#### A9. Lint the workflows

```bash
ev s1/20-actionlint.txt 'actionlint -verbose'
```

**Expected:** no errors.

#### A10. Validate the alert rules (Section 4)

`promtool` ships with Prometheus. It expects the `groups:` part of the file:

```bash
ev s4/01-promtool.txt 'yq ".spec" docs/alerts.yaml > /tmp/rules.yaml && promtool check rules /tmp/rules.yaml'
```

**Expected:** `SUCCESS: 31 rules found`.
(Without `yq`: `python3 -c "import yaml,sys;yaml.safe_dump(yaml.safe_load(open('docs/alerts.yaml'))['spec'],sys.stdout)" > /tmp/rules.yaml`.)

#### A11. Render the Mermaid diagrams (Section 3 and 4)

```bash
ev s3/01-mermaid.txt '
  for f in docs/network-design.md docs/observability.md; do
    python3 -c "import re,sys;[open(f\"/tmp/{sys.argv[2]}-{i}.mmd\",\"w\").write(b) for i,b in enumerate(re.findall(r\"\`\`\`mermaid\n(.*?)\`\`\`\",open(sys.argv[1]).read(),re.S))]" "$f" "$(basename "$f" .md)"
  done
  for m in /tmp/network-design-*.mmd /tmp/observability-*.mmd; do mmdc -q -i "$m" -o "${m%.mmd}.png" -b white && echo "ok $m"; done &&
  mmdc -q -i docs/network-diagram.mmd -o docs/network-diagram.png -b white -s 2 && echo "network-diagram.png refreshed"'
```

**Expected:** 4 `ok` lines (3 network diagrams, 1 observability diagram).
Open `docs/network-diagram.png` and check that it is readable.

#### A12. Combined document regenerates identically

```bash
ev all/01-solution-doc.txt 'python3 scripts/build-solution.py && sha256sum docs/SOLUTION.md && python3 scripts/build-solution.py && sha256sum docs/SOLUTION.md'
```

**Expected:** both checksums are equal (the script is repeatable).

---

### Phase B – Infrastructure on Azure (about 30 minutes)

First do RUN.md steps 4–5 (sign in, `export ARM_SUBSCRIPTION_ID=...`), then:

#### B1. State backend is idempotent

```bash
ev s1/11-tfstate-bootstrap.txt 'scripts/bootstrap-tfstate.sh northeurope && echo "--- second run ---" && scripts/bootstrap-tfstate.sh northeurope'
```

**Expected:** both runs succeed; the second creates nothing new.

#### B2. Plan

```bash
[ -f infra/terraform.tfvars ] || cp infra/terraform.tfvars.example infra/terraform.tfvars   # then edit it (RUN.md step 6)
ev s1/12-tf-plan.txt 'terraform -chdir=infra init -backend-config=backend.hcl -no-color && terraform -chdir=infra plan -no-color -out=tfplan'
```

**Expected:** `Plan: 12 to add, 0 to change, 0 to destroy` (about 12).

#### B3. Apply and outputs

```bash
ev s1/13-tf-apply.txt 'terraform -chdir=infra apply -no-color tfplan && terraform -chdir=infra output -no-color'
```

**Expected:** `Apply complete!` and the outputs listed.

#### B4. Re-plan shows no drift

```bash
ev s1/14-tf-noop.txt 'terraform -chdir=infra plan -no-color -detailed-exitcode'
```

**Expected:** `No changes.` and exit code 0. Exit code 2 means drift:
investigate before going further.

#### B5. Identities and security settings are what the README claims

```bash
ev s1/16-identities.txt '
  RG=$(terraform -chdir=infra output -raw resource_group_name)
  ACR=$(terraform -chdir=infra output -raw acr_name)
  AKS=$(terraform -chdir=infra output -raw aks_name)
  CID=$(terraform -chdir=infra output -json github_actions_variables | jq -r .AZURE_CLIENT_ID)
  echo "== ACR"; az acr show -n "$ACR" --query "{adminUserEnabled:adminUserEnabled, sku:sku.name}" -o json
  echo "== AKS"; az aks show -g "$RG" -n "$AKS" --query "{localAccountsDisabled:disableLocalAccounts, azureRbac:aadProfile.enableAzureRbac, oidcIssuer:oidcIssuerProfile.enabled, workloadIdentity:securityProfile.workloadIdentity.enabled, pluginMode:networkProfile.networkPluginMode, networkPolicy:networkProfile.networkPolicy, podCidr:networkProfile.podCidr, azurePolicy:addonProfiles.azurepolicy.enabled}" -o json
  echo "== Federated credential subjects (GitHub OIDC)"; az identity federated-credential list -g "$RG" --identity-name "id-platformex-dev-github" --query "[].subject" -o tsv
  echo "== Deploy identity role assignments"; az role assignment list --assignee "$CID" --all --query "[].{role:roleDefinitionName, scope:scope}" -o table'
```

**Expected:** `adminUserEnabled: false`; `localAccountsDisabled: true`;
`azureRbac`, `oidcIssuer`, `workloadIdentity` and `azurePolicy` true;
`networkPolicy: cilium`; exactly 2 subjects (`…:ref:refs/heads/main`,
`…:environment:dev`); exactly 3 roles: `AcrPush` (registry),
`Azure Kubernetes Service Cluster User Role` (cluster) and
`Azure Kubernetes Service RBAC Writer` (scope ends in
`/namespaces/platform-exercise`).

#### B6. Namespace bootstrap is idempotent

```bash
ev s1/17-namespace.txt 'scripts/bootstrap-cluster.sh && scripts/bootstrap-cluster.sh && kubectl get ns platform-exercise --show-labels'
```

**Expected:** `pod-security.kubernetes.io/enforce=restricted` label present.

---

### Phase C – Pipeline (about 20 minutes)

Do RUN.md step 8 (push the repo, `scripts/set-github-vars.sh`, create the
`dev` environment). Set `REPO=<your-user>/platform-exercise`.

#### C1. GitHub has variables and no secrets

```bash
ev s1/21-gh-secrets.txt 'echo "== variables"; gh variable list --repo '"$REPO"'; echo "== secrets (should be empty)"; gh secret list --repo '"$REPO"''
```

**Expected:** 8 variables; the secrets list is **empty**.

#### C2. A pull request never touches Azure

```bash
git switch -c test/pr-check && git commit --allow-empty -m "test: PR pipeline" && git push -u origin test/pr-check
gh pr create --repo "$REPO" --fill
sleep 30 && RUN=$(gh run list --repo "$REPO" --branch test/pr-check -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO"
ev s2/02-pr-no-azure.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json jobs --jq ".jobs[] | .name as \$j | .steps[] | [\$j, .name, .conclusion] | @tsv"'
gh pr close test/pr-check --repo "$REPO" --delete-branch; git switch main
```

**Expected:** `test`, `sca`, `iac` and `build` succeed. In `build`,
`Azure login (OIDC)` and `Push to ACR` are **skipped**; `deploy-dev` does
not run.

#### C3. Main pipeline: build, scan, push, deploy

```bash
gh workflow run ci-cd.yaml --repo "$REPO" --ref main
sleep 10 && RUN=$(gh run list --repo "$REPO" --workflow ci-cd.yaml --branch main -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO" --exit-status
ev s1/30-pipeline-main.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json url,conclusion,jobs --jq "\"url: \(.url)\nconclusion: \(.conclusion)\", (.jobs[] | [.name, .conclusion] | @tsv)"'
ev s1/31-pipeline-log.txt 'gh run view '"$RUN"' --repo '"$REPO"' --log | grep -E "Image user|status\":\"ok|Pushed|digest|rolled out|Passed checks|Failed checks|Total: " | head -60'
ev s2/01-pipeline-artifacts.txt 'rm -rf /tmp/artifacts && gh run download '"$RUN"' --repo '"$REPO"' -D /tmp/artifacts && find /tmp/artifacts -type f -exec ls -l {} \;'
```

**Expected:** every job `success`. The log excerpt shows the non-root
check, the image `/health` check, the pushed digest, `successfully rolled
out` and the Checkov results on the rendered manifests. Artifacts include
`trivy-fs.sarif`, `trivy-image.sarif`, `sbom.cdx.json` and the Checkov
report. Keep the run URL for the README.

#### C4. The cluster runs exactly the scanned image, hardened

```bash
ev s1/32-deployed.txt '
  NS=platform-exercise
  kubectl -n $NS get deploy,rs,pods,svc,networkpolicy,pdb -o wide
  echo "== image running in pods"; kubectl -n $NS get pods -l app.kubernetes.io/name=platform-exercise -o jsonpath="{range .items[*]}{.status.containerStatuses[0].imageID}{\"\n\"}{end}"
  echo "== digests in ACR"; az acr manifest list-metadata -r $(terraform -chdir=infra output -raw acr_name) -n platform-exercise --query "[].{digest:digest, tags:tags}" -o table
  echo "== rollout history"; kubectl -n $NS rollout history deploy/platform-exercise
  echo "== /health through the Service"; (kubectl -n $NS port-forward svc/platform-exercise 18080:80 >/dev/null 2>&1 &) ; sleep 3; curl -fsS localhost:18080/health; echo; pkill -f "port-forward svc/platform-exercise"
  echo "== expected version"; git rev-parse --short HEAD'
ev s2/05-pod-security.txt 'kubectl -n platform-exercise get pods -l app.kubernetes.io/name=platform-exercise -o jsonpath="{.items[0].spec.securityContext}{\"\n\"}{.items[0].spec.containers[0].securityContext}{\"\n\"}automountSAToken={.items[0].spec.automountServiceAccountToken}{\"\n\"}"'
```

**Expected:** 2/2 pods ready; the pod `imageID` digest matches the ACR
digest; `/health` reports the latest commit; security contexts show
`runAsNonRoot`, `readOnlyRootFilesystem`, `drop: [ALL]`, seccomp
`RuntimeDefault` and `automountSAToken=false`.

---

### Phase D – Negative tests: controls must block (about 20 minutes)

#### D1. The scan gate fails the build on fixable HIGH/CRITICAL

Use an old, vulnerable runtime base on a throwaway branch. The PR must
fail at the image gate and push nothing.

```bash
git switch -c test/scan-gate
sed -i 's#^FROM gcr.io/distroless/static-debian12:nonroot#FROM debian:10.0#' app/Dockerfile
git commit -am "test: vulnerable base image must fail the gate" && git push -u origin test/scan-gate
gh pr create --repo "$REPO" --fill
sleep 30 && RUN=$(gh run list --repo "$REPO" --branch test/scan-gate -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO"
ev s2/10-gate-fails.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json conclusion,jobs --jq ".conclusion, (.jobs[] | .name as \$j | .steps[] | select(.conclusion==\"failure\" or .conclusion==\"skipped\") | [\$j, .name, .conclusion] | @tsv)"; gh run view '"$RUN"' --repo '"$REPO"' --log-failed | grep -E "Total: |CRITICAL|HIGH" | head -20'
gh pr close test/scan-gate --repo "$REPO" --delete-branch; git switch main
```

**Expected:** run conclusion `failure` at `Image scan gate (fail on
fixable HIGH/CRITICAL)`, with a count of HIGH/CRITICAL findings. Never
merge this branch.

#### D2. Pod Security rejects a root / privileged pod

```bash
ev s2/11-psa-rejects-root.txt 'kubectl -n platform-exercise run psa-test --image=busybox:1.36 --restart=Never -- sleep 5; echo "(a rejection above is the expected result)"'
```

**Expected:** `Error from server (Forbidden): … violates PodSecurity
"restricted:latest"`, listing `allowPrivilegeEscalation`, `capabilities`,
`runAsNonRoot` and `seccompProfile`.

#### D3. Default-deny NetworkPolicy blocks traffic from inside the namespace

A compliant test pod tries to call the app. Its own egress (even DNS) is
denied, so the call must fail.

```bash
ev s2/12-netpol-denies.txt 'kubectl -n platform-exercise run np-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 --overrides='"'"'{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"np-test","image":"curlimages/curl:8.11.1","args":["-sS","-m","5","http://platform-exercise/health"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'"'"'; echo "(a curl failure above is the expected result)"'
```

**Expected:** `curl: (6) Could not resolve host` or `(28) … timed out`.
Port-forward in C4 still works because it does not go through the pod network.

#### D4. A failed rollout is detected and rolled back (optional)

This repeats manually what the deploy workflow does on failure.

```bash
ev s1/33-rollback.txt '
  NS=platform-exercise; D=deploy/platform-exercise
  kubectl -n $NS set image $D app=$(terraform -chdir=infra output -raw acr_login_server)/platform-exercise@sha256:0000000000000000000000000000000000000000000000000000000000000000
  kubectl -n $NS rollout status $D --timeout=60s || { echo "== rollout failed as expected, rolling back"; kubectl -n $NS rollout undo $D; kubectl -n $NS rollout status $D --timeout=120s; }
  kubectl -n $NS get pods'
```

**Expected:** the first `rollout status` times out (image cannot be
pulled); with `maxUnavailable: 0` the old pods keep serving; after
`rollout undo` the deployment is healthy again.

---

### Phase E – Tear down and record it

```bash
ev all/90-destroy.txt 'terraform -chdir=infra destroy -auto-approve -no-color'
```

Optionally also delete the state resource group (RUN.md step 11).

### Phase F – Package the evidence

```bash
redact                                   # replace GUIDs in docs/evidence/*.txt
grep -L "exit code: 0" -r docs/evidence  # files whose command did not succeed
```

The `grep` should list **nothing**. Negative tests (D1–D4) end with a
command that succeeds; their expected failure is shown in the output itself
(the `Forbidden`, `curl` or gate error). Read each one to confirm it. Then:

1. Fill the README **Evidence** table and add the green run URL from C3.
2. Add a short "Test results" note to the README: which phases were run,
   and that the environment was destroyed afterwards on purpose (cost).
3. Rebuild the combined doc and commit:
   ```bash
   python3 scripts/build-solution.py
   git add docs && git commit -m "Add test evidence and regenerate SOLUTION.md"
   git push
   ```

## Appendix – key files

<details>
<summary><b>Application</b> (<code>app/main.go</code>)</summary>

```go
// Command app is a minimal HTTP service used to demonstrate the platform:
// container build, IaC, CI/CD and later hardening/observability.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

// version is injected at build time: -ldflags "-X main.version=<git sha>".
var version = "dev"

func newMux() *http.ServeMux {
	mux := http.NewServeMux()

	mux.HandleFunc("GET /health", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok", "version": version})
	})

	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"message": "hello from platform-exercise"})
	})

	return mux
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

// probe lets the binary act as its own health check, because the
// distroless runtime image has no shell or curl.
func probe(addr string) int {
	client := http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get("http://" + addr + "/health")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

func main() {
	healthcheck := flag.Bool("healthcheck", false, "probe /health on localhost and exit")
	flag.Parse()

	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	if *healthcheck {
		os.Exit(probe("127.0.0.1:" + port))
	}

	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	srv := &http.Server{
		Addr:              ":" + port,
		Handler:           newMux(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	// Graceful shutdown: Kubernetes sends SIGTERM before killing the pod.
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	go func() {
		logger.Info("server starting", "port", port, "version", version)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("server failed", "error", err)
			os.Exit(1)
		}
	}()

	<-ctx.Done()
	logger.Info("shutdown signal received")

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		logger.Error("graceful shutdown failed", "error", err)
		os.Exit(1)
	}
	logger.Info("server stopped")
}
```

</details>

<details>
<summary><b>Dockerfile</b> (<code>app/Dockerfile</code>)</summary>

```dockerfile
# syntax=docker/dockerfile:1.7

# ---- Build stage -----------------------------------------------------------
# Pin by tag here for readability; in CI, Dependabot/Renovate can pin digests.
FROM golang:1.27-alpine AS build
WORKDIR /src

# Copy dependency manifests first so this layer is cached until they change.
COPY go.mod ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .

ARG VERSION=dev
# Static binary, stripped of debug info (-s -w) for a smaller image.
# Cache mounts keep module and build caches between builds without
# putting them in any image layer.
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=linux \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/app .

# ---- Runtime stage ---------------------------------------------------------
# distroless/static: no shell, no package manager, CA certs + tzdata only.
# The :nonroot tag runs as UID 65532 by default.
FROM gcr.io/distroless/static-debian12:nonroot

COPY --from=build /out/app /app

USER 65532:65532
EXPOSE 8080
ENV PORT=8080

# The binary probes itself, since there is no curl in the image.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/app", "-healthcheck"]

ENTRYPOINT ["/app"]
```

</details>

<details>
<summary><b>Terraform – main.tf</b> (<code>infra/main.tf</code>)</summary>

```hcl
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
```

</details>

<details>
<summary><b>Terraform – variables.tf</b> (<code>infra/variables.tf</code>)</summary>

```hcl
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
```

</details>

<details>
<summary><b>Terraform – outputs.tf</b> (<code>infra/outputs.tf</code>)</summary>

```hcl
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
```

</details>

<details>
<summary><b>Kubernetes – deployment.yaml</b> (<code>k8s/base/deployment.yaml</code>)</summary>

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: platform-exercise
  labels:
    app.kubernetes.io/name: platform-exercise
  annotations:
    checkov.io/skip1: CKV_K8S_11=No CPU limit on purpose - CFS throttling causes latency spikes; CPU request still set
spec:
  replicas: 2
  revisionHistoryLimit: 5
  selector:
    matchLabels:
      app.kubernetes.io/name: platform-exercise
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0 # never drop below desired capacity during a rollout
      maxSurge: 1
  template:
    metadata:
      labels:
        app.kubernetes.io/name: platform-exercise
    spec:
      # The app never calls the Kubernetes API, so it gets no token.
      automountServiceAccountToken: false
      terminationGracePeriodSeconds: 30
      # Pod-level settings required by the namespace's
      # Pod Security "restricted" profile.
      securityContext:
        runAsNonRoot: true
        runAsUser: 65532
        runAsGroup: 65532
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: app
          image: platform-exercise # replaced by kustomize with ACR image@digest
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: PORT
              value: "8080"
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 50m
              memory: 32Mi
            limits:
              memory: 64Mi # no CPU limit: avoids throttling-induced latency spikes
          readinessProbe:
            httpGet:
              path: /health
              port: http
            periodSeconds: 5
            failureThreshold: 3
          livenessProbe:
            httpGet:
              path: /health
              port: http
            initialDelaySeconds: 5
            periodSeconds: 10
            failureThreshold: 3
```

</details>

<details>
<summary><b>Kubernetes – networkpolicy.yaml</b> (<code>k8s/base/networkpolicy.yaml</code>)</summary>

```yaml
# Default deny for everything in the namespace, then allow only what the
# app needs. Enforced by Cilium (network_policy = "cilium" in Terraform).
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
spec:
  podSelector: {}
  policyTypes: ["Ingress", "Egress"]
---
# The app only receives HTTP on 8080. It makes no outbound calls (not even
# DNS), so egress stays fully denied. Probes come from the kubelet on the
# node and port-forward goes through the kubelet too, so neither is blocked.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: platform-exercise-allow-http
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: platform-exercise
  policyTypes: ["Ingress"]
  ingress:
    - ports:
        - protocol: TCP
          port: 8080
      # A future ingress controller would be allowed here with a
      # namespaceSelector instead of allowing any source.
```

</details>

<details>
<summary><b>Pipeline – ci-cd.yaml</b> (<code>.github/workflows/ci-cd.yaml</code>)</summary>

```yaml
name: ci-cd

on:
  push:
    branches: [main]
    paths-ignore: ["docs/**", "**.md"]
  pull_request:
    branches: [main]
  workflow_dispatch:

# Least privilege by default; jobs ask for more only where needed.
permissions:
  contents: read

env:
  IMAGE_NAME: platform-exercise
  TRIVY_VERSION: v0.76.2
  # Accepted findings with justification + expiry date (see SECURITY section).
  TRIVY_IGNOREFILE: .trivyignore.yaml

# All third-party actions are pinned to a full commit SHA (tag in comment),
# so a moved or compromised tag cannot change what runs. Dependabot updates them.
jobs:
  # ---------------------------------------------------------------------------
  test:
    name: Unit tests + govulncheck
    runs-on: ubuntu-24.04
    defaults:
      run:
        working-directory: app
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false

      - uses: actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5.6.0
        with:
          go-version-file: app/go.mod
          cache-dependency-path: app/go.mod

      - name: Vet
        run: go vet ./...

      - name: Test
        run: go test -race -count=1 -v ./...

      # Go-native SCA: reports only vulnerabilities in code paths the app
      # actually calls, including the Go standard library.
      - name: govulncheck
        run: go run golang.org/x/vuln/cmd/govulncheck@v1.10.0 ./...

  # ---------------------------------------------------------------------------
  sca:
    name: Dependency + secret scan (Trivy fs)
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      security-events: write # upload SARIF to code scanning
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false

      - name: Report (all severities, SARIF)
        uses: aquasecurity/trivy-action@57a97c7e7821a5776cebc9bb87c984fa69cba8f1 # 0.35.0
        with:
          version: ${{ env.TRIVY_VERSION }}
          scan-type: fs
          scan-ref: .
          scanners: vuln,secret
          format: sarif
          output: trivy-fs.sarif
          exit-code: "0"

      - name: Gate (fail on fixable HIGH/CRITICAL)
        uses: aquasecurity/trivy-action@57a97c7e7821a5776cebc9bb87c984fa69cba8f1 # 0.35.0
        with:
          version: ${{ env.TRIVY_VERSION }}
          scan-type: fs
          scan-ref: .
          scanners: vuln,secret
          severity: HIGH,CRITICAL
          ignore-unfixed: true
          format: table
          exit-code: "1"
          skip-setup-trivy: true

      - name: Upload SARIF to code scanning
        if: always()
        # Needs a public repo or GitHub Advanced Security; the artifact below
        # is the fallback evidence.
        continue-on-error: true
        uses: github/codeql-action/upload-sarif@74c1aea9df7c0f02e9b7bfe4a8935abf2e5e3aa6 # v3.39.5
        with:
          sarif_file: trivy-fs.sarif
          category: trivy-fs

      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4.6.2
        if: always()
        with:
          name: trivy-fs-report
          path: trivy-fs.sarif

  # ---------------------------------------------------------------------------
  iac:
    name: IaC + workflow scan (Checkov)
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false

      - name: Install Checkov
        run: pipx install checkov==3.4.11

      # Every accepted finding is skipped inline in the code with a reason
      # (#checkov:skip=... / checkov.io/skip annotations), so any NEW
      # misconfiguration fails the build. Kubernetes manifests are scanned
      # after rendering, in the deploy workflow.
      - name: Checkov
        run: |
          checkov -d . --framework terraform,github_actions,secrets \
            --compact --quiet --output cli --output junitxml --output-file-path console,checkov
      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4.6.2
        if: always()
        with:
          name: checkov-report
          path: checkov/

  # ---------------------------------------------------------------------------
  build:
    name: Build, scan and push image
    # Nothing is pushed unless tests and all scans passed.
    needs: [test, sca, iac]
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      id-token: write # OIDC token for azure/login (used on main only)
      security-events: write
    outputs:
      image: ${{ steps.push.outputs.image }}
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false

      - name: Compute tags
        id: meta
        env:
          REGISTRY: ${{ vars.ACR_LOGIN_SERVER || 'local' }}
        run: |
          echo "version=${GITHUB_SHA::7}" >> "$GITHUB_OUTPUT"
          echo "ref=${REGISTRY}/${IMAGE_NAME}:sha-${GITHUB_SHA::7}" >> "$GITHUB_OUTPUT"

      - uses: docker/setup-buildx-action@8d2750c68a42422c14e847fe6c8ac0403b4cbd6f # v3.12.0

      # Build once and load it locally: the same image is tested and scanned
      # before anything is pushed.
      - name: Build
        uses: docker/build-push-action@10e90e3645eae34f1e60eeb005ba3a3d33f178e8 # v6.19.2
        with:
          context: app
          load: true
          push: false
          tags: ${{ steps.meta.outputs.ref }}
          build-args: VERSION=${{ steps.meta.outputs.version }}
          cache-from: type=gha
          cache-to: type=gha,mode=max
          provenance: false

      - name: Container smoke test
        env:
          IMAGE: ${{ steps.meta.outputs.ref }}
          VERSION: ${{ steps.meta.outputs.version }}
        run: |
          set -euo pipefail
          user=$(docker inspect --format '{{.Config.User}}' "$IMAGE")
          echo "Image user: ${user}"
          [[ -n "$user" && "$user" != "0" && "$user" != "root"* ]] || { echo "::error::image runs as root"; exit 1; }

          docker run -d --name app -p 8080:8080 --read-only --cap-drop ALL "$IMAGE"
          for i in {1..10}; do
            curl -fsS localhost:8080/health && break
            sleep 1
          done
          body=$(curl -fsS localhost:8080/health)
          echo "$body"
          [[ "$(jq -r .version <<<"$body")" == "$VERSION" ]] || { echo "::error::unexpected version"; exit 1; }

      - name: Report image size
        if: always()
        env:
          IMAGE: ${{ steps.meta.outputs.ref }}
        run: |
          size=$(docker image inspect "$IMAGE" --format '{{.Size}}' | numfmt --to=iec)
          echo "### Image \`${IMAGE}\` – ${size}" >> "$GITHUB_STEP_SUMMARY"
          docker logs app || true

      - name: Image scan report (all severities, table + SARIF)
        uses: aquasecurity/trivy-action@57a97c7e7821a5776cebc9bb87c984fa69cba8f1 # 0.35.0
        with:
          version: ${{ env.TRIVY_VERSION }}
          scan-type: image
          image-ref: ${{ steps.meta.outputs.ref }}
          format: sarif
          output: trivy-image.sarif
          exit-code: "0"

      - name: SBOM (CycloneDX)
        uses: aquasecurity/trivy-action@57a97c7e7821a5776cebc9bb87c984fa69cba8f1 # 0.35.0
        with:
          scan-type: image
          image-ref: ${{ steps.meta.outputs.ref }}
          format: cyclonedx
          output: sbom.cdx.json
          skip-setup-trivy: true

      - name: Image scan gate (fail on fixable HIGH/CRITICAL)
        uses: aquasecurity/trivy-action@57a97c7e7821a5776cebc9bb87c984fa69cba8f1 # 0.35.0
        with:
          scan-type: image
          image-ref: ${{ steps.meta.outputs.ref }}
          severity: HIGH,CRITICAL
          ignore-unfixed: true
          format: table
          exit-code: "1"
          skip-setup-trivy: true

      - name: Upload SARIF to code scanning
        if: always()
        continue-on-error: true
        uses: github/codeql-action/upload-sarif@74c1aea9df7c0f02e9b7bfe4a8935abf2e5e3aa6 # v3.39.5
        with:
          sarif_file: trivy-image.sarif
          category: trivy-image

      - uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4.6.2
        if: always()
        with:
          name: image-scan-and-sbom
          path: |
            trivy-image.sarif
            sbom.cdx.json

      # ---- Everything below runs only for main, never for pull requests ----
      - name: Azure login (OIDC)
        if: github.ref == 'refs/heads/main' && github.event_name != 'pull_request'
        uses: azure/login@7184910d9eb2b1c5e48f7073824a90609bb9b6d6 # v2.3.1
        with:
          client-id: ${{ vars.AZURE_CLIENT_ID }}
          tenant-id: ${{ vars.AZURE_TENANT_ID }}
          subscription-id: ${{ vars.AZURE_SUBSCRIPTION_ID }}

      - name: Push to ACR
        id: push
        if: github.ref == 'refs/heads/main' && github.event_name != 'pull_request'
        env:
          IMAGE: ${{ steps.meta.outputs.ref }}
          ACR_NAME: ${{ vars.ACR_NAME }}
        run: |
          set -euo pipefail
          # Short-lived ACR token from the OIDC login; no registry password.
          az acr login --name "$ACR_NAME"
          docker push "$IMAGE"
          # Deploy by digest: the tag could be moved, the digest cannot.
          digest_ref=$(docker inspect --format '{{index .RepoDigests 0}}' "$IMAGE")
          echo "image=${digest_ref}" >> "$GITHUB_OUTPUT"
          echo "Pushed \`${digest_ref}\`" >> "$GITHUB_STEP_SUMMARY"

  # ---------------------------------------------------------------------------
  deploy-dev:
    name: Deploy to dev
    needs: build
    if: github.ref == 'refs/heads/main' && github.event_name != 'pull_request'
    permissions:
      contents: read
      id-token: write
    uses: ./.github/workflows/deploy.yaml
    with:
      environment: dev
      image: ${{ needs.build.outputs.image }}
      expected-version: ${{ github.sha }}
```

</details>

<details>
<summary><b>Pipeline – deploy.yaml</b> (<code>.github/workflows/deploy.yaml</code>)</summary>

```yaml
name: deploy

# Reusable deployment workflow, called once per environment from ci-cd.yaml.
on:
  workflow_call:
    inputs:
      environment:
        description: GitHub environment (also the OIDC subject, e.g. environment:dev)
        type: string
        required: true
      image:
        description: Image reference pinned by digest (registry/name@sha256:...)
        type: string
        required: true
      expected-version:
        description: Full git SHA; the deployed /health must report its short form
        type: string
        required: true

permissions:
  contents: read
  id-token: write

jobs:
  deploy:
    name: Deploy (${{ inputs.environment }})
    runs-on: ubuntu-24.04
    environment: ${{ inputs.environment }}
    # Never run two deployments to the same environment at once; queue instead.
    concurrency:
      group: deploy-${{ inputs.environment }}
      cancel-in-progress: false
    env:
      NAMESPACE: ${{ vars.APP_NAMESPACE }}
      APP: platform-exercise
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false

      - name: Render manifests
        working-directory: k8s/base
        env:
          # Passed via env rather than an inline expression, to avoid script injection.
          IMAGE: ${{ inputs.image }}
        run: |
          set -euo pipefail
          [[ "$IMAGE" == *@sha256:* ]] || { echo "::error::image must be pinned by digest"; exit 1; }
          kustomize edit set image "${APP}=${IMAGE}"
          kustomize build . > "${RUNNER_TEMP}/manifests.yaml"
          cat "${RUNNER_TEMP}/manifests.yaml"

      # Policy check on exactly what will be applied (digest + namespace set).
      - name: Checkov on rendered manifests
        run: |
          pipx install checkov==3.4.11
          checkov -f "${RUNNER_TEMP}/manifests.yaml" --framework kubernetes --compact --quiet

      - name: Azure login (OIDC)
        uses: azure/login@7184910d9eb2b1c5e48f7073824a90609bb9b6d6 # v2.3.1
        with:
          client-id: ${{ vars.AZURE_CLIENT_ID }}
          tenant-id: ${{ vars.AZURE_TENANT_ID }}
          subscription-id: ${{ vars.AZURE_SUBSCRIPTION_ID }}

      - uses: azure/use-kubelogin@0ce7c36141aa27d4934872cf00b0120804c98a29 # v1.3
        with:
          kubelogin-version: v0.2.22

      - name: Get AKS credentials
        env:
          AKS_RG: ${{ vars.AKS_RESOURCE_GROUP }}
          AKS_NAME: ${{ vars.AKS_NAME }}
        run: |
          az aks get-credentials -g "$AKS_RG" -n "$AKS_NAME" --overwrite-existing
          # Local accounts are disabled: reuse the OIDC-based az login for kubectl.
          kubelogin convert-kubeconfig -l azurecli

      - name: Server-side dry run
        run: kubectl apply --dry-run=server -f "${RUNNER_TEMP}/manifests.yaml"

      - name: Apply
        run: kubectl apply -f "${RUNNER_TEMP}/manifests.yaml"

      - name: Wait for rollout (auto-rollback on failure)
        run: |
          if ! kubectl -n "$NAMESPACE" rollout status deployment/"$APP" --timeout=180s; then
            echo "::error::Rollout failed, rolling back"
            kubectl -n "$NAMESPACE" describe deployment/"$APP" || true
            kubectl -n "$NAMESPACE" get events --sort-by=.lastTimestamp | tail -20 || true
            kubectl -n "$NAMESPACE" rollout undo deployment/"$APP"
            kubectl -n "$NAMESPACE" rollout status deployment/"$APP" --timeout=120s
            exit 1
          fi

      - name: Smoke test through the Service
        env:
          EXPECTED: ${{ inputs.expected-version }}
          IMAGE: ${{ inputs.image }}
          TARGET_ENV: ${{ inputs.environment }}
        run: |
          set -euo pipefail
          kubectl -n "$NAMESPACE" port-forward svc/"$APP" 18080:80 >/dev/null 2>&1 &
          trap 'kill $!' EXIT
          for i in {1..10}; do curl -fsS localhost:18080/health >/dev/null && break; sleep 1; done

          body=$(curl -fsS localhost:18080/health)
          echo "$body"
          [[ "$(jq -r .status  <<<"$body")" == "ok" ]]               || { echo "::error::health not ok"; exit 1; }
          [[ "$(jq -r .version <<<"$body")" == "${EXPECTED::7}" ]]   || { echo "::error::old version still served"; exit 1; }
          echo "### Deployed \`${IMAGE}\` to ${TARGET_ENV} ✅" >> "$GITHUB_STEP_SUMMARY"
```

</details>

<details>
<summary><b>Alert rules – alerts.yaml</b> (<code>docs/alerts.yaml</code>)</summary>

```yaml
# Alerting rules for the EKS frontend → AKS backend → Azure PostgreSQL app.
# Format: Prometheus Operator PrometheusRule (also loadable by the Mimir /
# Prometheus ruler; the `spec.groups` content is plain Prometheus rule syntax).
#
# Conventions (see docs/observability.md):
#   - HTTP metrics follow OpenTelemetry semantic conventions, exported to
#     Prometheus as http_server_request_duration_seconds_{bucket,count,sum}
#     with labels: service, http_route, http_request_method, http_response_status_code
#   - SLOs (30-day window):
#       availability: 99.9% of requests are not 5xx       -> error budget 0.001
#       latency:      99%   of requests complete < 500 ms -> error budget 0.01
#   - severity=page   -> on-call is paged (user impact now, burns budget fast)
#     severity=ticket -> work-hours ticket (slow burn or a leading indicator)
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: platform-exercise-slo
  labels:
    app.kubernetes.io/part-of: platform-exercise
spec:
  groups:
    # -------------------------------------------------------------------------
    # Recording rules: SLI ratios over the windows the burn-rate alerts need.
    # Health checks are excluded so probes cannot inflate success.
    # -------------------------------------------------------------------------
    - name: slo-sli-recordings
      interval: 30s
      rules:
        - record: slo:requests:rate5m
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[5m]))
        - record: slo:requests:rate1h
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[1h]))

        # Error ratio = 5xx / all
        - record: slo:sli_error:ratio_rate5m
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[5m])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[5m]))
        - record: slo:sli_error:ratio_rate30m
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[30m])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[30m]))
        - record: slo:sli_error:ratio_rate1h
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[1h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[1h]))
        - record: slo:sli_error:ratio_rate2h
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[2h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[2h]))
        - record: slo:sli_error:ratio_rate6h
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[6h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[6h]))
        - record: slo:sli_error:ratio_rate1d
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[1d])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[1d]))
        - record: slo:sli_error:ratio_rate3d
          expr: sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health",http_response_status_code=~"5.."}[3d])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[3d]))

        # Slow ratio = 1 - (requests under 500 ms / all). 0.5 s is a default
        # OTel histogram boundary, so the SLI is exact, not interpolated.
        - record: slo:sli_slow:ratio_rate5m
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[5m])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[5m])))
        - record: slo:sli_slow:ratio_rate30m
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[30m])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[30m])))
        - record: slo:sli_slow:ratio_rate1h
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[1h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[1h])))
        - record: slo:sli_slow:ratio_rate2h
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[2h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[2h])))
        - record: slo:sli_slow:ratio_rate6h
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[6h])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[6h])))
        - record: slo:sli_slow:ratio_rate1d
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[1d])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[1d])))
        - record: slo:sli_slow:ratio_rate3d
          expr: 1 - (sum by (service) (rate(http_server_request_duration_seconds_bucket{http_route!="/health",le="0.5"}[3d])) / sum by (service) (rate(http_server_request_duration_seconds_count{http_route!="/health"}[3d])))

    # -------------------------------------------------------------------------
    # Error rate: multi-window, multi-burn-rate (Google SRE Workbook, ch. 5).
    # Long window = is it significant? Short window = is it still happening?
    # The traffic guard stops 1 failed request out of 3 from paging at night.
    # -------------------------------------------------------------------------
    - name: slo-error-rate
      rules:
        - alert: ErrorBudgetBurnFast
          # 14.4x burn: 2% of the 30-day budget gone in 1 hour.
          expr: |
            (
              slo:sli_error:ratio_rate1h > (14.4 * 0.001)
              and slo:sli_error:ratio_rate5m > (14.4 * 0.001)
            )
            and on (service) slo:requests:rate5m > 0.1
          labels:
            severity: page
            slo: availability
          annotations:
            summary: "{{ $labels.service }}: high 5xx rate, error budget burning 14x too fast"
            description: "5xx ratio over 1h is {{ $value | humanizePercentage }} (SLO allows 0.1%). At this rate the 30-day budget is gone in ~2 days."
            runbook_url: https://runbooks.example.com/platform-exercise/error-budget-burn
            dashboard_url: https://grafana.example.com/d/app-observability?var-service={{ $labels.service }}

        - alert: ErrorBudgetBurnMedium
          # 6x burn: 5% of the budget gone in 6 hours.
          expr: |
            (
              slo:sli_error:ratio_rate6h > (6 * 0.001)
              and slo:sli_error:ratio_rate30m > (6 * 0.001)
            )
            and on (service) slo:requests:rate5m > 0.1
          labels:
            severity: page
            slo: availability
          annotations:
            summary: "{{ $labels.service }}: sustained 5xx rate, error budget burning 6x too fast"
            description: "5xx ratio over 6h is {{ $value | humanizePercentage }}. Typical of intermittent failures."
            runbook_url: https://runbooks.example.com/platform-exercise/error-budget-burn

        - alert: ErrorBudgetBurnSlow
          # 3x over a day / 1x over 3 days: no emergency, but will miss the SLO.
          expr: |
            (
              slo:sli_error:ratio_rate1d > (3 * 0.001)
              and slo:sli_error:ratio_rate2h > (3 * 0.001)
            )
            or
            (
              slo:sli_error:ratio_rate3d > (1 * 0.001)
              and slo:sli_error:ratio_rate6h > (1 * 0.001)
            )
          labels:
            severity: ticket
            slo: availability
          annotations:
            summary: "{{ $labels.service }}: error budget on track to be exhausted"
            runbook_url: https://runbooks.example.com/platform-exercise/error-budget-burn

    # -------------------------------------------------------------------------
    # Latency: same burn-rate model on the "slower than 500 ms" ratio.
    # -------------------------------------------------------------------------
    - name: slo-latency
      rules:
        - alert: LatencyBudgetBurnFast
          expr: |
            (
              slo:sli_slow:ratio_rate1h > (14.4 * 0.01)
              and slo:sli_slow:ratio_rate5m > (14.4 * 0.01)
            )
            and on (service) slo:requests:rate5m > 0.1
          labels:
            severity: page
            slo: latency
          annotations:
            summary: "{{ $labels.service }}: {{ $value | humanizePercentage }} of requests slower than 500 ms"
            description: "Latency SLO allows 1% slower than 500 ms. Check the cross-cloud hop, DB pool and CPU throttling panels first."
            runbook_url: https://runbooks.example.com/platform-exercise/latency

        - alert: LatencyBudgetBurnMedium
          expr: |
            (
              slo:sli_slow:ratio_rate6h > (6 * 0.01)
              and slo:sli_slow:ratio_rate30m > (6 * 0.01)
            )
            and on (service) slo:requests:rate5m > 0.1
          labels:
            severity: page
            slo: latency
          annotations:
            summary: "{{ $labels.service }}: recurring latency spikes burning the latency budget 6x too fast"
            runbook_url: https://runbooks.example.com/platform-exercise/latency

        - alert: LatencyBudgetBurnSlow
          expr: |
            (
              slo:sli_slow:ratio_rate1d > (3 * 0.01)
              and slo:sli_slow:ratio_rate2h > (3 * 0.01)
            )
            or
            (
              slo:sli_slow:ratio_rate3d > (1 * 0.01)
              and slo:sli_slow:ratio_rate6h > (1 * 0.01)
            )
          labels:
            severity: ticket
            slo: latency
          annotations:
            summary: "{{ $labels.service }}: latency budget on track to be exhausted"
            runbook_url: https://runbooks.example.com/platform-exercise/latency

    # -------------------------------------------------------------------------
    # Availability: synthetic probes catch "down" even with zero user traffic,
    # and the cross-cloud probe separates network problems from app problems.
    # Probes: blackbox exporter, every 30 s, job="blackbox".
    #   probe="corp-to-frontend"  corporate network → internal ALB /health
    #   probe="eks-to-backend"    EKS → TGW → DX/ER → firewall → ILB /health
    # -------------------------------------------------------------------------
    - name: availability
      rules:
        - alert: EndpointDown
          expr: avg by (probe, instance) (avg_over_time(probe_success{job="blackbox"}[5m])) < 0.5
          for: 3m
          labels:
            severity: page
          annotations:
            summary: "{{ $labels.probe }}: synthetic check failing ({{ $labels.instance }})"
            description: "More than half of the probes failed for 3+ minutes. If only eks-to-backend fails while backend SLIs look fine, suspect the cross-cloud path or DNS forwarding."
            runbook_url: https://runbooks.example.com/platform-exercise/endpoint-down

        - alert: NoTrafficOrMetrics
          # Silence is not success: catches a broken collector or a dead entry point.
          expr: absent(slo:requests:rate5m{service="backend-api"}) or slo:requests:rate5m{service="backend-api"} == 0
          for: 15m
          labels:
            severity: ticket
          annotations:
            summary: "backend-api has reported no requests for 15 minutes"
            runbook_url: https://runbooks.example.com/platform-exercise/no-telemetry

        - alert: CrossCloudLatencyHigh
          # Same-metro baseline is a few ms; sustained >50 ms suggests failover
          # to the VPN path or congestion on DX/ER.
          expr: quantile_over_time(0.9, probe_duration_seconds{job="blackbox",probe="eks-to-backend"}[10m]) > 0.05
          for: 10m
          labels:
            severity: ticket
          annotations:
            summary: "Cross-cloud p90 probe latency {{ $value | humanizeDuration }} (baseline < 10 ms)"
            description: "Check DX/ER BGP state (traffic may be on the VPN backup), Azure Firewall latency and throughput."
            runbook_url: https://runbooks.example.com/platform-exercise/cross-cloud-latency

    # -------------------------------------------------------------------------
    # Saturation / leading indicators: tickets, not pages. They explain *why*
    # an SLO alert fired and often warn before users notice.
    # -------------------------------------------------------------------------
    - name: saturation
      rules:
        - alert: ContainerCPUThrottling
          # Throttling is a classic cause of p99 latency spikes at low average CPU.
          expr: |
            sum by (namespace, pod, container) (rate(container_cpu_cfs_throttled_periods_total{container!=""}[5m]))
              /
            sum by (namespace, pod, container) (rate(container_cpu_cfs_periods_total{container!=""}[5m]))
              > 0.25
          for: 15m
          labels:
            severity: ticket
          annotations:
            summary: "{{ $labels.namespace }}/{{ $labels.pod }} ({{ $labels.container }}) throttled {{ $value | humanizePercentage }} of CPU periods"
            runbook_url: https://runbooks.example.com/platform-exercise/cpu-throttling

        - alert: MemoryNearLimit
          expr: |
            max by (namespace, pod, container) (container_memory_working_set_bytes{container!=""})
              /
            max by (namespace, pod, container) (kube_pod_container_resource_limits{resource="memory"})
              > 0.9
          for: 10m
          labels:
            severity: ticket
          annotations:
            summary: "{{ $labels.namespace }}/{{ $labels.pod }} at {{ $value | humanizePercentage }} of its memory limit (OOM kill risk)"

        - alert: PodRestartingFrequently
          expr: increase(kube_pod_container_status_restarts_total[30m]) > 3
          labels:
            severity: ticket
          annotations:
            summary: "{{ $labels.namespace }}/{{ $labels.pod }} restarted {{ $value }} times in 30 minutes"
            description: "Restarts cause intermittent 5xx and latency during readiness gaps. Check last termination reason (OOMKilled, liveness failure)."

        - alert: DBConnectionPoolSaturated
          # OTel semconv: db.client.connection.count{state} / db.client.connection.max
          expr: |
            sum by (service, db_client_connection_pool_name) (db_client_connection_count{db_client_connection_state="used"})
              /
            sum by (service, db_client_connection_pool_name) (db_client_connection_max)
              > 0.8
          for: 10m
          labels:
            severity: ticket
          annotations:
            summary: "{{ $labels.service }}: DB connection pool {{ $value | humanizePercentage }} used"
            description: "A full pool makes requests queue for a connection: shows up as latency spikes, then timeouts (5xx)."

        - alert: PostgresConnectionsHigh
          # postgres_exporter running in AKS, reaching the server over its private endpoint.
          expr: sum by (server) (pg_stat_activity_count) / max by (server) (pg_settings_max_connections) > 0.8
          for: 10m
          labels:
            severity: ticket
          annotations:
            summary: "PostgreSQL {{ $labels.server }} at {{ $value | humanizePercentage }} of max_connections"

        - alert: DNSErrorsHigh
          # Cross-cloud names depend on resolver forwarding; failures look like
          # intermittent connection errors in the app.
          expr: |
            sum by (cluster) (rate(coredns_dns_responses_total{rcode=~"SERVFAIL|REFUSED"}[5m]))
              /
            sum by (cluster) (rate(coredns_dns_responses_total[5m]))
              > 0.01
          for: 10m
          labels:
            severity: ticket
          annotations:
            summary: "{{ $labels.cluster }}: {{ $value | humanizePercentage }} of DNS responses are SERVFAIL/REFUSED"
```

</details>
