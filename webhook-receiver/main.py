from fastapi import FastAPI, Request
import logging
import json

app = FastAPI(title="Webhook Receiver", version="1.0.0")

logging.basicConfig(level=logging.INFO, format='%(message)s')
logger = logging.getLogger("webhook-receiver")

@app.post("/webhook")
async def webhook(request: Request):
    payload = await request.json()
    
    # Log the alert payload
    logger.info(json.dumps({
        "event": "alert_received",
        "payload": payload
    }))
    
    # Simulate WhatsApp alert and ticket creation
    alerts = payload.get("alerts", [])
    for alert in alerts:
        status = alert.get("status")
        labels = alert.get("labels", {})
        annotations = alert.get("annotations", {})
        
        if status == "firing":
            logger.info(json.dumps({
                "event": "whatsapp_alert_sent",
                "severity": labels.get("severity", "unknown"),
                "summary": annotations.get("summary", "No summary"),
                "team": labels.get("team", "tech-support")
            }))
            logger.info(json.dumps({
                "event": "ticket_created",
                "alertname": labels.get("alertname", "unknown"),
                "service": labels.get("service", "unknown")
            }))
    
    return {"status": "received", "alerts_processed": len(alerts)}

@app.get("/health")
def health():
    return {"status": "healthy"}
