import os
import random
import time
import json
import logging
from typing import Optional
from fastapi import FastAPI, HTTPException, Request, Depends
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST, REGISTRY
from starlette.responses import Response

app = FastAPI(title="Fund Transfer Service", version="1.1.0")

# ───────────────────────────────────────────────────────────
# Environment-based configuration
# ───────────────────────────────────────────────────────────
FAILURE_RATE = float(os.getenv("FAILURE_RATE", "0.05"))
LATENCY_MAX = float(os.getenv("LATENCY_MAX", "0.8"))
CONFIG_API_KEY = os.getenv("CONFIG_API_KEY", "opsvision-poc-key")

# Mutable runtime config (hot-reloadable)
_runtime_config = {
    "failure_rate": FAILURE_RATE,
    "latency_max": LATENCY_MAX,
}

# ───────────────────────────────────────────────────────────
# Logging setup
# ───────────────────────────────────────────────────────────
logging.basicConfig(level=logging.INFO, format='%(message)s')
logger = logging.getLogger("fund-transfer")

# ───────────────────────────────────────────────────────────
# Prometheus metrics — now with region label
# ───────────────────────────────────────────────────────────
TRANSFER_TOTAL = Counter(
    "fund_transfer_total",
    "Total fund transfer requests",
    ["status", "error_code", "region"]
)
TRANSFER_LATENCY = Histogram(
    "fund_transfer_latency_seconds",
    "Latency of fund transfer requests",
    ["region"],
    buckets=[0.05, 0.1, 0.2, 0.3, 0.5, 0.75, 1.0, 1.5, 2.0, 5.0]
)
ACTIVE_TRANSFERS = Counter(
    "fund_transfer_active_total",
    "Active transfers gauge (increment/decrement logic can be added)"
)

ERROR_CODES = ["INSUFFICIENT_BALANCE", "TIMEOUT", "INVALID_ACCOUNT", "SYSTEM_ERROR"]
REGIONS = ["JKT", "SBY", "BDG", "DPS"]

# ───────────────────────────────────────────────────────────
# Simple API-key auth for /config endpoints
# ───────────────────────────────────────────────────────────
async def verify_api_key(request: Request):
    auth_header = request.headers.get("authorization", "")
    if not auth_header.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing or invalid Authorization header")
    token = auth_header.replace("Bearer ", "")
    if token != CONFIG_API_KEY:
        raise HTTPException(status_code=403, detail="Invalid API key")
    return token

@app.get("/health")
def health():
    return {"status": "healthy"}

@app.get("/config")
def get_config():
    return {
        "failure_rate": _runtime_config["failure_rate"],
        "latency_max": _runtime_config["latency_max"],
        "regions": REGIONS,
    }

@app.post("/config")
def update_config(
    failure_rate: float = 0.05,
    latency_max: float = 0.8,
    token: str = Depends(verify_api_key),
):
    if failure_rate < 0.0 or failure_rate > 1.0:
        raise HTTPException(
            status_code=422,
            detail="failure_rate must be between 0.0 and 1.0 (inclusive)"
        )
    if latency_max <= 0.0:
        raise HTTPException(
            status_code=422,
            detail="latency_max must be greater than 0.0"
        )
    _runtime_config["failure_rate"] = failure_rate
    _runtime_config["latency_max"] = latency_max
    logger.info(json.dumps({
        "event": "config_updated",
        "failure_rate": _runtime_config["failure_rate"],
        "latency_max": _runtime_config["latency_max"],
    }))
    return {
        "status": "updated",
        "failure_rate": _runtime_config["failure_rate"],
        "latency_max": _runtime_config["latency_max"],
    }

@app.post("/transfer")
def transfer(region: Optional[str] = None):
    start = time.time()
    # Allow deterministic region selection for testing; default to random
    if region and region in REGIONS:
        region = region
    else:
        region = random.choice(REGIONS)
    
    # Simulate processing latency (tuneable at runtime)
    latency = random.uniform(0.05, _runtime_config["latency_max"])
    time.sleep(latency)
    
    # Random outcome: tuneable at runtime
    is_success = random.random() >= _runtime_config["failure_rate"]
    
    if is_success:
        status = "success"
        error_code = "none"
        response = {"status": "success", "message": "Transfer completed", "region": region}
    else:
        status = "failed"
        error_code = random.choice(ERROR_CODES)
        response = {"status": "failed", "error_code": error_code, "region": region}
    
    duration = time.time() - start
    TRANSFER_TOTAL.labels(status=status, error_code=error_code, region=region).inc()
    TRANSFER_LATENCY.labels(region=region).observe(duration)
    
    # Structured JSON log
    log_entry = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "event": "fund_transfer",
        "status": status,
        "error_code": error_code,
        "latency_ms": round(duration * 1000, 2),
        "trace_id": f"trace-{random.randint(100000, 999999)}",
        "region": region,
    }
    logger.info(json.dumps(log_entry))
    
    if not is_success:
        raise HTTPException(status_code=400, detail=response)
    
    return response

@app.get("/metrics")
def metrics():
    return Response(content=generate_latest(REGISTRY), media_type=CONTENT_TYPE_LATEST)
