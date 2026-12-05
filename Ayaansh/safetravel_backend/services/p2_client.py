# services/p2_client.py
"""
P2 Geospatial Intelligence HTTP client.

This module wraps all calls to the P2 microservice (Sourish, port 8001).
Every public function degrades gracefully — if P2 is down or unreachable,
it returns None / an empty list so the rest of P5 can fall back to its own
local hotspot data.

Usage
-----
    from services.p2_client import P2Client
    client = P2Client()          # reads P2_GEOSPATIAL_URL from .env
    hotspots = await client.get_hotspots()
    event    = await client.check_geofence(lat=19.07, lon=72.88)
    places   = await client.get_safe_locations(lat=19.07, lon=72.88)
"""

import logging
import os
from typing import Optional

import httpx
from dotenv import load_dotenv

load_dotenv()

logger = logging.getLogger("safetravel.p2_client")

_BASE_URL = os.getenv("P2_GEOSPATIAL_URL", "http://localhost:8001")
_TIMEOUT  = float(os.getenv("MICROSERVICE_TIMEOUT", "5"))


class P2Client:
    """
    Async HTTP client for the P2 Geospatial Intelligence microservice.

    All methods catch network/timeout errors and return a safe fallback value
    (None or []) so callers never need to handle connectivity exceptions.
    """

    def __init__(self, base_url: str = _BASE_URL, timeout: float = _TIMEOUT):
        self.base_url = base_url.rstrip("/")
        self.timeout  = timeout

    # ── Health check ──────────────────────────────────────────────────────────

    async def health(self) -> dict:
        """
        Ping P2's /health endpoint.
        Returns {"status": "ok", ...} on success or {"status": "unreachable"} on failure.
        """
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.get(f"{self.base_url}/health")
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /health unreachable: %s", exc)
            return {"status": "unreachable", "error": str(exc)}

    # ── Hotspots ──────────────────────────────────────────────────────────────

    async def get_hotspots(self, risk: Optional[str] = None) -> list[dict]:
        """
        Fetch all hotspots from P2.
        Optional `risk` filter: "LOW", "MEDIUM", "HIGH".
        Returns [] if P2 is unreachable.
        """
        params = {}
        if risk:
            params["risk"] = risk.upper()
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.get(f"{self.base_url}/hotspots", params=params)
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /hotspots failed: %s", exc)
            return []

    async def get_nearby_hotspots(
        self,
        lat: float,
        lon: float,
        radius: int = 1000,
    ) -> list[dict]:
        """
        Return hotspots within `radius` metres of (lat, lon) from P2.
        Returns [] if P2 is unreachable.
        """
        params = {"lat": lat, "lon": lon, "radius": radius}
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.get(f"{self.base_url}/hotspots/nearby", params=params)
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /hotspots/nearby failed: %s", exc)
            return []

    # ── Geofence check ────────────────────────────────────────────────────────

    async def check_geofence(
        self,
        lat: float,
        lon: float,
        source: str = "GPS",
        confidence: float = 1.0,
    ) -> Optional[dict]:
        """
        Call P2's /check-geofence with a location payload.

        Returns a GeofenceEvent dict on success:
            {
                "geofence_state":     "OUTSIDE" | "APPROACHING" | "INSIDE",
                "hotspot_id":         str | None,
                "risk":               "HIGH" | "MEDIUM" | None,
                "reported_incidents": int | None,
                "distance_m":         float,
                "location_source":    str,
            }
        Returns None if P2 is unreachable.
        """
        payload = {
            "lat":        lat,
            "lon":        lon,
            "source":     source,
            "confidence": confidence,
        }
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.post(f"{self.base_url}/check-geofence", json=payload)
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /check-geofence failed: %s", exc)
            return None

    # ── Safe locations ────────────────────────────────────────────────────────

    async def get_safe_locations(
        self,
        lat: float,
        lon: float,
        radius: int = 1500,
    ) -> list[dict]:
        """
        Call P2's /safe-locations (Google Places backed) for nearby safe havens.
        Returns [] if P2 is unreachable — P5 will fall back to its own DB.
        """
        params = {"lat": lat, "lon": lon, "radius": radius}
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.get(f"{self.base_url}/safe-locations", params=params)
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /safe-locations failed: %s", exc)
            return []

    # ── Map config ────────────────────────────────────────────────────────────

    async def get_map_config(self) -> Optional[dict]:
        """
        Fetch the Google Maps API key config from P2.
        P6 can call P5 at /p2/map-config instead of knowing P2's URL.
        """
        try:
            async with httpx.AsyncClient(timeout=self.timeout) as client:
                r = await client.get(f"{self.base_url}/map-config")
                r.raise_for_status()
                return r.json()
        except Exception as exc:
            logger.warning("P2 /map-config failed: %s", exc)
            return None


# ── Singleton convenience instance ────────────────────────────────────────────
p2 = P2Client()
