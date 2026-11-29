# References and further reading

Documentation used, or worth reading, for each step of this exercise. Links
marked ✔ were checked against live search results on 2026-11-29; the others
are the canonical documentation home pages of the tools used. Vendor blog
posts are marked _(vendor)_: useful, but read them as marketing-adjacent.

Section 3 is deliberately the most detailed: it is a design-only section, so
the reasoning has to stand on documentation rather than on a running system.

---

## Section 1 – Platform engineering baseline

### 1.1 Application and container image

| Topic | Link | Why it matters here |
|---|---|---|
| Docker build cache optimisation ✔ | https://docs.docker.com/build/cache/optimize/ | Layer ordering and cache mounts; includes the Go cache-mount example used in `app/Dockerfile` |
| Cache and bind mounts ✔ | https://docs.docker.com/build/guide/mounts/ | How `--mount=type=cache` keeps module/build caches out of image layers |
| Docker build guide ✔ | https://docs.docker.com/build/guide | Multi-stage builds, image size, build speed |
| Distroless images | https://github.com/GoogleContainerTools/distroless | `static-debian12:nonroot` runtime: no shell, UID 65532 |
| Go `net/http` routing patterns | https://pkg.go.dev/net/http#hdr-Patterns-ServeMux | Method + path patterns (`GET /health`) used in `main.go` |
| Go structured logging (`log/slog`) | https://pkg.go.dev/log/slog | JSON logs ready for collection (Section 4) |
| Dockerfile reference (`HEALTHCHECK`, `USER`) | https://docs.docker.com/reference/dockerfile/ | Self health check in an image without curl |

### 1.2 Infrastructure as Code (Terraform on Azure)

| Topic | Link | Why it matters here |
|---|---|---|
| `azurerm` backend ✔ | https://developer.hashicorp.com/terraform/language/backend/azurerm | Remote state with Entra ID auth (`use_azuread_auth`), partial backend config |
| `azurerm_kubernetes_cluster` | https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/kubernetes_cluster | AKS arguments used in `infra/main.tf` |
| `azurerm_federated_identity_credential` | https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/federated_identity_credential | GitHub OIDC trust on a user-assigned identity |
| Azure CNI Overlay (overview) ✔ | https://learn.microsoft.com/azure/aks/concepts-network-azure-cni-overlay | Pod CIDR outside the VNet, SNAT to node IP, must not overlap ExpressRoute/peered ranges |
| Azure CNI Overlay (configure) ✔ | https://learn.microsoft.com/azure/aks/azure-cni-overlay | `network_plugin_mode = "overlay"`, default pod CIDR `10.244.0.0/16` |
| AKS: Entra ID + Azure RBAC for Kubernetes | https://learn.microsoft.com/azure/aks/manage-azure-rbac | Namespace-scoped `RBAC Writer` for the deploy identity |
| AKS: disable local accounts | https://learn.microsoft.com/azure/aks/manage-local-accounts-managed-azure-ad | Why `local_account_disabled = true` forces Entra login |
| kubelogin | https://azure.github.io/kubelogin/ | `kubelogin convert-kubeconfig -l azurecli` in scripts and the pipeline |
| Storage data-plane roles | https://learn.microsoft.com/azure/storage/blobs/authorize-access-azure-active-directory | Root cause of the `403 AuthorizationPermissionMismatch` on `terraform init` |
| Azure mandatory MFA (Phase 2) ✔ | https://learn.microsoft.com/entra/identity/authentication/concept-mandatory-multifactor-authentication | Root cause of `AADSTS50076` on `az login`: MFA is enforced at Azure Resource Manager for CLI/IaC |
| Phase 2 announcement ✔ | https://azure.microsoft.com/en-us/blog/azure-mandatory-multifactor-authentication-phase-2-starting-in-october-2025/ | Enforcement timeline; workload identities are not affected |

### 1.3 CI/CD (GitHub Actions)

| Topic | Link | Why it matters here |
|---|---|---|
| GitHub OIDC with Azure ✔ | https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-azure | `id-token: write`, `azure/login`, audience `api://AzureADTokenExchange`; note the newer immutable `sub` claim format for repos created after 15 July 2026 |
| Microsoft: connect GitHub to Azure with OIDC | https://learn.microsoft.com/azure/developer/github/connect-from-azure-openid-connect | Same flow from the Azure side |
| Workload identity federation ✔ | https://learn.microsoft.com/entra/workload-id/workload-identity-federation | The concept behind "no secrets in the pipeline" |
| Trust on a user-assigned managed identity ✔ | https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust-user-assigned-managed-identity | Exactly what `azurerm_federated_identity_credential` creates |
| Reusable workflows | https://docs.github.com/en/actions/sharing-automations/reusing-workflows | `deploy.yaml` called per environment |
| Environments and protection rules | https://docs.github.com/en/actions/managing-workflow-runs-and-deployments/managing-deployments/managing-environments-for-deployment | The `dev` environment used in the OIDC subject |
| Docker build-push action + GHA cache | https://docs.docker.com/build/ci/github-actions/cache/ | `cache-from/cache-to: type=gha` |
| Kustomize | https://kubectl.docs.kubernetes.io/references/kustomize/ | `kustomize edit set image` to pin the digest |
| `kubectl rollout` | https://kubernetes.io/docs/reference/kubectl/generated/kubectl_rollout/ | `rollout status` and `rollout undo` for auto-rollback |

---

## Section 2 – Security hardening

| Topic | Link | Why it matters here |
|---|---|---|
| Security hardening for GitHub Actions | https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions | Pin actions to commit SHAs; script injection via untrusted input |
| Trivy | https://trivy.dev/ | Image and filesystem (SCA + secret) scans |
| Trivy GitHub Action | https://github.com/aquasecurity/trivy-action | Gate configuration: `severity`, `ignore-unfixed`, `exit-code` |
| govulncheck | https://go.dev/doc/security/vuln/ | Reachability-aware Go scanning; explains why it passed while Trivy failed on Go 1.24 stdlib (see `docs/ATTEMPTS.md`) |
| Go release policy | https://go.dev/doc/devel/release#policy | Only the two latest major Go versions get security fixes: why 1.24 had to go |
| Checkov | https://www.checkov.io/ | Terraform, Kubernetes and workflow policy checks; inline `#checkov:skip` with reasons |
| Pod Security Standards | https://kubernetes.io/docs/concepts/security/pod-security-standards/ | The `restricted` profile the namespace enforces |
| Pod Security Admission | https://kubernetes.io/docs/concepts/security/pod-security-admission/ | Namespace labels `pod-security.kubernetes.io/enforce` |
| Network Policies | https://kubernetes.io/docs/concepts/services-networking/network-policies/ | Default-deny ingress and egress |
| Azure CNI powered by Cilium | https://learn.microsoft.com/azure/aks/azure-cni-powered-by-cilium | What enforces the NetworkPolicy on AKS |
| Dependabot | https://docs.github.com/en/code-security/dependabot | Keeps SHA-pinned actions and base images current |
| CycloneDX (SBOM) | https://cyclonedx.org/ | SBOM format produced per build |

---

## Section 3 – Connectivity and network engineering (detailed)

### 3.1 Choosing the AWS ↔ Azure connectivity

| Topic | Link | What to take from it |
|---|---|---|
| **Azure Multicloud Interconnect** ✔ | https://learn.microsoft.com/azure/multicloud-interconnect/overview | Managed private AWS ↔ Azure link built on ExpressRoute: you create an ExpressRoute circuit with the *Multicloud Interconnect* port type. The page currently describes AWS support as both GA and preview, so **check its current status** |
| Multicloud Interconnect preview limits ✔ | https://learn.microsoft.com/azure/multicloud-interconnect/availability-limits | Private peering only; 1 Gbps during preview; limited regions |
| AWS Interconnect – multicloud with Azure (announcement) ✔ | https://aws.amazon.com/about-aws/whats-new/2026/08/aws-announces-AWS-interconnect-multicloud-microsoft-azure-preview/ | Azure leg entered public preview on 31 Aug 2026; available in Europe (Frankfurt), matching this design's region choice |
| AWS + Azure collaboration blog ✔ | https://aws.amazon.com/blogs/networking-and-content-delivery/aws-and-microsoft-azure-collaborate-to-expand-multicloud-networking/ | Both providers manage the physical links, VLANs and BGP sessions |
| Azure Multicloud Interconnect product page ✔ | https://azure.microsoft.com/en-gb/products/multicloud-interconnect | Free during public preview |
| AWS Interconnect open specification ✔ | https://github.com/aws/Interconnect | The interoperability API both clouds implement |
| DX + ExpressRoute through an exchange _(vendor)_ ✔ | https://megaport.com/blog/how-to-connect-aws-direct-connect-and-microsoft-azure-expressroute | The "virtual router at an exchange" pattern chosen in the design |
| Megaport Cloud Router on AWS Marketplace ✔ | https://aws.amazon.com/blogs/awsmarketplace/deploy-enterprise-multicloud-connectivity-in-under-an-hour-with-megaport-cloud-router-in-aws-marketplace/ | Virtual Layer 3 router with no hardware |
| Comparing private connectivity across clouds _(vendor)_ ✔ | https://www.megaport.com/blog/comparing-cloud-providers-private-connectivity | Transit VIFs, prefix limits, ExpressRoute's built-in two-circuit redundancy |

### 3.2 AWS side: Direct Connect, Transit Gateway, resilience

| Topic | Link | What to take from it |
|---|---|---|
| Direct Connect gateway ↔ Transit Gateway ✔ | https://docs.aws.amazon.com/directconnect/latest/UserGuide/direct-connect-transit-gateways.html | Allowed-prefix lists live on the DX gateway association |
| Create a transit VIF ✔ | https://docs.aws.amazon.com/directconnect/latest/UserGuide/create-transit-vif-for-gateway.html | TGW and DX gateway **must use different ASNs** (both default to 64512) |
| TGW attachments to a DX gateway ✔ | https://docs.aws.amazon.com/vpc/latest/tgw/tgw-dcg-attachments.html | One DX connection serving many VPCs |
| Direct Connect virtual interfaces ✔ | https://docs.aws.amazon.com/directconnect/latest/UserGuide/create-vif.html | Private vs public vs transit VIF |
| DX resiliency recommendations ✔ | https://aws.amazon.com/directconnect/resiliency-recommendation | Maximum resiliency = separate connections, devices and locations; VPN on TGW as backup |
| Resiliency Toolkit ✔ | https://docs.aws.amazon.com/directconnect/latest/UserGuide/resiliency_toolkit.html | 99.99% SLA model and built-in failover testing |
| Faster failover with BFD ✔ | https://aws.amazon.com/blogs/networking-and-content-delivery/best-practices-to-optimize-failover-times-for-overlay-tunnels-on-aws-direct-connect | Async BFD on DX VIFs: about 0.9 s detection vs about 3 s with BGP timers alone |
| Hybrid connectivity whitepaper – reliability ✔ | https://docs.aws.amazon.com/whitepapers/latest/hybrid-connectivity/reliability.html | DPD for VPN, BFD for DX |

### 3.3 Azure side: hub-spoke, ExpressRoute, firewall routing

| Topic | Link | What to take from it |
|---|---|---|
| Hub-spoke reference architecture ✔ | https://learn.microsoft.com/azure/architecture/networking/architecture/hub-spoke | The topology used for the Azure side |
| Hub-spoke with Virtual WAN ✔ | https://learn.microsoft.com/azure/architecture/networking/hub-spoke-vwan-architecture | The managed alternative once there are many spokes or regions |
| Traditional Azure network topology (CAF) ✔ | https://learn.microsoft.com/azure/cloud-adoption-framework/ready/azure-best-practices/traditional-azure-networking-topology | Peering is not transitive; transit needs UDRs + firewall/NVA |
| Azure Firewall routing in hub-spoke ✔ | https://learn.microsoft.com/azure/firewall/firewall-multi-hub-spoke | Override GatewaySubnet system routes towards the firewall, or traffic becomes asymmetric and is dropped |
| ExpressRoute FastPath and asymmetry ✔ | https://techcommunity.microsoft.com/blog/azurenetworkingblog/expressroute-fastpath-for-udrs-and-vnet-peering/4171115 | Default ER data path is asymmetric; how FastPath and UDRs interact |
| ExpressRoute encryption (MACsec / IPsec) ✔ | https://learn.microsoft.com/azure/expressroute/expressroute-about-encryption | ER private peering is **not encrypted by default**; MACsec needs ExpressRoute Direct |
| Secure ExpressRoute ✔ | https://learn.microsoft.com/azure/expressroute/secure-expressroute | MACsec keys in Key Vault; IPsec VPN over ER private peering |
| Network encryption requirements (CAF) ✔ | https://learn.microsoft.com/azure/cloud-adoption-framework/ready/azure-best-practices/define-network-encryption-requirements | When to use MACsec, IPsec over ER, or app-level TLS |

### 3.4 Site-to-site VPN (day-one path and backup)

| Topic | Link | What to take from it |
|---|---|---|
| AWS ↔ Azure BGP VPN (Microsoft) ✔ | https://learn.microsoft.com/azure/vpn-gateway/vpn-gateway-howto-aws-bgp | Active-active Azure gateway + 2 AWS connections = 4 tunnels; APIPA BGP addresses |
| AWS ↔ Azure BGP VPN (AWS re:Post) ✔ | https://repost.aws/knowledge-center/vpn-azure-aws-bgp | AWS APIPA range 169.254.21.0–169.254.22.255; IPsec lifetime 3600 s max on AWS |
| Configure BGP on Azure VPN Gateway ✔ | https://learn.microsoft.com/azure/vpn-gateway/configure-bgp | ASNs, peer IPs, active-active details |
| TCP/IP tuning, MTU and MSS ✔ | https://learn.microsoft.com/azure/virtual-network/virtual-network-tcpip-performance-tuning | VPN encapsulation overhead and MSS; Microsoft recommends clamping TCP MSS to **1350** on Azure VPN tunnels |

### 3.5 Kubernetes networking on both clouds

| Topic | Link | What to take from it |
|---|---|---|
| EKS custom networking ✔ | https://docs.aws.amazon.com/eks/latest/best-practices/custom-networking.html | Pod IPs from a secondary CIDR in `100.64.0.0/10` (CG-NAT), via `ENIConfig` |
| EKS networking best practices ✔ | https://docs.aws.amazon.com/eks/latest/best-practices/networking.html | VPC CNI behaviour and SNAT |
| EKS network policies (VPC CNI) ✔ | https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy-configure.html | Off by default; needs VPC CNI 1.14+ and `enableNetworkPolicy` |
| AWS Load Balancer Controller ✔ | https://docs.aws.amazon.com/eks/latest/userguide/aws-load-balancer-controller.html | Internal ALB for the frontend (`alb.ingress.kubernetes.io/scheme: internal`) |
| AKS egress through Azure Firewall ✔ | https://learn.microsoft.com/azure/aks/limit-egress-traffic | `outboundType: userDefinedRouting` with FQDN rules |
| AKS outbound types ✔ | https://learn.microsoft.com/azure/aks/egress-outboundtype | UDR outbound means no public egress IP |
| AKS private cluster / network isolated ✔ | https://learn.microsoft.com/azure/aks/concepts-network-isolated | Private link-based API vs API Server VNet Integration |
| Private AKS behind Azure Firewall (architecture) ✔ | https://learn.microsoft.com/azure/architecture/guide/aks/aks-firewall | Terraform-built private AKS in hub-spoke |
| Istio add-on internal/external ingress ✔ | https://learn.microsoft.com/azure/aks/istio-deploy-ingress | Internal ingress gateway with a private IP |
| Istio add-on ingress troubleshooting ✔ | https://learn.microsoft.com/troubleshoot/azure/azure-kubernetes/extensions/istio-add-on-ingress-gateway | **Custom IPs on the add-on's ingress gateways are not supported** (see follow-ups below) |
| Istio add-on secure (m)TLS gateway ✔ | https://learn.microsoft.com/azure/aks/istio-secure-gateway | TLS/mTLS at the internal gateway |

### 3.6 DNS across clouds

| Topic | Link | What to take from it |
|---|---|---|
| Route 53 Resolver overview ✔ | https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/resolver.html | Inbound/outbound endpoints for hybrid DNS over VPN/DX |
| Forwarding outbound queries ✔ | https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/resolver-forwarding-outbound-queries.html | Forwarding rule for `azure.internal.example.com` → Azure inbound endpoint |
| Resolver endpoints and rules (whitepaper) ✔ | https://docs.aws.amazon.com/whitepapers/latest/hybrid-cloud-dns-options-for-vpc/route-53-resolver-endpoints-and-forwarding-rules.html | Reference architecture; deploy endpoints across AZs |
| Azure DNS Private Resolver overview ✔ | https://learn.microsoft.com/azure/dns/dns-private-resolver-overview | Limits (rulesets, QPS per endpoint) |
| Endpoints and rulesets ✔ | https://learn.microsoft.com/azure/dns/private-resolver-endpoints-rulesets | **Don't link a ruleset to the VNet hosting the inbound endpoint it targets**: it causes resolution loops |
| Hybrid DNS with the Private Resolver ✔ | https://learn.microsoft.com/azure/dns/private-resolver-hybrid-dns | End-to-end forwarding procedure |
| DNS Private Resolver architecture ✔ | https://learn.microsoft.com/azure/architecture/networking/architecture/azure-dns-private-resolver | Hub-based design with inbound/outbound subnets |
| PostgreSQL Flexible Server + Private Link ✔ | https://learn.microsoft.com/azure/postgresql/flexible-server/concepts-networking-private-link | `privatelink.postgres.database.azure.com`, CNAME chain, hub-linked zones |
| PostgreSQL private access (VNet integration) ✔ | https://learn.microsoft.com/azure/postgresql/flexible-server/concepts-networking | The alternative to Private Endpoint and its DNS rules |
| Kubernetes DNS for Pods (`ndots`) | https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/ | Why `ndots:5` multiplies lookups for external names (Section 4 latency hypothesis) |

### 3.7 Identity and visibility across clouds

| Topic | Link | What to take from it |
|---|---|---|
| Workload identity federation (incl. AWS and any Kubernetes) ✔ | https://learn.microsoft.com/entra/workload-id/workload-identity-federation | Supported for workloads on EKS, and for AWS via IAM outbound identity federation |
| Trust an external IdP ✔ | https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust | Issuer + subject must match the EKS service-account token exactly |
| AKS workload identity ✔ | https://learn.microsoft.com/azure/aks/workload-identity-overview | Backend → PostgreSQL with Entra auth and no password |
| EKS ↔ AKS workload identity comparison ✔ | https://learn.microsoft.com/azure/architecture/aws-professional/eks-to-aks/workload-identity | IRSA vs Entra Workload ID side by side |
| Azure VNet flow logs ✔ | https://learn.microsoft.com/azure/network-watcher/vnet-flow-logs-overview | Successor to NSG flow logs; feeds the SIEM |
| AWS Transit Gateway flow logs ✔ | https://docs.aws.amazon.com/vpc/latest/tgw/tgw-flow-logs.html | Cross-VPC and hybrid traffic in one place |

### 3.8 Follow-ups for `docs/network-design.md` found during this research

1. **Add Azure Multicloud Interconnect / AWS Interconnect – multicloud** to
   the connectivity comparison. It is managed by both providers, available in
   Frankfurt, but capped at 1 Gbps in preview. It is a strong "Phase 2" option
   once it leaves preview, and it removes the exchange provider from the path.
2. **Backend ingress IP:** the AKS Istio add-on does not support pinning its
   internal ingress gateway to a custom IP. Either reference the backend by
   DNS name only (private zone record kept up to date) or expose it through
   an internal `LoadBalancer` Service with a static private IP annotation.
3. **VPN MSS:** use **1350** (Microsoft's recommendation for Azure VPN), not
   1360.
4. **ASN plan:** state distinct ASNs for TGW, DX gateway, Azure VPN gateway
   and the virtual routers (TGW and DX gateway must differ).

---

## Section 4 – SRE, observability and reliability

| Topic | Link | Why it matters here |
|---|---|---|
| SRE Workbook – Alerting on SLOs ✔ | https://sre.google/workbook/alerting-on-slos/ | Multi-window, multi-burn-rate alerts (14.4× / 6× / 3× / 1×) used in `alerts.yaml` |
| SRE Workbook – Implementing SLOs | https://sre.google/workbook/implementing-slos/ | Choosing SLIs, error budget policy |
| Burn-rate alerts in Grafana _(vendor)_ ✔ | https://grafana.com/blog/2025/02/28/how-to-implement-multi-window-multi-burn-rate-alerts-with-grafana-cloud/ | Practical implementation of the workbook alerts |
| OpenTelemetry HTTP metrics semantic conventions | https://opentelemetry.io/docs/specs/semconv/http/http-metrics/ | `http.server.request.duration` and its default buckets (0.5 s boundary) |
| OpenTelemetry database client metrics | https://opentelemetry.io/docs/specs/semconv/database/database-metrics/ | `db.client.connection.count` / `.max` for pool saturation |
| OpenTelemetry Collector | https://opentelemetry.io/docs/collector/ | Agent + gateway deployment, processors |
| Tail sampling processor | https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/tailsamplingprocessor | Keep all errors and slow traces |
| W3C Trace Context | https://www.w3.org/TR/trace-context/ | `traceparent` as the cross-cloud correlation ID |
| Prometheus recording rules | https://prometheus.io/docs/prometheus/latest/configuration/recording_rules/ | `slo:*` recording rules |
| promtool rule unit tests | https://prometheus.io/docs/prometheus/latest/configuration/unit_testing_rules/ | Validating `alerts.yaml` (TESTING.md A10) |
| Prometheus Operator `PrometheusRule` | https://prometheus-operator.dev/docs/developer/alerting/ | The format of `alerts.yaml` |
| Grafana exemplars | https://grafana.com/docs/grafana/latest/fundamentals/exemplars/ | Jump from a latency spike to its trace |
| Blackbox exporter | https://github.com/prometheus/blackbox_exporter | Synthetic availability probes, including the cross-cloud probe |
| Kubernetes CPU limits and throttling | https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/ | Background for the "no CPU limit" decision and the throttling alert |

---

## Tooling used to produce and test this repo

| Tool | Link |
|---|---|
| actionlint | https://github.com/rhysd/actionlint |
| Mermaid (flowcharts, sequence diagrams) | https://mermaid.js.org/ |
| Mermaid in GitHub Markdown | https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/creating-diagrams |
| mermaid-cli (`mmdc`) | https://github.com/mermaid-js/mermaid-cli |
| GitHub CLI | https://cli.github.com/manual/ |
