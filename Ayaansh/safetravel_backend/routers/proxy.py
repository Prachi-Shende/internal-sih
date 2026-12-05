# routers/proxy.py
"""
P2 Geospatial Proxy Router — mounted at /p2

Gives the Flutter app (and P6 dashboard) a single base URL (P5) for all
backend calls. Every route here forwards the request to P2 (Sourish's
microservice at port 8001) and returns its response unchanged.

If P2 is unreachable, these endpoints return a 503 with an informative message
rather than crashing — so the rest of P5's API keeps working.

Endpoints
---------
GET  /p2/health             — P2 liveness check
GET  /p2/hotspots           — All P2 hotspots (optional ?risk= filter)
GET  /p2/hotspots/nearby    — Hotspots within radius of a lat/lon
GET  /p2/safe-locations     — Nearby safe places from Google Places
POST /p2/check-geofence     — Geofence state for a location update
GET  /p2/map-config         — Google Maps API key for P6
"""
import logging
from typing import Optional

from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel

from services.p2_client import p2

logger = logging.getLogger("safetravel.proxy")
router = APIRouter()


# ── Shared helper ──────────────────────────────────────────────────────────────

def _require(result, context: str):
    """Raise 503 if result is None (P2 was unreachable)."""
    if result is None:
        raise HTTPException(
            status_code=503,
            detail=(
                f"P2 Geospatial service is currently unreachable ({context}). "
                "P5's local data is still available at the /hotspots and "
                "/safe-locations endpoints."
            ),
        )
    return result


# ── Pydantic payload for geofence check (mirrors P2's LocationPayload) ────────

class GeofencePayload(BaseModel):
    lat:        float
    lon:        float
    source:     str   = "GPS"
    confidence: float = 1.0


# ── Routes ────────────────────────────────────────────────────────────────────

@router.get("/health", tags=["P2 Proxy"])
async def p2_health():
    """Proxy to P2's /health — used by /status for reachability check."""
    result = await p2.health()
    return result


@router.get("/hotspots", tags=["P2 Proxy"])
async def p2_hotspots(
    risk: Optional[str] = Query(None, description="Filter: LOW, MEDIUM, HIGH"),
):
    """
    Proxy to P2's /hotspots endpoint.
    P6 or the Flutter app can call this instead of hitting P2 directly,
    so only one URL (P5) is needed.
    """
    result = await p2.get_hotspots(risk=risk)
    return result


@router.get("/hotspots/nearby", tags=["P2 Proxy"])
async def p2_hotspots_nearby(
    lat:    float = Query(..., description="User latitude"),
    lon:    float = Query(..., description="User longitude"),
    radius: int   = Query(1000, description="Search radius in metres"),
):
    """
    Proxy to P2's /hotspots/nearby.
    P1's mobile geofence checks can use this via P5's URL.
    """
    result = await p2.get_nearby_hotspots(lat=lat, lon=lon, radius=radius)
    return result


@router.get("/safe-locations", tags=["P2 Proxy"])
async def p2_safe_locations(
    lat:    float = Query(..., description="User latitude"),
    lon:    float = Query(..., description="User longitude"),
    radius: int   = Query(1500, description="Search radius in metres"),
):
    """
    Proxy to P2's /safe-locations (Google Places API backed).
    Richer than P5's static DB — use this when Google Maps key is configured.
    Falls back silently to P5's local DB if P2 is down.
    """
    result = await p2.get_safe_locations(lat=lat, lon=lon, radius=radius)
    if not result:
        logger.info("P2 safe-locations unavailable or empty — caller should use /safe-locations")
    return result


@router.post("/check-geofence", tags=["P2 Proxy"])
async def p2_check_geofence(payload: GeofencePayload):
    """
    Proxy to P2's /check-geofence.
    P1 sends every location update here so P2's geofence engine can decide:
      OUTSIDE / APPROACHING / INSIDE
    Returns 503 if P2 is down — P1 should handle this gracefully.
    """
    result = await p2.check_geofence(
        lat=payload.lat,
        lon=payload.lon,
        source=payload.source,
        confidence=payload.confidence,
    )
    return _require(result, "/check-geofence")


@router.get("/map-config", tags=["P2 Proxy"])
async def p2_map_config():
    """
    Proxy to P2's /map-config — returns the Google Maps API key.
    P6 calls this once on startup instead of hardcoding the key.
    Returns 503 if P2 is down.
    """
    result = await p2.get_map_config()
    return _require(result, "/map-config")
