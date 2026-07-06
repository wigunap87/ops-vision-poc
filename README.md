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

| Severity | Condition | Action |
|----------|-----------|--------|
| **Warning** | P95 latency > 500 ms for 2 min | Page on-call engineer (low priority) |
| **Critical** | Failure rate > 10% for 1 min | Trigger WhatsApp alert + create incident ticket |
| **Critical** | Failure rate > 25% for 30 s | Escalate to SRE manager + broadcast alert |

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

### Component Breakdown

| Component | Technology | Justification |
|-----------|------------|---------------|
| **Instrumentation** | `prometheus-client` (Python) | Minimal overhead, native histogram support, widely adopted |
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
   - Processes the request (simulated success/failure).
   - Increments Prometheus counters & histograms.
   - Emits structured JSON logs to stdout.
3. **Prometheus** scrapes `/metrics` every 5 s.
4. Prometheus evaluates alert rules every 15 s.
5. When a rule fires (e.g. failure rate > 10%), Prometheus sends the alert to **Alertmanager**.
6. Alertmanager routes the alert to the **Webhook Receiver** via HTTP POST.
7. The receiver logs the payload, simulating:
   - A WhatsApp message sent to the tech-support team.
   - An incident ticket created in the internal system.
8. **Grafana** continuously visualises metrics for SRE dashboards.

### Storage Strategy

| Data Type | Storage | Retention | Use Case |
|-----------|---------|-----------|----------|
| Metrics | Prometheus TSDB | 15 days | Real-time monitoring, SLO tracking |
| Metrics (long-term) | Thanos / Cortex / Mimir | 1+ years | Capacity planning, trend analysis |
| Logs | Loki / Elasticsearch | 90 days – 1 year | Debugging, compliance, audit |
| Traces | Jaeger / Tempo | 7–14 days | Performance optimisation, root-cause analysis |

### Non-Functional Considerations

- **Zero-impact on core banking:** Telemetry is emitted asynchronously (out-of-band). In production, Kafka buffers ensure core apps never wait on observability pipelines.
- **High availability:** Prometheus runs in pairs (HA pair) with Thanos sidecar for deduplication. Alertmanager runs clustered.
- **Security:** Metrics endpoints are internal-only; logs are redacted for PII; TLS for all inter-service communication.

---

## Part C — Proof of Concept (PoC)

This PoC demonstrates a working end-to-end pipeline:

- Simulated **Fund Transfer Service** (FastAPI) with random success/failure.
- **Prometheus** scrapes metrics and evaluates alert rules.
- **Alertmanager** routes firing alerts to a webhook.
- **Webhook Receiver** (FastAPI) logs the alert, simulating WA + ticket creation.
- **Grafana** dashboard pre-loaded with 4 panels: Success Rate, P95 Latency, Error Rate, Transaction Volume.

### Project Structure

```
ops-vision-poc/
├── README.md
├── diagrams/
│   └── architecture.mmd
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

### Start the Stack

```bash
# Clone / navigate to repo
cd ops-vision-poc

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

> **Note:** On first run, Grafana may take 10–15 seconds to initialise provisioning.

---

## End-to-End Testing

### Service URLs

| Service | URL | Notes |
|---------|-----|-------|
| Fund Transfer API | http://localhost:18000/docs | Swagger UI |
| Prometheus | http://localhost:19090 | Targets, query metrics |
| Alertmanager | http://localhost:19093 | Active alerts |
| Grafana | http://localhost:13000 (admin/admin) | Dashboards |
| Webhook Receiver | http://localhost:18001/docs | Mock webhook |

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
fund_transfer_total{error_code="none",status="success"} 0.0
```

Also verify Prometheus is scraping successfully:
```bash
curl -s 'http://localhost:19090/api/v1/query?query=up'
```
Expected: `up{job="fund-transfer-service"} = 1`

---

### 2. Generate Normal Traffic

In a separate terminal:

```bash
while true; do
  curl -s -X POST http://localhost:18000/transfer > /dev/null
  sleep 0.5
done
```

After ~30 seconds, open the Grafana dashboard:
```
http://localhost:13000/d/ops-vision/ops-vision-fund-transfer-dashboard
```

You should see:
- Success rate ~85%
- Error rate fluctuating around 15%
- P95 latency under 1 s

---

### 3. Trigger an Alert (High Failure Rate)

The service is hard-coded to 15% failure. To force an alert, temporarily increase the failure rate by modifying `fund-transfer-service/main.py`:

```python
# Change this line:
is_success = random.random() < 0.85
# To:
is_success = random.random() < 0.50   # 50% failure
```

Then rebuild and restart:

```bash
docker-compose up --build -d fund-transfer-service
```

Generate traffic again. Within **1–2 minutes**, the alert `FundTransferHighFailureRate` will fire.

Watch the Alertmanager UI (http://localhost:19093) — the alert will appear as **Firing** (red).

---

### 4. Verify Alert Delivery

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

### 5. Restore Normal Operation

Revert `fund-transfer-service/main.py` back to:

```python
is_success = random.random() < 0.85
```

Rebuild:

```bash
docker-compose up --build -d fund-transfer-service
```

Continue generating traffic and confirm in the webhook logs that the alert resolves within 1–2 minutes.

---

## AI Usage Disclosure

This submission was prepared with the assistance of AI tools (Claude, ChatGPT) for the following purposes:

| Activity | AI Assistance | Human Oversight |
|----------|---------------|-----------------|
| Architecture design & tech stack selection | Brainstorming & justification drafting | Reviewed and validated against production experience |
| Prometheus / Grafana configuration | Generated base YAML/JSON configs | Customised thresholds, labels, and rules |
| FastAPI service code | Scaffolding & metric instrumentation | Reviewed, tested, and adjusted error-rate logic |
| Documentation (README) | Structuring and drafting | Edited for accuracy and tone |
| Diagram generation | Mermaid syntax generation | Validated against conceptual architecture |

All code was reviewed, tested locally, and committed by the candidate. No proprietary or confidential data was shared with AI tools.

---

## Author

**Wiguna Pratama** — Lead Software Engineer / Tech Lead Candidate  
*Assessment for IYKRA — Bank B Ops Vision Initiative*
