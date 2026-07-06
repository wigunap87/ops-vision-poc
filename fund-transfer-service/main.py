from fastapi import FastAPI, HTTPException
import random
import time
import json
import logging
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST, REGISTRY
from starlette.responses import Response

app = FastAPI(title="Fund Transfer Service", version="1.0.0")

# Logging setup
logging.basicConfig(level=logging.INFO, format='%(message)s')
logger = logging.getLogger("fund-transfer")

# Prometheus metrics
TRANSFER_TOTAL = Counter(
    "fund_transfer_total",
    "Total fund transfer requests",
    ["status", "error_code"]
)
TRANSFER_LATENCY = Histogram(
    "fund_transfer_latency_seconds",
    "Latency of fund transfer requests",
    buckets=[0.05, 0.1, 0.2, 0.3, 0.5, 0.75, 1.0, 1.5, 2.0, 5.0]
)
ACTIVE_TRANSFERS = Counter(
    "fund_transfer_active_total",
    "Active transfers gauge (increment/decrement logic can be added)"
)

ERROR_CODES = ["INSUFFICIENT_BALANCE", "TIMEOUT", "INVALID_ACCOUNT", "SYSTEM_ERROR"]

@app.get("/health")
def health():
    return {"status": "healthy"}

@app.post("/transfer")
def transfer():
    start = time.time()
    
    # Simulate processing latency
    latency = random.uniform(0.05, 0.8)
    time.sleep(latency)
    
    # Random outcome: 85% success, 15% failure (tuneable for testing)
    is_success = random.random() < 0.85
    
    if is_success:
        status = "success"
        error_code = "none"
        response = {"status": "success", "message": "Transfer completed"}
    else:
        status = "failed"
        error_code = random.choice(ERROR_CODES)
        response = {"status": "failed", "error_code": error_code}
    
    duration = time.time() - start
    TRANSFER_TOTAL.labels(status=status, error_code=error_code).inc()
    TRANSFER_LATENCY.observe(duration)
    
    # Structured JSON log
    log_entry = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "event": "fund_transfer",
        "status": status,
        "error_code": error_code,
        "latency_ms": round(duration * 1000, 2),
        "trace_id": f"trace-{random.randint(100000, 999999)}"
    }
    logger.info(json.dumps(log_entry))
    
    if not is_success:
        raise HTTPException(status_code=400, detail=response)
    
    return response

@app.get("/metrics")
def metrics():
    return Response(content=generate_latest(REGISTRY), media_type=CONTENT_TYPE_LATEST)
