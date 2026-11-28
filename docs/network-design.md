# Multi-Cloud Network Design

**Scope:** frontend on AWS EKS, backend API on Azure AKS, PostgreSQL on Azure,
connected privately with **no public endpoints**.

## 1. Assumptions

| # | Assumption |
|---|---|
| A1 | Users are internal and reach the frontend over the corporate WAN (already connected to AWS). If public users were needed, the only exception would be one controlled entry point: CloudFront + WAF → **internal** ALB. |
| A2 | The frontend is server-side (SSR/BFF): **pods** call the backend, browsers never do. So only the EKS VPC needs routes to Azure, not every user. |
| A3 | Regions: AWS `eu-central-1` and Azure `germanywestcentral`, both in Frankfurt. This keeps the cross-cloud round trip to a few milliseconds. |
| A4 | Enterprise IPAM owns `10.0.0.0/8`; this application gets the ranges below. `100.64.0.0/10` is reserved for pod ranges that are never routed. |
| A5 | One production region per cloud; a DR region repeats the same pattern with its own CIDRs. |

## 2. Topology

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

## 3. CIDR plan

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

## 4. Connectivity selection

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

## 5. DNS flow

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

## 6. Traffic flow and security controls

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

## 7. Scalability, resilience and operations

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

## 8. Risks and open questions

| Risk / question | Mitigation |
|---|---|
| Cross-cloud dependency adds latency and a failure domain to every request | Same metro (A3); timeouts, retries with jitter, and circuit breaking in the frontend; monitored in Section 4 |
| Exchange provider is a shared dependency | Two sites; the VPN backup uses a different provider (the internet) |
| Firewall becomes a throughput bottleneck | Premium SKU autoscale; monitor SNAT/throughput metrics |
| Do external users ever need access? | If yes, add CloudFront + WAF → internal ALB as the single public edge (A1) |
