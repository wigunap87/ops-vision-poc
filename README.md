# Ops Vision — Fund Transfer Observability PoC

> **Assessment:** Lead Software Engineer / Tech Lead — IYKRA  
> **Case Study:** Bank B — Ops Vision Initiative  
> **Scope:** End-to-end observability, monitoring & alerting for the Fund Transfer flow on B Mobile

---

## Table of Contents

1. [Part A — Observability Strategy](#part-a--observability-strategy)
2. [Part B — System Architecture](#part-b--system-architecture)
3. [Part C — Proof of Concept (PoC)](#part-c--proof-of-concept-poc)
4. [How to Run](#how-to-run)
5. [End-to-End Testing](#end-to-end-testing)
6. [AI Usage Disclosure](#ai-usage-disclosure)

---

## Part A — Observability Strategy

### 1. Critical Metrics (KPI / SLI / SLO)

| # | Metric | Type | SLI / Threshold | Business Impact |
|---|--------|------|-----------------|-----------------|
| 1 | **Fund Transfer Success Rate** | SLI | > 99.5% | Direct customer trust & revenue protection |
| 2 | **P95 Latency** | SLI | < 500 ms | User experience & app responsiveness |
| 3 | **Error Rate by Failure Code** | KPI | < 1% per code | Root-cause isolation & targeted fixes |
| 4 | **Transaction Volume per Minute** | KPI | Baseline + anomaly detection | Capacity planning & fraud detection |
| 5 | **Alert Delivery Latency** | SLO | < 30 s from trigger to WA/Ticket | Mean Time To Detect (MTTD) |

### 2. Telemetry Strategy

#### Metrics (Prometheus)
- **Counter:** `fund_transfer_total` — labelled by `status` (success/failed) and `error_code`
- **Histogram:** `fund_transfer_latency_seconds` — bucketed latency distribution for percentile calculation
- **Gauge (conceptual):** Active concurrent transfers

#### Logs (JSON Structured)
Every transfer request emits a structured JSON log containing:
- `timestamp` — ISO-8601
- `event` — `fund_transfer`
- `status` — success / failed
- `error_code` — e.g. `INSUFFICIENT_BALANCE`, `TIMEOUT`
- `latency_ms`
- `trace_id` — for distributed trace correlation (conceptual in this PoC)

> **Production Note:** Logs should be shipped to a centralised log store (Loki / Elasticsearch) for long-term audit and compliance.

#### Traces (Conceptual)
- Distributed tracing via **OpenTelemetry** spans across:
  - B Mobile → API Gateway → Fund Transfer Service → Core Banking → Notification Service
- Enables end-to-end latency attribution and bottleneck identification.

### 3. Anomaly Detection Logic & Thresholds

#### Global Service Health

| Severity | Condition | Action |
|----------|-----------|--------|
| **Warning** | P95 latency > 500 ms for 2 min | Page on-call engineer (low priority) |
| **Critical** | Failure rate > 10% for 1 min | Trigger WhatsApp alert + create incident ticket |
| **Critical** | Failure rate > 25% for 30 s | Escalate to SRE manager + broadcast alert |

#### Geo-Based Anomaly Detection

For a bank serving millions of customers across the Indonesian archipelago, regional failures (e.g. ISP outage in Surabaya, CDN degradation in Bali) must be isolated quickly.

| Severity | Condition | Action |
|----------|-----------|--------|
| **Warning** | Failed transfer rate in 1 region > 1.5× 7-day rolling baseline | Notify regional ops team |
| **Critical** | Failed transfer rate in 1 region > 3× 7-day rolling baseline | Isolate region-specific issue (ISP, CDN, DC problem); escalate to network ops |

**Implementation logic:**
```promql
# Per-region failure rate
rate(fund_transfer_total{status="failed",region="JKT"}[5m])
/
rate(fund_transfer_total{region="JKT"}[5m])

# Compare against 7-day hourly baseline (stored in Thanos / Cortex)
# Alert when current > 3 * baseline_mean for that hour-of-day
```

#### System-Wide Degradation Detection

Simultaneous spikes across multiple unrelated error codes are a strong signal of upstream dependency failure (e.g. core banking timeout causing cascading errors).

| Severity | Condition | Action |
|----------|-----------|--------|
| **Critical** | ≥3 distinct error codes each spike > 2× baseline within 5 min | Escalate to SRE manager + broadcast alert |
| **Critical** | Transaction volume drops > 50% within 10 min | Possible upstream dependency failure; trigger immediate investigation |

**Implementation logic:**
```promql
# Detect simultaneous spike in unrelated error codes
(
  rate(fund_transfer_total{status="failed",error_code="TIMEOUT"}[5m]) > 2 * baseline_timeout
)
and
(
  rate(fund_transfer_total{status="failed",error_code="INSUFFICIENT_BALANCE"}[5m]) > 2 * baseline_insufficient
)
and
(
  rate(fund_transfer_total{status="failed",error_code="SYSTEM_ERROR"}[5m]) > 2 * baseline_system
)
```

#### Statistical / Dynamic Anomaly Detection

Static thresholds are insufficient for flows with daily seasonality (peak hours vs off-hours). We layer a **dynamic Z-score** model on top:

- **Baseline window:** 7-day rolling average per hour-of-day (accounts for daily seasonality).
- **Dynamic threshold:** `|current - rolling_mean| > 3 × rolling_std`
- **Business-hour adjustment:** Lower sensitivity (wider bands) during known peak hours to avoid alert fatigue.

**Why this matters for Bank B:** Fund transfer volume at 09:00 on payday is 10× higher than at 03:00. A static threshold would either miss anomalies at night or spam during the day.

The thresholds are intentionally aggressive for a financial flow to ensure rapid response.

---

## Part B — System Architecture

### High-Level Design

```mermaid
flowchart TB
    subgraph Sources["Digital Applications"]
        BM["B Mobile\n(Strategic App)"]
        BC["B Corp\n(Strategic App)"]
        OA["Other Digital Apps"]
    end

    subgraph Ingestion["Ingestion Layer"]
        FTS["Fund Transfer Service\nFastAPI + prometheus-client"]
        Otel["OpenTelemetry SDK\n(Conceptual)"]
    end

    subgraph Processing["Processing & Storage"]
        Prom["Prometheus\nTSDB + Alert Rules"]
        AM["Alertmanager\nRouting & Grouping"]
        Graf["Grafana\nDashboards & Visualisation"]
    end

    subgraph Actions["Alerting & Ticketing"]
        WR["Webhook Receiver\n(Mock WA + Ticket)"]
        WA["WhatsApp Alerts\n(Technical Support)"]
        TK["Automated Tickets\n(Internal System)"]
    end

    BM -->|HTTP /transfer| FTS
    BC -->|HTTP /transfer| FTS
    OA -->|HTTP /transfer| FTS
    FTS -->|/metrics| Prom
    FTS -->|JSON Logs| Loki[(Loki / ES\nLong-term Audit)]
    Prom -->|Alert| AM
    AM -->|Webhook| WR
    WR -->|Simulate| WA
    WR -->|Simulate| TK
    Prom -->|Query| Graf
    Graf -->|Visualise| Prom
```

### Ingestion & Processing

#### Modern Applications (B Mobile, B Corp, etc.)

Modern microservices instrument themselves directly with **OpenTelemetry SDK** or **Prometheus client libraries**. Telemetry is pushed to an **OpenTelemetry Collector** (deployment mode) which filters, batches, and routes data to downstream consumers. This collector acts as a single ingress point, simplifying firewall rules and credential rotation.

#### Legacy Enterprise Systems

Bank B operates numerous legacy systems (mainframe COBOL, IBM WebSphere, Oracle DB) that cannot be instrumented directly. We use an **agent-based, zero-code-change** strategy:

| Legacy Type | Ingestion Method | Zero Code Change? | Data Produced |
|-------------|------------------|-------------------|---------------|
| **Mainframe / COBOL** | Filebeat / Fluentd tailing log files + parsing | ✅ Yes | Logs, parsed metrics |
| **Enterprise Java (WebSphere, WebLogic)** | OpenTelemetry Java Agent auto-instrumentation | ✅ Yes | Traces, JVM metrics, HTTP metrics |
| **Database (Oracle, DB2)** | `sql_exporter` / `oracle_exporter` sidecar | ✅ Yes | Query performance, connection pool, slow query metrics |
| **Network / Load Balancer (F5, A10)** | SNMP exporter + Blackbox exporter (synthetic probes) | ✅ Yes | Network health, synthetic latency, SSL certificate expiry |

All agents forward to the **OpenTelemetry Collector**, which then writes to **Kafka topics** (`metrics-raw`, `logs-raw`, `traces-raw`). Kafka decouples telemetry production from consumption, ensuring core banking apps never experience back-pressure during burst traffic (e.g. payday salary transfers).

#### Legacy Ingestion Architecture Diagram

```mermaid
flowchart LR
    subgraph Legacy["Legacy Enterprise Systems"]
        MF["Mainframe (COBOL)\nLog Files"]
        WSP["WebSphere (Java)\nJMX + OTel Agent"]
        ORA["Oracle DB\nsql_exporter"]
        LB["F5 / Load Balancer\nSNMP + Blackbox"]
    end

    subgraph Agents["Ingestion Agents"]
        FB["Filebeat"]
        JMX["JMX Exporter"]
        OJ["OTel Java Agent"]
        SE["SQL Exporter"]
        SNMP["SNMP Exporter"]
        BB["Blackbox Exporter"]
    end

    subgraph Collector["OpenTelemetry Collector"]
        OC["Receive → Filter → Batch → Route"]
    end

    subgraph Kafka["Kafka Topics"]
        K_M["metrics-raw"]
        K_L["logs-raw"]
        K_T["traces-raw"]
    end

    subgraph Downstream["Downstream Consumers"]
        Prom["Prometheus"]
        Loki["Loki / Elasticsearch"]
        Tempo["Tempo / Jaeger"]
    end

    MF --> FB
    WSP --> JMX & OJ
    ORA --> SE
    LB --> SNMP & BB
    
    FB --> OC
    JMX --> OC
    OJ --> OC
    SE --> OC
    SNMP --> OC
    BB --> OC
    
    OC --> K_M & K_L & K_T
    
    K_M --> Prom
    K_L --> Loki
    K_T --> Tempo
```

### Component Breakdown

| Component | Technology | Justification |
|-----------|------------|---------------|
| **Instrumentation** | `prometheus-client` (Python) | Minimal overhead, native histogram support, widely adopted |
| **Ingestion (Modern)** | **OpenTelemetry Collector** | Single ingress point for OTLP; filters, batches, routes to Kafka / Prometheus / Loki |
| **Ingestion (Production)** | **Kafka** | Decouples telemetry from core banking; handles burst traffic without back-pressure |
| **Metrics Storage** | **Prometheus** | Pull-based, optimised for time-series, powerful PromQL, native alerting |
| **Log Storage** | **Loki / Elasticsearch** | Long-term retention, full-text search, compliance audit trails |
| **Dashboards** | **Grafana** | Rich visualisation, alert annotation, multi-tenant support |
| **Alerting** | **Prometheus Alertmanager** | Grouping, deduplication, routing by severity/team, webhook integration |
| **Notification** | **WhatsApp Business API** (mocked) | Instant reach to on-call engineers; high open-rate |
| **Ticketing** | **Internal Ticketing API** (mocked) | Structured incident tracking, post-mortem linkage |

### Data Flow

1. **B Mobile** calls `POST /transfer` on the **Fund Transfer Service**.
2. The service:
   - Processes the request (simulated success/failure) tagged with a `region` label.
   - Increments Prometheus counters & histograms (now with `region` dimension).
   - Emits structured JSON logs to stdout.
3. **Prometheus** scrapes `/metrics` every 5 s.
4. Prometheus evaluates alert rules every 15 s (global, geo-based, and system-wide rules).
5. When a rule fires (e.g. failure rate > 10% globally, or > 3× baseline in a single region), Prometheus sends the alert to **Alertmanager**.
6. Alertmanager routes the alert to the **Webhook Receiver** via HTTP POST.
7. The receiver logs the payload, simulating:
    - A WhatsApp message sent to the tech-support team.
    - An incident ticket created in the internal system.
8. **Grafana** continuously visualises metrics for SRE dashboards, with per-region drill-down.

### Storage Strategy

| Data Type | Storage | Retention | Use Case |
|-----------|---------|-----------|----------|
| Metrics | Prometheus TSDB | 15 days | Real-time monitoring, SLO tracking |
| Metrics (long-term) | Thanos / Cortex / Mimir | 1+ years | Capacity planning, trend analysis, dynamic baseline computation |
| Logs | Loki / Elasticsearch | 90 days – 1 year | Debugging, compliance, audit, fraud investigation |
| Traces | Jaeger / Tempo | 7–14 days | Performance optimisation, root-cause analysis across microservices |

### Non-Functional Considerations

- **Zero-impact on core banking:** Telemetry is emitted asynchronously (out-of-band). In production, Kafka buffers and OTel Collector batching ensure core apps never wait on observability pipelines.
- **High availability:** Prometheus runs in pairs (HA pair) with Thanos sidecar for deduplication. Alertmanager runs clustered. Kafka runs with replication factor ≥3.
- **Security:** Metrics endpoints are internal-only; logs are redacted for PII; TLS for all inter-service communication; API keys for runtime config endpoints.

---

## Part C — Proof of Concept (PoC)

This PoC demonstrates a working end-to-end pipeline:

- Simulated **Fund Transfer Service** (FastAPI) with random success/failure, now tagged by **region** (`JKT`, `SBY`, `BDG`, `DPS`).
- **Runtime configuration** via `POST /config` (protected by API key) — change failure rate and latency without rebuilding containers.
- **Prometheus** scrapes metrics and evaluates alert rules (global + geo-based + system-wide).
- **Alertmanager** routes firing alerts to a webhook.
- **Webhook Receiver** (FastAPI) logs the alert, simulating WA + ticket creation.
- **Grafana** dashboard pre-loaded with 4 panels: Success Rate, P95 Latency, Error Rate, Transaction Volume.

### Project Structure

```
ops-vision-poc/
├── .env
├── README.md
├── e2e-test.sh          ← Automated end-to-end test suite
├── diagrams/
│   ├── architecture.mmd
│   └── legacy-ingestion.mmd
├── fund-transfer-service/
│   ├── main.py
│   ├── requirements.txt
│   └── Dockerfile
├── webhook-receiver/
│   ├── main.py
│   ├── requirements.txt
│   └── Dockerfile
├── prometheus/
│   ├── prometheus.yml
│   └── alert.rules.yml
├── alertmanager/
│   └── alertmanager.yml
├── grafana/
│   └── provisioning/
│       ├── dashboards/
│       │   ├── dashboard.yml
│       │   └── ops-vision-dashboard.json
│       └── datasources/
│           └── datasource.yml
└── docker-compose.yml
```

---

## How to Run

### Prerequisites

- Docker Engine >= 24.x
- Docker Compose >= 2.x
- `curl` (for manual testing)
- ~2 GB free RAM

### Environment Variables (Optional)

All service ports and Grafana credentials are externalised via `.env`. The repository includes a `.env` file with sensible defaults.

| Variable | Default | Description |
|----------|---------|-------------|
| `FUND_TRANSFER_PORT` | `18000` | Host port for Fund Transfer Service |
| `WEBHOOK_RECEIVER_PORT` | `18001` | Host port for Webhook Receiver |
| `PROMETHEUS_PORT` | `19090` | Host port for Prometheus |
| `ALERTMANAGER_PORT` | `19093` | Host port for Alertmanager |
| `GRAFANA_PORT` | `13000` | Host port for Grafana |
| `GF_SECURITY_ADMIN_USER` | `admin` | Grafana admin username |
| `GF_SECURITY_ADMIN_PASSWORD` | `admin` | Grafana admin password |

If any default port conflicts with a local service, edit `.env` before starting the stack — no code changes required.

### Start the Stack

```bash
# Clone / navigate to repo
cd ops-vision-poc

# Copy environment variables template
cp .env.example .env

# (Optional) Edit .env if any default port conflicts with your local services

# Build and start all services
docker-compose up --build
```

This will launch:

| Service | URL | Purpose |
|---------|-----|---------|
| Fund Transfer Service | http://localhost:18000 | Simulated API + `/metrics` |
| Webhook Receiver | http://localhost:18001 | Mock alert consumer |
| Prometheus | http://localhost:19090 | Metrics & alerting engine |
| Alertmanager | http://localhost:19093 | Alert routing UI |
| Grafana | http://localhost:13000 | Dashboards (admin / admin) |

> **Note:** If you changed ports in `.env`, use those ports instead. On first run, Grafana may take 10–15 seconds to initialise provisioning.

---

## Post-Start Verification

Before testing, ensure every container is healthy:

```bash
docker ps --format "table {{.Names}}\t{{.Status}}"
```

Expected:
```
NAMES                    STATUS
fund-transfer-service    Up 30 seconds (healthy)
webhook-receiver         Up 30 seconds (healthy)
prometheus               Up 30 seconds
alertmanager             Up 30 seconds
grafana                  Up 30 seconds
```

Then verify **Prometheus** is scraping all targets successfully:

1. Open http://localhost:19090/targets
2. Confirm `fund-transfer-service` shows **UP** (green)
3. Confirm `webhook-receiver` shows **UP** (green)

If any target shows **DOWN** (red), wait 10–15 seconds and refresh — the first scrape may overlap with container startup.

---

## End-to-End Testing

### Automated Test Suite (`e2e-test.sh`)

A fully automated Bash test suite is included to validate the entire observability pipeline without manual steps.

```bash
# Ensure the stack is running first
docker-compose up -d

# Run the automated test
./e2e-test.sh
```

**What it covers (16 assertions):**

| Step | Assertion | Description |
|------|-----------|-------------|
| 1 | Metrics endpoint exposes `fund_transfer_total` | Service instrumentation is active |
| 2 | Prometheus reports `up=1` | Scraping is healthy |
| 3 | Runtime config shows `failure_rate=0.05` | Default config is correct |
| 4 | Normal traffic generates Prometheus metrics | Traffic loop works end-to-end |
| 5 | `FundTransferHighFailureRate` alert fires | Alert rule evaluation is correct |
| 6 | Webhook receives alert payload | `alert_received` event logged |
| 7 | Webhook simulates WhatsApp alert | `whatsapp_alert_sent` event logged |
| 8 | Webhook simulates ticket creation | `ticket_created` event logged |
| 9 | Alert resolves after restoring normal config | `rate()` drops below threshold |
| N-1 | `up=0` when service is stopped | Target-down detection |
| N-2 | `rate()` handles zero traffic gracefully | No Prometheus errors on empty series |
| N-3 | Invalid config rejected with HTTP 422 | Input validation (failure_rate > 1.0, latency_max ≤ 0) |
| N-4 | Region alert fires for isolated degradation | `FundTransferRegionFailureSpike` for JKT |
| N-5 | Alertmanager retries when webhook is down | Retry logs visible; pipeline resumes after restart |
| N-6 | `rate()` handles slow traffic gracefully | No NaN or error on very low volume |

**Requirements to run:**
- All containers healthy (`docker-compose up -d`)
- Bash 4+ with `curl`, `grep`, `docker` CLI available
- ~15 minutes total runtime (dominated by Prometheus `rate()` windows and alert `for` periods)

> **Tip:** For a clean test run, reset the stack first: `docker-compose down -v && docker-compose up -d`

---

### Manual Testing Steps

If you prefer to step through the pipeline manually, follow the sections below.

### Service URLs

| Service | Default URL | Notes |
|---------|-------------|-------|
| Fund Transfer API | http://localhost:18000/docs | Swagger UI |
| Prometheus | http://localhost:19090 | Targets, query metrics |
| Alertmanager | http://localhost:19093 | Active alerts |
| Grafana | http://localhost:13000 (admin/admin) | Dashboards |
| Webhook Receiver | http://localhost:18001/docs | Mock webhook |

> If you customised `.env`, adjust the URLs accordingly.

---

### 1. Verify Metrics Endpoint

Before generating traffic, confirm metrics are exposed:

```bash
curl -s http://localhost:18000/metrics | grep fund_transfer_total
```

Expected output:
```
# HELP fund_transfer_total Total fund transfer requests
# TYPE fund_transfer_total counter
fund_transfer_total{error_code="none",region="JKT",status="success"} 0.0
```

Also verify Prometheus is scraping successfully:
```bash
curl -s 'http://localhost:19090/api/v1/query?query=up'
```
Expected: `up{job="fund-transfer-service"} = 1`

---

### 2. Check Runtime Configuration

The service now supports hot-reloadable runtime config:

```bash
curl -s http://localhost:18000/config
```

Expected:
```json
{"failure_rate": 0.05, "latency_max": 0.8, "regions": ["JKT", "SBY", "BDG", "DPS"]}
```

---

### 3. Generate Normal Traffic

In a **separate terminal** (the `while true` loop will keep running there):

```bash
while true; do
  curl -s -X POST http://localhost:18000/transfer > /dev/null
  sleep 0.5
done
```

> **Tip:** This sends ~2 requests per second continuously. Leave this terminal running. Open another terminal for the remaining steps. To stop traffic later, press `Ctrl+C` in that terminal.

After ~30 seconds, open the Grafana dashboard:
```
http://localhost:13000/d/ops-vision/ops-vision-fund-transfer-dashboard
```

> **Note:** If the direct link does not work, open Grafana at http://localhost:13000, log in with `admin / admin`, then click **Dashboards → Browse → Ops Vision - Fund Transfer Dashboard**.


You should see:
- Success rate ~95%
- Error rate fluctuating around 5%
- P95 latency under 1 s
- Metrics broken down by region in Prometheus

---

### 4. Trigger an Alert (High Failure Rate) — No Rebuild Required

> **Important:** The traffic generator from Step 3 must still be running. The alert relies on `rate()` which needs sustained traffic to evaluate correctly.

Use the runtime config endpoint to instantly raise the failure rate:

```bash
curl -X POST "http://localhost:18000/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer opsvision-poc-key"
```

Keep the traffic running. Within **1–2 minutes**, the alert `FundTransferHighFailureRate` will fire.

Watch the Alertmanager UI (http://localhost:19093) — the alert will appear as **Firing** (red).

> **Why 1–2 minutes?** Prometheus evaluates rules every 15s, but the alert rule has `for: 1m` — the condition must hold for 1 full minute before firing. Plus the `rate()` window is 2m, so you need at least 2 minutes of sustained high-failure traffic.

---

### 5. Verify Alert Delivery

Check the webhook receiver logs:

```bash
docker logs -f webhook-receiver
```

You should see a complete alert lifecycle:

**a) Alert Firing:**
```json
{"event": "alert_received", "payload": {"status": "firing", ...}}
{"event": "whatsapp_alert_sent", "severity": "critical", "summary": "High failure rate detected on Fund Transfer", "team": "tech-support"}
{"event": "ticket_created", "alertname": "FundTransferHighFailureRate", "service": "fund-transfer"}
```

**b) Alert Resolved** (after you restore normal operation):
```json
{"event": "alert_received", "payload": {"status": "resolved", ...}}
```

---

### 6. Restore Normal Operation

```bash
curl -X POST "http://localhost:18000/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer opsvision-poc-key"
```

Continue generating traffic and confirm in the webhook logs that the alert resolves within 1–2 minutes.

---

## Negative Testing Scenarios

These tests intentionally break the system to verify resilience, graceful degradation, and correct observability behavior. They demonstrate production-minded validation beyond the happy path.

---

### N-1. Service Down — Verify `up` Metric

**Goal:** Confirm Prometheus correctly detects a dead target and does **not** emit false application alerts.

```bash
# Stop the fund-transfer-service
docker stop fund-transfer-service

# Wait 15 seconds, then query Prometheus
curl -s 'http://localhost:19090/api/v1/query?query=up{job="fund-transfer-service"}'
```

**Expected:** `up{job="fund-transfer-service"} = 0`

Check Alertmanager (http://localhost:19093) — there should be **no** `FundTransferHighFailureRate` alert firing, because the service is simply down (not failing requests).

**Restore:**
```bash
docker start fund-transfer-service
```

---

### N-2. Zero Traffic — Verify Empty Series Handling

**Goal:** Confirm Grafana panels gracefully show "No Data" instead of crashing, and `rate()` returns 0 (not NaN or error).

```bash
# Stop the traffic generator (Ctrl+C in the traffic terminal)

# Wait 2 minutes, then query Prometheus
curl -s 'http://localhost:19090/api/v1/query?query=rate(fund_transfer_total[5m])'
```

**Expected:** Empty result or `0` — not an error.

Open Grafana dashboard — panels should show "No Data" gracefully, not crash or display `NaN`.

**Restore:** Restart the `while true` traffic generator.

---

### N-3. Invalid Config Input — Verify Input Validation

**Goal:** Confirm the `/config` endpoint rejects invalid input with proper HTTP 422 and clear error messages.

```bash
# Test failure_rate > 1.0
curl -X POST "http://localhost:18000/config?failure_rate=1.5&latency_max=1.0" \
  -H "Authorization: Bearer opsvision-poc-key"
```

**Expected:**
```json
{"detail": "failure_rate must be between 0.0 and 1.0 (inclusive)"}
```
HTTP Status: **422 Unprocessable Entity**

```bash
# Test latency_max <= 0
curl -X POST "http://localhost:18000/config?failure_rate=0.05&latency_max=-0.5" \
  -H "Authorization: Bearer opsvision-poc-key"
```

**Expected:**
```json
{"detail": "latency_max must be greater than 0.0"}
```
HTTP Status: **422 Unprocessable Entity**

---

### N-4. Region Isolation — Verify Geo-Based Alert

**Goal:** Confirm the region-based alert (`FundTransferRegionFailureSpike`) fires when only one region degrades, even if the global failure rate looks normal.

```bash
# Force all traffic to JKT with 50% failure rate
curl -X POST "http://localhost:18000/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer opsvision-poc-key"

# In the traffic terminal, change the loop to force JKT:
while true; do
  curl -s -X POST "http://localhost:18000/transfer?region=JKT" > /dev/null
  sleep 0.5
done
```

Watch Prometheus query:
```bash
curl -s 'http://localhost:19090/api/v1/query?query=rate(fund_transfer_total{status="failed",region="JKT"}[5m])'
```

**Expected:** Within 2–3 minutes:
1. `FundTransferHighFailureRate` (global) **may not** fire if other regions still healthy
2. `FundTransferRegionFailureSpike` **should** fire because JKT alone has > 30% failure rate

Check Alertmanager — look for the alert with `region="JKT"` label.

**Restore:**
```bash
curl -X POST "http://localhost:18000/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer opsvision-poc-key"
```
Restart normal random traffic: `curl -s -X POST http://localhost:18000/transfer`

---

### N-5. Webhook Receiver Down — Verify Alertmanager Retry & Recovery

**Goal:** Confirm Alertmanager retries delivery while the webhook is down, and the alerting pipeline resumes after the webhook recovers.

```bash
# Ensure traffic is running and an alert has already been delivered
curl -X POST "http://localhost:18000/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer opsvision-poc-key"

# Wait for the alert to fire and initial delivery to succeed (~1-2 min)

# Now stop the webhook-receiver while the alert is still firing
docker stop webhook-receiver

# Keep traffic running for 1–2 minutes
```

**Expected:**
- Alertmanager UI (http://localhost:19093) shows alert as **Firing**
- Check Alertmanager logs: `docker logs alertmanager` — you should see `level=error` retry attempts (`notify retry canceled after N attempts`) and `level=warn` messages about unreachable webhook
- Alertmanager does **not** infinitely queue the same notification; it retries up to a limit and then stops until the alert group changes

Now restore the webhook **before** resolving the alert:
```bash
docker start webhook-receiver
```

**Expected:** The alerting pipeline resumes. Once you restore normal config (lowering failure rate) and the alert resolves, a **resolved** notification (or updated firing state) is delivered to the restarted webhook. Check:
```bash
docker logs -f webhook-receiver
```

You should see a new `alert_received` event arrive after the webhook comes back up — proving the pipeline recovers end-to-end.

> **Note:** Alertmanager retries individual notifications with exponential backoff, but does not maintain a persistent queue across restarts for the exact same alert group. The pipeline recovery is validated by new notifications (resolve/update) being delivered successfully.

**Restore normal operation:**
```bash
curl -X POST "http://localhost:18000/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer opsvision-poc-key"
```

---

### N-6. Slow Traffic — Verify `rate()` Edge Case

**Goal:** Confirm Prometheus `rate()` handles very low traffic gracefully and does not produce misleading spikes.

```bash
# Reduce traffic to 1 request every 10 seconds
while true; do
  curl -s -X POST http://localhost:18000/transfer > /dev/null
  sleep 10
done
```

Query Prometheus after 2 minutes:
```bash
curl -s 'http://localhost:19090/api/v1/query?query=rate(fund_transfer_total[5m])'
```

**Expected:**
- A very small but stable rate (~0.1 req/s)
- No erratic spikes or `NaN` values
- Grafana panels show a flat, low line (not gaps)

This validates that our scrape interval (5s) and `rate()` window (2m–5m) are appropriate for the expected traffic volume.

**Restore:** Restart normal traffic (`sleep 0.5`).

---

## Troubleshooting

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| Alert does **not fire** after 2 min | Traffic generator stopped or too slow | Ensure `while true` loop is running. `rate()` needs ~20 requests/min to produce a non-zero value. |
| Prometheus target shows **DOWN** | Container still starting up | Wait 10–15 seconds and refresh http://localhost:19090/targets |
| Webhook receiver **not receiving** payload | Alertmanager cannot reach webhook | Check `docker logs alertmanager` — confirm it resolved `webhook-receiver:8000` |
| Grafana dashboard **not found** | Provisioning still in progress | Wait 10–15 seconds after container start. Refresh or log out and back in. |
| `POST /config` returns **401/403** | Missing or wrong API key | Include header exactly: `-H "Authorization: Bearer opsvision-poc-key"` |
| `docker-compose up --build` **fails** | Port already in use | Check `lsof -i :18000` or `lsof -i :13000` and kill conflicting processes, or change ports in `.env` — no code changes needed |
| `e2e-test.sh` **fails on webhook delivery** | Webhook was stopped in a prior test run | Reset to clean state: `docker-compose down -v && docker-compose up -d`, then re-run |

---

## Stopping the Stack

When you are finished testing, stop and remove all containers:

```bash
# Stop and remove containers (preserves Grafana & Prometheus data volumes)
docker-compose down

# Stop and remove everything including volumes (clean slate for next run)
docker-compose down -v
```

---

## AI Usage Disclosure

This submission was prepared with the assistance of AI tools (Claude, ChatGPT) for the following purposes:

| Activity | AI Assistance | Human Oversight |
|----------|---------------|-----------------|
| Architecture design & tech stack selection | Brainstorming & justification drafting | Reviewed and validated against production experience |
| Prometheus / Grafana configuration | Generated base YAML/JSON configs | Customised thresholds, labels, and rules |
| FastAPI service code | Scaffolding & metric instrumentation | Reviewed, tested, and adjusted error-rate logic |
| End-to-end test script (`e2e-test.sh`) | Generated test structure and assertions | Iteratively debugged, fixed Prometheus query encoding, adjusted timing, and validated all 16 assertions pass |
| Documentation (README) | Structuring and drafting | Edited for accuracy and tone |
| Diagram generation | Mermaid syntax generation | Validated against conceptual architecture |

All code was reviewed, tested locally, and committed by the candidate. No proprietary or confidential data was shared with AI tools.

---

## Author

**Wiguna Pratama** — Lead Software Engineer / Tech Lead Candidate  
*Assessment for IYKRA — Bank B Ops Vision Initiative*
