"""Ingest crime reports and refresh hotspots in one transaction."""
from collections.abc import Iterable

from sqlalchemy.orm import Session

from models import CrimeIncident, Hotspot
from pipeline.crime_cleaner import clean, filter_to_region
from pipeline.crime_ingestion import load_from_csv, load_from_json
from pipeline.hotspot_engine import generate_hotspots
from services.incident_ingestion import iso_utc


def _fingerprint(record: dict) -> tuple:
    return (
        record["lat"], record["lon"], record["crime_type"],
        iso_utc(record["date"]), record["severity"], record["source"],
    )


def _records(rows: Iterable[CrimeIncident]) -> list[dict]:
    return [
        {"lat": row.lat, "lon": row.lon, "crime_type": row.crime_type,
         "date": row.date, "severity": row.severity, "source": row.source}
        for row in rows
    ]


def run_full_pipeline(source: str | list[dict], db_session: Session) -> dict:
    if isinstance(source, str):
        if source.endswith(".csv"):
            source = load_from_csv(source)
        elif source.endswith(".json"):
            source = load_from_json(source)
        else:
            raise ValueError("Crime data must be CSV or JSON")
    if not isinstance(source, list):
        raise TypeError("Crime data must be a list of records")

    cleaned = filter_to_region(clean(source))
    if not cleaned:
        return {"crimes_processed": 0, "hotspots_generated": 0, "high_risk_count": 0}

    # Serialize read/modify/write ingestion to keep an overlapping or retried import consistent.
    if db_session.bind.dialect.name == "sqlite":
        from sqlalchemy import text
        db_session.execute(text("BEGIN IMMEDIATE"))
    elif db_session.bind.dialect.name == "postgresql":
        from sqlalchemy import text
        db_session.execute(text("LOCK TABLE crime_incidents IN SHARE ROW EXCLUSIVE MODE"))

    try:
        all_records = _records(db_session.query(CrimeIncident).all())
        fingerprints = {_fingerprint(record) for record in all_records}
        added = 0
        for record in cleaned:
            fingerprint = _fingerprint(record)
            if fingerprint in fingerprints:
                continue
            fingerprints.add(fingerprint)
            all_records.append(record)
            db_session.add(CrimeIncident(**record))
            added += 1

        hotspots = generate_hotspots(all_records)
        existing_cells = {
            (row.center_lat, row.center_lon): row for row in db_session.query(Hotspot).all()
        }
        for values in hotspots:
            cell = values["center_lat"], values["center_lon"]
            existing = existing_cells.get(cell)
            if existing:
                for field in ("radius_m", "risk_level", "reported_incidents", "recent_incidents", "hotspot_score"):
                    setattr(existing, field, values[field])
            else:
                db_session.add(Hotspot(**values))
        db_session.commit()
    except Exception:
        db_session.rollback()
        raise

    return {
        "crimes_processed": len(cleaned), "crimes_added": added,
        "hotspots_generated": len(hotspots),
        "high_risk_count": sum(row["risk_level"] == "HIGH" for row in hotspots),
    }
