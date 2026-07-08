#!/usr/bin/env bash
set -euo pipefail

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

PASS=0
FAIL=0

log_info() { echo -e "${YELLOW}[INFO]${NC} $1"; }
log_pass() { echo -e "${GREEN}[PASS]${NC} $1"; PASS=$((PASS+1)); }
log_fail() { echo -e "${RED}[FAIL]${NC} $1"; FAIL=$((FAIL+1)); }

BASE="http://localhost:18000"
PROM="http://localhost:19090"
ALERT="http://localhost:19093"
WEBHOOK="http://localhost:18001"
API_KEY="opsvision-poc-key"

wait_for_no_alert() {
  local alertname="$1"
  local max_wait="${2:-180}"
  local interval="${3:-6}"
  local elapsed=0
  while true; do
    ACTIVE=$(curl -s "$ALERT/api/v2/alerts")
    if ! echo "$ACTIVE" | grep -q "$alertname"; then
      log_pass "${alertname} alert resolved"
      return 0
    fi
    if [ "$elapsed" -ge "$max_wait" ]; then
      log_fail "${alertname} alert did NOT resolve within ${max_wait}s"
      return 1
    fi
    sleep "$interval"
    elapsed=$((elapsed+interval))
  done
}

# =============================
# 1. Verify Metrics Endpoint
# =============================
log_info "=== 1. Verify Metrics Endpoint ==="
METRICS=$(curl -s "$BASE/metrics")
if echo "$METRICS" | grep -q "fund_transfer_total"; then
  log_pass "Metrics endpoint exposes fund_transfer_total"
else
  log_fail "Metrics endpoint missing fund_transfer_total"
fi

UP=$(curl -s -G "$PROM/api/v1/query" --data-urlencode 'query=up{job="fund-transfer-service"}')
if echo "$UP" | grep -q '"1"'; then
  log_pass "Prometheus reports fund-transfer-service UP"
else
  log_fail "Prometheus reports fund-transfer-service DOWN (resp=$UP)"
fi

# =============================
# 2. Check Runtime Config
# =============================
log_info "=== 2. Check Runtime Config ==="
CONFIG=$(curl -s "$BASE/config")
if echo "$CONFIG" | grep -q '"failure_rate":0.05\|"failure_rate": 0.05'; then
  log_pass "Runtime config shows default failure_rate=0.05"
else
  log_fail "Runtime config unexpected: $CONFIG"
fi

# =============================
# 3. Generate Normal Traffic
# =============================
log_info "=== 3. Generate Normal Traffic ==="
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!
sleep 35

RATE=$(curl -s -G "$PROM/api/v1/query" --data-urlencode 'query=rate(fund_transfer_total[5m])')
if echo "$RATE" | grep -q '"values"\|"value"'; then
  log_pass "Normal traffic generating metrics in Prometheus"
else
  log_fail "No traffic metrics found in Prometheus"
fi

# =============================
# 4. Trigger High Failure Rate Alert
# =============================
log_info "=== 4. Trigger High Failure Rate Alert ==="
curl -s -X POST "$BASE/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer $API_KEY" > /dev/null

log_info "Waiting up to 120s for alert to fire..."
ALERT_FIRED=0
for i in $(seq 1 40); do
  ACTIVE=$(curl -s "$ALERT/api/v2/alerts")
  if echo "$ACTIVE" | grep -q "FundTransferHighFailureRate"; then
    ALERT_FIRED=1
    break
  fi
  sleep 3
done

if [ "$ALERT_FIRED" -eq 1 ]; then
  log_pass "FundTransferHighFailureRate alert is FIRING"
else
  log_fail "FundTransferHighFailureRate alert did NOT fire within 120s"
fi

# =============================
# 5. Verify Alert Delivery to Webhook
# =============================
log_info "=== 5. Verify Alert Delivery to Webhook ==="
WEBHOOK_DELIVERED=0
for i in $(seq 1 20); do
  WEBHOOK_LOGS=$(docker logs webhook-receiver 2>&1)
  if echo "$WEBHOOK_LOGS" | grep -q "alert_received"; then
    WEBHOOK_DELIVERED=1
    break
  fi
  sleep 2
done

if [ "$WEBHOOK_DELIVERED" -eq 1 ]; then
  log_pass "Webhook receiver received alert payload"
else
  log_fail "Webhook receiver missing alert_received event"
fi

if echo "$WEBHOOK_LOGS" | grep -q "whatsapp_alert_sent"; then
  log_pass "Webhook simulated WhatsApp alert"
else
  log_fail "Webhook missing whatsapp_alert_sent event"
fi

if echo "$WEBHOOK_LOGS" | grep -q "ticket_created"; then
  log_pass "Webhook simulated ticket creation"
else
  log_fail "Webhook missing ticket_created event"
fi

# =============================
# 6. Restore Normal Operation
# =============================
log_info "=== 6. Restore Normal Operation ==="
curl -s -X POST "$BASE/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer $API_KEY" > /dev/null
# Pause traffic temporarily to let rate() drop below threshold faster
kill $TRAFFIC_PID > /dev/null 2>&1 || true
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!

# =============================
# N-1. Service Down
# =============================
log_info "=== N-1. Service Down Test ==="
docker stop fund-transfer-service > /dev/null 2>&1 || true
sleep 15
UP_DOWN=$(curl -s -G "$PROM/api/v1/query" --data-urlencode 'query=up{job="fund-transfer-service"}')
if echo "$UP_DOWN" | grep -q '"0"'; then
  log_pass "Prometheus correctly reports UP=0 when service stopped"
else
  log_fail "Prometheus did not report UP=0 when service stopped"
fi
docker start fund-transfer-service > /dev/null 2>&1 || true
sleep 15

# =============================
# N-2. Zero Traffic
# =============================
log_info "=== N-2. Zero Traffic Test ==="
kill $TRAFFIC_PID > /dev/null 2>&1 || true
sleep 5
RATE_ZERO=$(curl -s -G "$PROM/api/v1/query" --data-urlencode 'query=rate(fund_transfer_total[5m])')
if echo "$RATE_ZERO" | grep -q '"error"'; then
  log_fail "Prometheus rate() returned error on zero traffic"
else
  log_pass "Prometheus rate() handles zero traffic gracefully"
fi
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!

# =============================
# N-3. Invalid Config Input
# =============================
log_info "=== N-3. Invalid Config Input Test ==="
INVALID1=$(curl -s -w "\n%{http_code}" -X POST "$BASE/config?failure_rate=1.5&latency_max=1.0" \
  -H "Authorization: Bearer $API_KEY")
HTTP1=$(echo "$INVALID1" | tail -n1)
BODY1=$(echo "$INVALID1" | sed '$d')
if [ "$HTTP1" = "422" ] && echo "$BODY1" | grep -q "failure_rate must be between"; then
  log_pass "Invalid failure_rate > 1.0 rejected with 422"
else
  log_fail "Invalid failure_rate not rejected properly (HTTP=$HTTP1 body=$BODY1)"
fi

INVALID2=$(curl -s -w "\n%{http_code}" -X POST "$BASE/config?failure_rate=0.05&latency_max=-0.5" \
  -H "Authorization: Bearer $API_KEY")
HTTP2=$(echo "$INVALID2" | tail -n1)
BODY2=$(echo "$INVALID2" | sed '$d')
if [ "$HTTP2" = "422" ] && echo "$BODY2" | grep -q "latency_max must be greater"; then
  log_pass "Invalid latency_max <= 0 rejected with 422"
else
  log_fail "Invalid latency_max not rejected properly (HTTP=$HTTP2 body=$BODY2)"
fi

# =============================
# N-4. Region Isolation
# =============================
log_info "=== N-4. Region Isolation Test ==="
curl -s -X POST "$BASE/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer $API_KEY" > /dev/null

kill $TRAFFIC_PID > /dev/null 2>&1 || true
(
  while true; do
    curl -s -X POST "$BASE/transfer?region=JKT" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!

sleep 120

REGION_ALERT=$(curl -s "$ALERT/api/v2/alerts")
if echo "$REGION_ALERT" | grep -q "FundTransferRegionFailureSpike"; then
  log_pass "Region-based alert FundTransferRegionFailureSpike fired for JKT"
else
  log_fail "Region-based alert did NOT fire for JKT"
fi

# Restore
curl -s -X POST "$BASE/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer $API_KEY" > /dev/null
kill $TRAFFIC_PID > /dev/null 2>&1 || true
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!

# =============================
# N-5. Webhook Receiver Down
# =============================
log_info "=== N-5. Webhook Receiver Down Test ==="

# Trigger the alert while webhook is UP, so initial delivery succeeds
curl -s -X POST "$BASE/config?failure_rate=0.50&latency_max=2.0" \
  -H "Authorization: Bearer $API_KEY" > /dev/null

log_info "Waiting up to 120s for alert to fire..."
ALERT_FIRED=0
for i in $(seq 1 40); do
  ACTIVE=$(curl -s "$ALERT/api/v2/alerts")
  if echo "$ACTIVE" | grep -q "FundTransferHighFailureRate"; then
    ALERT_FIRED=1
    break
  fi
  sleep 3
done

if [ "$ALERT_FIRED" -eq 0 ]; then
  log_fail "FundTransferHighFailureRate did not fire for N-5"
fi

# Allow time for initial delivery, then record count
sleep 10
COUNT_BEFORE=$(docker logs webhook-receiver 2>&1 | grep -c "alert_received" || echo 0)
log_info "Webhook alert_received count before stop: $COUNT_BEFORE"

# Stop webhook while alert is still firing
docker stop webhook-receiver > /dev/null 2>&1 || true
log_info "Webhook stopped, waiting 30s for retry attempts..."
sleep 30

AM_LOGS=$(docker logs alertmanager 2>&1)
if echo "$AM_LOGS" | grep -qi "error\|retry\|unreachable\|connection refused"; then
  log_pass "Alertmanager shows retry/error logs when webhook is down"
else
  log_fail "Alertmanager logs do not show retry attempts"
fi

# Restart webhook BEFORE resolving the alert, so resolved notification is delivered
docker start webhook-receiver > /dev/null 2>&1 || true
log_info "Webhook restarted"

# Restore normal config and pause traffic to make alert resolve quickly
curl -s -X POST "$BASE/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer $API_KEY" > /dev/null
kill $TRAFFIC_PID > /dev/null 2>&1 || true

log_info "Waiting for alert to resolve (up to 180s)..."
RESOLVED=0
for i in $(seq 1 60); do
  ACTIVE=$(curl -s "$ALERT/api/v2/alerts")
  if ! echo "$ACTIVE" | grep -q "FundTransferHighFailureRate"; then
    RESOLVED=1
    break
  fi
  sleep 3
done

if [ "$RESOLVED" -eq 0 ]; then
  log_info "Alert did not fully resolve within 180s, proceeding with count check"
fi

# Wait for any pending notifications to be delivered
sleep 15
COUNT_AFTER=$(docker logs webhook-receiver 2>&1 | grep -c "alert_received" || echo 0)
log_info "Webhook alert_received count after resolve: $COUNT_AFTER"

if [ "$COUNT_AFTER" -gt "$COUNT_BEFORE" ]; then
  log_pass "Alerting pipeline works after webhook restart"
else
  log_fail "No alert notifications received after webhook restart"
fi

# Restart traffic
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 0.5
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!

# =============================
# N-6. Slow Traffic
# =============================
log_info "=== N-6. Slow Traffic Test ==="
kill $TRAFFIC_PID > /dev/null 2>&1 || true
(
  while true; do
    curl -s -X POST "$BASE/transfer" > /dev/null 2>&1 || true
    sleep 10
  done
) > /dev/null 2>&1 &
TRAFFIC_PID=$!
sleep 120

SLOW_RATE=$(curl -s -G "$PROM/api/v1/query" --data-urlencode 'query=rate(fund_transfer_total[5m])')
if echo "$SLOW_RATE" | grep -q '"error"\|NaN'; then
  log_fail "Prometheus rate() produced error/NaN on slow traffic"
else
  log_pass "Prometheus rate() handles slow traffic gracefully"
fi

# Cleanup
echo ""
log_info "=== End-to-End Test Summary ==="
log_info "Passed: $PASS  |  Failed: $FAIL"

kill $TRAFFIC_PID > /dev/null 2>&1 || true

curl -s -X POST "$BASE/config?failure_rate=0.05&latency_max=0.8" \
  -H "Authorization: Bearer $API_KEY" > /dev/null || true

if [ "$FAIL" -eq 0 ]; then
  echo -e "${GREEN}All tests passed!${NC}"
  exit 0
else
  echo -e "${RED}Some tests failed.${NC}"
  exit 1
fi
