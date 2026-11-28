# Observability & Reliability Design

**System:** frontend on AWS EKS → backend API on Azure AKS → Azure PostgreSQL,
connected privately (see [network-design.md](network-design.md)).
**Problem:** no observability today; users see **latency spikes and
intermittent failures**. Goal: detect user impact quickly, find the cause
fast, and stop paging on noise.

## 1. Approach and tooling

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

## 2. Metrics: the four golden signals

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

## 3. SLOs and error budgets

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

## 4. Dashboards

### 4.1 Executive service health (management KPIs)

Audience: management and product. One screen, no Kubernetes terms.

- Current status per user journey (green / amber / red) from the SLO alerts
- **Availability and latency SLO, 30 days**, against target
- **Error budget remaining** (%) and burn-rate trend
- Request volume (business activity) with week-over-week comparison
- Incidents this month: count, **MTTD / MTTR**, link to postmortems
- Deployment frequency and change failure rate (DORA), from pipeline events

### 4.2 Application observability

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

### 4.3 Infrastructure observability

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

## 5. Logging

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

## 6. Alerting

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

## 7. Investigating the current latency spikes and intermittent failures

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

## 8. Operational practices and rollout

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

## 9. Trade-offs and limitations

- **Operating cost of the stack:** self-hosting Mimir/Loki/Tempo is real
  work; Grafana Cloud or a commercial APM trades that for licence cost.
- **Sampling:** tail sampling can miss rare non-error paths; errors and slow
  requests are always kept.
- **Request-based SLIs miss "no traffic" outages**, so synthetic probes and
  `NoTrafficOrMetrics` cover that gap.
- **Thresholds are starting points** (500 ms, 99.9%, 25% throttling); they
  should be tuned on a few weeks of real data before paging on them.
