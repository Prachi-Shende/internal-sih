"""Nearby OpenStreetMap places with an explicitly labelled disk cache."""
import json
import logging
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import NamedTemporaryFile

import requests

from core.geofence_engine import haversine

OVERPASS_URL = "https://overpass-api.de/api/interpreter"
CACHE_FILE = Path(__file__).resolve().parent.parent / "data" / "cached_safe_places.json"
logger = logging.getLogger(__name__)


def _matching(places: list[dict], lat: float, lon: float, radius_m: int, limit: int) -> list[dict]:
    candidates = []
    for place in places:
        distance = haversine(lat, lon, place["lat"], place["lon"])
        if distance <= radius_m:
            candidates.append((distance, place["id"], place))
    counts = Counter()
    matches = []
    for distance, _, place in sorted(candidates, key=lambda item: item[:2]):
        kind = place["type"]
        if counts[kind] < limit:
            matches.append({**place, "distance_m": round(distance)})
            counts[kind] += 1
    return matches


def _cached_places() -> list[dict]:
    try:
        cache = json.loads(CACHE_FILE.read_text(encoding="utf-8"))
        checked_at = datetime.fromisoformat(cache["checked_at"])
        if datetime.now(timezone.utc) - checked_at <= timedelta(hours=24):
            return [{**place, "data_source": "cached_openstreetmap"} for place in cache["places"]]
    except (OSError, TypeError, ValueError, KeyError):
        pass
    return []


def _save_cache(places: list[dict]) -> None:
    temp = None
    try:
        CACHE_FILE.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile(mode="w", encoding="utf-8", dir=CACHE_FILE.parent, delete=False) as file:
            temp = Path(file.name)
            json.dump({"checked_at": datetime.now(timezone.utc).isoformat(), "places": places}, file)
        temp.replace(CACHE_FILE)
    except OSError:
        logger.warning("Could not update public places cache")
    finally:
        if temp is not None:
            temp.unlink(missing_ok=True)


def get_nearby_safe_places(lat: float, lon: float, radius_m: int = 1500, max_per_type: int = 5) -> list[dict]:
    query = f"""
    [out:json][timeout:8];
    (
      nwr["amenity"="police"](around:{radius_m},{lat},{lon});
      nwr["amenity"="hospital"](around:{radius_m},{lat},{lon});
      nwr["tourism"="hotel"](around:{radius_m},{lat},{lon});
    );
    out center;
    """
    try:
        response = requests.post(OVERPASS_URL, data={"data": query}, timeout=10)
        response.raise_for_status()
        places = []
        for row in response.json().get("elements", []):
            tags = row.get("tags", {})
            kind = tags.get("amenity") or tags.get("tourism")
            point = row.get("center", row)
            if kind not in {"police", "hospital", "hotel"} or "lat" not in point or "lon" not in point:
                continue
            places.append({
                "id": f"{row['type']}-{row['id']}", "name": tags.get("name", f"Unnamed {kind}"),
                "type": kind, "lat": point["lat"], "lon": point["lon"],
                "latitude": point["lat"], "longitude": point["lon"],
                "open_now": None, "vicinity": "OpenStreetMap",
                "opening_hours": tags.get("opening_hours"), "data_source": "openstreetmap",
            })
        if places:
            _save_cache(places)
        return _matching(places, lat, lon, radius_m, max_per_type)
    except (requests.RequestException, TypeError, ValueError, KeyError):
        logger.info("OpenStreetMap places unavailable")
        return _matching(_cached_places(), lat, lon, radius_m, max_per_type)
