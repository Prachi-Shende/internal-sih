from datetime import datetime, timezone
import json

import requests

from core import places_service


def test_offline_without_cache_returns_no_fabricated_places(tmp_path, monkeypatch):
    monkeypatch.setattr(places_service, "CACHE_FILE", tmp_path / "places.json")

    def offline(*_args, **_kwargs):
        raise requests.ConnectionError("simulated offline service")

    monkeypatch.setattr(places_service.requests, "post", offline)
    assert places_service.get_nearby_safe_places(19.07, 72.87) == []


def test_cache_is_filtered_by_requested_coordinates(tmp_path, monkeypatch):
    cache = tmp_path / "places.json"
    monkeypatch.setattr(places_service, "CACHE_FILE", cache)

    def offline(*_args, **_kwargs):
        raise requests.ConnectionError("simulated offline service")

    monkeypatch.setattr(places_service.requests, "post", offline)
    cache.write_text(json.dumps({
        "checked_at": datetime.now(timezone.utc).isoformat(),
        "places": [
            {"id": "near", "type": "hospital", "lat": 19.071, "lon": 72.87, "open_now": None},
            {"id": "far", "type": "hospital", "lat": 19.25, "lon": 73.0, "open_now": None},
        ],
    }), encoding="utf-8")
    result = places_service.get_nearby_safe_places(19.07, 72.87)
    assert [place["id"] for place in result] == ["near"]
    assert result[0]["data_source"] == "cached_openstreetmap"
    assert result[0]["open_now"] is None
