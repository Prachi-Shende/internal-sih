"""Accept mobile incident batches and the legacy typed event queue."""
import hashlib
import json
import logging
from datetime import datetime
from typing import Any, Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field, ValidationError
from sqlalchemy import update
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.orm import Session

from auth import Access, get_access
from database import get_db
from models import CommunicationEvent, Incident, IncidentEvent, LocationEstimate as LocationRow, QueueReceipt, RiskAssessment
from schemas import LocationEstimate, OfflineSyncPayload, RiskAssessmentCreate
from services.incident_ingestion import incident_id_for, ingest_incident, iso_utc, utc_datetime

router = APIRouter()
compat_router = APIRouter()
logger = logging.getLogger(__name__)


class LegacyIncident(BaseModel):
    incident_id: str = Field(min_length=1, max_length=128)
    user_id: str
    timestamp: datetime
    event_type: Literal[
        "SOS_TRIGGERED", "SAFETY_ASSIST_STARTED", "RISK_ESCALATED",
        "SAFE_HAVEN_SELECTED", "INCIDENT_RESOLVED",
    ]
    location: LocationEstimate | None = None
    risk_assessment: dict
    safe_haven: dict | None = None
    channel_used: Literal["INTERNET", "SMS", "RELAY", "PEER_RELAY", "OFFLINE_QUEUE"]


class LegacyBatch(BaseModel):
    device_id: str = Field(min_length=1, max_length=200)
    queued_incidents: list[Any] = Field(max_length=100)


def sync_legacy_update(db: Session, session_id: str, event: LegacyIncident, risk: RiskAssessmentCreate) -> str:
    incident_id = incident_id_for(session_id, event.incident_id)
    incident = db.get(Incident, incident_id)
    if not incident:
        raise HTTPException(409, "Queue the initial incident before its updates")

    recorded_at = utc_datetime(event.timestamp)
    event_key = "|".join((incident_id, event.event_type, iso_utc(recorded_at)))
    receipt_id = "p4:" + hashlib.sha256(event_key.encode()).hexdigest()
    key = (session_id, receipt_id)
    if db.get(QueueReceipt, key):
        return incident_id

    should_append = True
    if event.event_type == "INCIDENT_RESOLVED":
        result = db.execute(
            update(Incident).where(Incident.id == incident_id, Incident.status == "ACTIVE")
            .values(status="RESOLVED", resolved_at=recorded_at)
            .execution_options(synchronize_session=False)
        )
        should_append = bool(result.rowcount)
    elif event.event_type == "RISK_ESCALATED":
        incident.risk_level = risk.risk_level
        db.add(RiskAssessment(
            session_id=session_id, risk_level=risk.risk_level, score=risk.score,
            reasons=json.dumps(risk.reasons), timestamp=recorded_at,
        ))
    if should_append:
        db.add(IncidentEvent(
            incident_id=incident_id, timestamp=recorded_at, event_type=event.event_type,
            description="Offline incident update recorded.",
            data=json.dumps({"safe_haven": event.safe_haven}) if event.safe_haven else None,
        ))
    db.add(QueueReceipt(session_id=session_id, event_id=receipt_id))
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        if not db.get(QueueReceipt, key):
            raise
    return incident_id


@compat_router.post("/api/v1/sync")
def sync_incidents(
    payload: LegacyBatch,
    access: Access = Depends(get_access),
    db: Session = Depends(get_db),
):
    processed = []
    failures = []
    failed_ids = set()
    incidents = {}
    for index, entry in enumerate(payload.queued_incidents):
        try:
            event = LegacyIncident.model_validate(entry)
            session_id = access.session(event.user_id or payload.device_id)
            risk = RiskAssessmentCreate(
                session_id=session_id, risk_level=event.risk_assessment.get("risk"),
                score=event.risk_assessment.get("score"), reasons=event.risk_assessment.get("reasons", []),
            )
            if event.event_type in {"SOS_TRIGGERED", "SAFETY_ASSIST_STARTED"}:
                incident, _ = ingest_incident(
                    db, session_id=session_id, event_id=event.incident_id, event_type=event.event_type,
                    recorded_at=event.timestamp, location=event.location, risk_level=risk.risk_level,
                    score=risk.score, reasons=risk.reasons, captured_channel=event.channel_used,
                    details={"safe_haven": event.safe_haven} if event.safe_haven else None,
                )
                incidents[event.incident_id] = incident.id
            else:
                incidents[event.incident_id] = sync_legacy_update(db, session_id, event, risk)
            if event.incident_id not in processed:
                processed.append(event.incident_id)
        except (ValidationError, HTTPException):
            db.rollback()
            failures.append({"index": index, "error": "Invalid incident, session, or event order"})
            if isinstance(entry, dict) and isinstance(entry.get("incident_id"), str):
                failed_ids.add(entry["incident_id"])
        except SQLAlchemyError:
            db.rollback()
            logger.exception("Could not persist incident batch entry")
            failures.append({"index": index, "error": "Could not store incident"})
            if isinstance(entry, dict) and isinstance(entry.get("incident_id"), str):
                failed_ids.add(entry["incident_id"])
    processed = [incident_id for incident_id in processed if incident_id not in failed_ids]
    return {
        "status": "PARTIAL" if failures else "SUCCESS",
        "synced_count": len(processed),
        "server_timestamp": iso_utc(utc_datetime()),
        "processed_incident_ids": processed,
        "incident_ids": {event_id: incidents[event_id] for event_id in processed},
        "failures": failures,
    }


class TimelineUpdate(BaseModel):
    incident_id: str
    event_type: str = "UNKNOWN"
    description: str = "Synced from offline queue"
    data: dict | None = None


class CommunicationUpdate(BaseModel):
    incident_id: str
    internet: bool = False
    sms: bool = False
    relay: bool = False
    selected_channel: Literal["INTERNET", "SMS", "RELAY", "PEER_RELAY", "OFFLINE_QUEUE"] = "OFFLINE_QUEUE"


class QueuedMetadata(BaseModel):
    event_id: str | None = Field(default=None, min_length=1, max_length=128)
    timestamp: datetime | None = None


def queued_record(db: Session, session_id: str, event_type: str, event: dict, timestamp: datetime):
    if event_type == "location":
        p = LocationEstimate.model_validate({"source": "PDR", "confidence": 0.5, **event})
        return LocationRow(lat=p.lat, lon=p.lon, source=p.source, confidence=p.confidence,
                           timestamp=timestamp, session_id=session_id), "saved"

    if event_type == "risk":
        p = RiskAssessmentCreate.model_validate(
            {"risk_level": "MEDIUM", "score": 50, "reasons": [], **event, "session_id": session_id}
        )
        return RiskAssessment(
            session_id=session_id, risk_level=p.risk_level, score=p.score,
            reasons=json.dumps(p.reasons), hotspot_id=p.hotspot_id, timestamp=timestamp,
        ), "saved"

    if event_type == "incident_event":
        p = TimelineUpdate.model_validate(event)
        record = IncidentEvent(
            incident_id=p.incident_id, timestamp=timestamp, event_type=p.event_type,
            description=p.description, data=json.dumps(p.data) if p.data else None,
        )
        status = "appended"
    elif event_type == "communication":
        p = CommunicationUpdate.model_validate(event)
        record = CommunicationEvent(timestamp=timestamp, **p.model_dump())
        status = "saved"
    else:
        raise ValueError(f"Unknown event type: '{event_type}'")

    incident = db.get(Incident, p.incident_id)
    if not incident or incident.session_id != session_id:
        raise ValueError("Incident is unavailable for this session")
    return record, status


@router.post("")
def sync_offline_queue(
    payload: OfflineSyncPayload, access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    session_id = access.session(payload.session_id)
    successes = []
    failures = []
    for index, event in enumerate(payload.queued_events):
        key = None
        try:
            if not isinstance(event, dict):
                raise ValueError("Invalid queued event")
            event_type = str(event.get("type", "")).strip().lower()
            metadata = QueuedMetadata.model_validate(event)
            key = (session_id, metadata.event_id) if metadata.event_id else None
            if key and db.get(QueueReceipt, key):
                successes.append({"index": index, "type": event_type, "status": "duplicate"})
                continue
            record, status = queued_record(db, session_id, event_type, event, utc_datetime(metadata.timestamp))
            db.add(record)
            if key:
                db.add(QueueReceipt(session_id=session_id, event_id=metadata.event_id))
            db.commit()
            successes.append({"index": index, "type": event_type, "status": status})
        except (ValidationError, ValueError) as exc:
            db.rollback()
            failures.append({"index": index, "error": "Invalid event data" if isinstance(exc, ValidationError) else str(exc)})
        except SQLAlchemyError:
            db.rollback()
            if key and db.get(QueueReceipt, key):
                successes.append({"index": index, "type": event_type, "status": "duplicate"})
            else:
                logger.exception("Could not persist queued event")
                failures.append({"index": index, "error": "Could not store event"})
    return {
        "processed": len(successes), "failed": len(failures), "successes": successes,
        "failures": failures, "synced_at": payload.synced_at,
    }
