"""Receive a queued mobile SOS and acknowledge it after the database commits."""
from datetime import datetime
from typing import Literal

from fastapi import APIRouter, Depends, Response
from pydantic import BaseModel, Field, model_validator
from sqlalchemy.orm import Session

from auth import Access, get_access
from database import get_db
from schemas import LocationEstimate
from services.incident_ingestion import ingest_incident

router = APIRouter()


class SafetyEventPayload(BaseModel):
    eventId: str = Field(min_length=1, max_length=128)
    eventType: Literal["sos", "safetyAlert"]
    timestamp: datetime
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    positionSource: str | None = None
    confidence: float | None = Field(default=None, ge=0, le=1)
    internetAvailable: bool = False
    metadata: dict | None = None

    @model_validator(mode="after")
    def validate_position(self):
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("Latitude and longitude must be supplied together")
        return self


@router.post("/safety-events", status_code=201)
def receive_safety_event(
    event: SafetyEventPayload,
    response: Response,
    access: Access = Depends(get_access),
    db: Session = Depends(get_db),
):
    session_id = access.session((event.metadata or {}).get("session_id"))
    position = None
    if event.latitude is not None:
        source = (event.positionSource or "UNKNOWN").upper()
        if source == "LASTKNOWN":
            source = "LAST_KNOWN"
        if source not in {"GPS", "PDR", "WIFI", "COMBINED", "LAST_KNOWN", "UNKNOWN"}:
            source = "UNKNOWN"
        position = LocationEstimate(
            lat=event.latitude, lon=event.longitude, source=source,
            confidence=event.confidence if event.confidence is not None else 0,
        )
    is_sos = event.eventType == "sos"
    incident, duplicate = ingest_incident(
        db, session_id=session_id, event_id=event.eventId, recorded_at=event.timestamp,
        event_type="SOS_TRIGGERED" if is_sos else "SAFETY_ASSIST_STARTED",
        location=position, risk_level="CRITICAL" if is_sos else "HIGH",
        score=85 if is_sos else 60,
        reasons=["User requested SOS" if is_sos else "User reported feeling unsafe"],
        captured_channel="INTERNET" if event.internetAvailable else "OFFLINE_QUEUE",
    )
    if duplicate:
        response.status_code = 200
    return {
        "status": "accepted", "eventId": event.eventId, "incident_id": incident.id,
        "duplicate": duplicate, "message": "Recorded by the SafeTravel server",
    }
