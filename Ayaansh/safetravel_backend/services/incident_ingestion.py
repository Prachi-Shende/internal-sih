"""Atomic incident ingestion shared by the mobile and legacy sync clients."""
import hashlib
import json
from datetime import datetime, timezone
from uuid import NAMESPACE_URL, uuid5

from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from models import CommunicationEvent, Incident, IncidentEvent, LocationEstimate, RiskAssessment


def utc_datetime(value: datetime | None = None) -> datetime:
    if value is None:
        return datetime.now(timezone.utc)
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def iso_utc(value: datetime | None) -> str | None:
    return utc_datetime(value).isoformat().replace("+00:00", "Z") if value else None


def incident_id_for(session_id: str, event_id: str) -> str:
    identity = json.dumps([session_id, event_id], separators=(",", ":"))
    return f"INC-{uuid5(NAMESPACE_URL, f'safetravel:{identity}').hex}"


def ingest_incident(
    db: Session,
    *,
    session_id: str,
    event_id: str,
    event_type: str,
    recorded_at: datetime,
    location,
    risk_level: str,
    reasons: list[str],
    score: int,
    captured_channel: str = "INTERNET",
    details: dict | None = None,
) -> tuple[Incident, bool]:
    # The database primary key serializes concurrent retries for this account and event.
    incident_id = incident_id_for(session_id, event_id)
    existing = db.get(Incident, incident_id)
    if existing is not None:
        return existing, True

    recorded_at = utc_datetime(recorded_at)
    position = location.model_dump(mode="json", exclude_none=True) if location else None
    audit = {
        "event_id": event_id,
        "timestamp": iso_utc(recorded_at),
        "event_type": event_type,
        "position": position,
        "risk_level": risk_level,
        "captured_channel": captured_channel,
        "details": details,
    }
    digest = hashlib.sha256(json.dumps(audit, sort_keys=True).encode()).hexdigest()
    incident = Incident(
        id=incident_id, session_id=session_id, started_at=recorded_at, status="ACTIVE",
        risk_level=risk_level,
        # Legacy DBs have non-null columns. The UNKNOWN marker serializes as null.
        lat=location.lat if location else 0.0,
        lon=location.lon if location else 0.0,
        location_source=location.source if location else "UNKNOWN",
        location_confidence=location.confidence if location else 0.0,
        blockchain_hash=digest,
    )
    event = IncidentEvent(
        timestamp=recorded_at,
        event_type=event_type,
        description={
            "SOS_TRIGGERED": "User requested SOS. The SafeTravel server recorded the event.",
            "SAFETY_ASSIST_STARTED": "User opened Safety Assist.",
        }.get(event_type, "Offline incident event recorded."),
        data=json.dumps(audit),
    )
    incident.events.append(event)
    incident.communication_events.append(
        CommunicationEvent(
            timestamp=datetime.now(timezone.utc), selected_channel="INTERNET",
            internet=True, sms=False, relay=False,
        )
    )
    db.add(incident)
    if location:
        db.add(LocationEstimate(
            lat=location.lat, lon=location.lon, source=location.source,
            confidence=location.confidence, timestamp=recorded_at, session_id=session_id,
        ))
    db.add(RiskAssessment(
        session_id=session_id, risk_level=risk_level, score=score,
        reasons=json.dumps(reasons), timestamp=recorded_at,
    ))
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        existing = db.get(Incident, incident_id)
        if existing is None:
            raise
        return existing, True
    return incident, False
