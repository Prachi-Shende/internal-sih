"""Run a demo SOS smoke test without touching the workspace database."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from fastapi.testclient import TestClient


def verify() -> None:
    with TemporaryDirectory(prefix="safetravel-demo-") as directory:
        os.environ["DATABASE_URL"] = f"sqlite:///{Path(directory, 'smoke.db').as_posix()}"
        os.environ["SAFETRAVEL_DEMO"] = "1"

        from database import engine
        from main import app

        try:
            with TestClient(app) as client:
                assert client.get("/status").json()["database"] == "connected"
                payload = {
                    "eventId": "demo-offline-sos",
                    "eventType": "sos",
                    "timestamp": "2026-08-22T20:42:00Z",
                    "latitude": 19.07, "longitude": 72.87,
                    "positionSource": "PDR", "confidence": 0.63,
                    "internetAvailable": False,
                    "metadata": {"session_id": "demo-traveler"},
                }
                response = client.post("/api/safety-events", json=payload)
                response.raise_for_status()
                assert response.status_code == 201
                incident_id = response.json()["incident_id"]

                replay = client.post("/api/safety-events", json=payload)
                assert replay.status_code == 200
                assert replay.json()["incident_id"] == incident_id

                saved = client.get(f"/incident/{incident_id}").json()
                assert saved["location_source"] == "PDR"
                assert len(saved["events"]) == 1
                assert saved["events"][0]["timestamp"] == payload["timestamp"]

                resolved = client.post(f"/incident/{incident_id}/resolve")
                resolved.raise_for_status()
                assert resolved.json()["status"] == "RESOLVED"
                print("PASS: offline SOS, replay, original timestamp, timeline, and resolution")
        finally:
            engine.dispose()


if __name__ == "__main__":
    verify()
