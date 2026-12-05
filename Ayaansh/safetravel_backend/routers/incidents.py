"""Account-scoped incident lifecycle and timeline."""
import json
from uuid import uuid4

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy import update
from sqlalchemy.orm import Session

from auth import Access, get_access
from database import get_db
from models import Incident, IncidentEvent
from schemas import IncidentCreate, IncidentEventCreate
from services.incident_ingestion import iso_utc, utc_datetime

router = APIRouter()


def incident_for_account(db: Session, access: Access, incident_id: str) -> Incident:
    incident = db.get(Incident, incident_id)
    if not incident or (not access.demo and incident.session_id != access.uid):
        raise HTTPException(404, "Incident not found")
    return incident


def incident_response(incident: Incident) -> dict:
    position_known = incident.location_source != "UNKNOWN"
    return {
        "id": incident.id, "session_id": incident.session_id,
        "started_at": iso_utc(incident.started_at), "resolved_at": iso_utc(incident.resolved_at),
        "status": incident.status, "risk_level": incident.risk_level,
        "lat": incident.lat if position_known else None,
        "lon": incident.lon if position_known else None,
        "location_source": incident.location_source,
        "location_confidence": incident.location_confidence,
        "blockchain_hash": incident.blockchain_hash,
        "events": [
            {"id": event.id, "incident_id": incident.id, "timestamp": iso_utc(event.timestamp),
             "event_type": event.event_type, "description": event.description,
             "data": json.loads(event.data) if event.data else None}
            for event in sorted(incident.events, key=lambda event: (event.timestamp, event.id))
        ],
    }


@router.post("", status_code=201)
def create_incident(
    payload: IncidentCreate, access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    incident = Incident(
        id=f"INC-{uuid4().hex}", session_id=access.session(payload.session_id),
        started_at=utc_datetime(), status="ACTIVE", risk_level=payload.risk_level,
        lat=payload.lat, lon=payload.lon, location_source=payload.location_source,
        location_confidence=payload.location_confidence, blockchain_hash=payload.blockchain_hash,
    )
    incident.events.append(IncidentEvent(
        timestamp=incident.started_at, event_type=payload.event_type,
        description="User requested SOS." if payload.event_type == "SOS_TRIGGERED"
        else "User opened Safety Assist.",
    ))
    db.add(incident)
    db.commit()
    return incident_response(incident)


@router.post("/{incident_id}/event")
def add_incident_event(
    incident_id: str, payload: IncidentEventCreate,
    access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    incident = incident_for_account(db, access, incident_id)
    if payload.incident_id != incident_id:
        raise HTTPException(422, "Incident ID must match the URL")
    incident.events.append(IncidentEvent(
        timestamp=utc_datetime(), event_type=payload.event_type, description=payload.description,
        data=json.dumps(payload.data) if payload.data else None,
    ))
    db.commit()
    return incident_response(incident)


@router.post("/{incident_id}/resolve")
def resolve_incident(
    incident_id: str, access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    incident = incident_for_account(db, access, incident_id)
    resolved_at = utc_datetime()
    updated = db.execute(
        update(Incident).where(Incident.id == incident_id, Incident.status == "ACTIVE")
        .values(status="RESOLVED", resolved_at=resolved_at).execution_options(synchronize_session=False)
    )
    if updated.rowcount:
        db.add(IncidentEvent(
            incident_id=incident_id, timestamp=resolved_at, event_type="INCIDENT_RESOLVED",
            description="User marked the incident resolved.",
        ))
    db.commit()
    return incident_response(incident)


@router.get("")
def list_incidents(
    session_id: str | None = None, status: str | None = None,
    access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    query = db.query(Incident)
    if session_id is not None or not access.demo:
        query = query.filter(Incident.session_id == access.session(session_id))
    if status:
        query = query.filter(Incident.status == status.upper())
    return [incident_response(row) for row in query.order_by(Incident.started_at.desc()).all()]


@router.get("/{incident_id}")
def get_incident(
    incident_id: str, access: Access = Depends(get_access), db: Session = Depends(get_db),
):
    return incident_response(incident_for_account(db, access, incident_id))
