from auth import Access, get_access
from main import app

CAPTURED_AT = "2026-08-22T20:42:00Z"


def mobile_event(event_id, kind="sos"):
    return {
        "eventId": event_id,
        "eventType": kind,
        "timestamp": CAPTURED_AT,
        "internetAvailable": False,
        "metadata": {"session_id": "integration-owner"},
    }


def test_offline_sos_acknowledges_once_and_preserves_unknown_location(client):
    body = {
        **mobile_event("offline-sos"),
        "latitude": None, "longitude": None, "confidence": 0,
    }
    initial = client.post("/api/safety-events", json=body)
    assert initial.status_code == 201
    incident_id = initial.json()["incident_id"]
    retry = client.post("/api/safety-events", json=body)
    assert retry.status_code == 200
    assert retry.json()["incident_id"] == incident_id
    assert retry.json()["duplicate"]
    assert retry.json()["eventId"] == body["eventId"]

    incident = client.get(f"/incident/{incident_id}").json()
    assert incident["lat"] is None and incident["lon"] is None
    assert incident["location_source"] == "UNKNOWN"
    assert incident["location_confidence"] == 0
    assert len(incident["events"]) == 1
    event = incident["events"][0]
    assert event["event_type"] == "SOS_TRIGGERED"
    assert event["timestamp"] == CAPTURED_AT
    assert event["data"]["captured_channel"] == "OFFLINE_QUEUE"

    for _ in range(2):
        assert client.post(f"/incident/{incident_id}/resolve").status_code == 200
    resolved = client.get(f"/incident/{incident_id}").json()
    assert [event["event_type"] for event in resolved["events"]] == [
        "SOS_TRIGGERED", "INCIDENT_RESOLVED",
    ]


def test_safety_assist_receipt_has_distinct_event_type(client):
    response = client.post("/api/safety-events", json=mobile_event("assist", "safetyAlert"))
    assert response.status_code == 201
    result = client.get(f"/incident/{response.json()['incident_id']}").json()
    assert result["events"][0]["event_type"] == "SAFETY_ASSIST_STARTED"


def test_legacy_sync_acknowledges_only_retrievable_incidents(client):
    item = {
        "incident_id": "legacy-test-incident",
        "user_id": "integration-legacy-owner",
        "timestamp": CAPTURED_AT,
        "event_type": "SOS_TRIGGERED",
        "location": {"lat": 19.07, "lon": 72.87, "source": "PDR", "confidence": 0.63},
        "risk_assessment": {"risk": "HIGH", "score": 78, "reasons": ["Demo"]},
        "channel_used": "OFFLINE_QUEUE",
    }
    batch = {"device_id": "legacy-device", "queued_incidents": [item, {**item, "incident_id": "invalid", "timestamp": "bad"}]}
    for _ in range(2):
        response = client.post("/api/v1/sync", json=batch)
        assert response.status_code == 200
        result = response.json()
        assert result["status"] == "PARTIAL"
        assert result["processed_incident_ids"] == [item["incident_id"]]
        incident = client.get(f"/incident/{result['incident_ids'][item['incident_id']]}").json()
        assert incident["session_id"] == item["user_id"]
        assert len(incident["events"]) == 1
        assert incident["events"][0]["timestamp"] == CAPTURED_AT
    assert client.get("/unified-state", params={"session_id": item["user_id"]}).status_code == 200


def test_p4_does_not_acknowledge_a_group_with_an_unsaved_update(client):
    original = {
        "incident_id": "legacy-group-test",
        "user_id": "legacy-group-owner",
        "timestamp": CAPTURED_AT,
        "event_type": "SOS_TRIGGERED",
        "location": {"lat": 19.07, "lon": 72.87, "source": "PDR", "confidence": 0.6},
        "risk_assessment": {"risk": "HIGH", "score": 70},
        "channel_used": "OFFLINE_QUEUE",
    }
    resolved = {**original, "event_type": "INCIDENT_RESOLVED", "timestamp": "2026-08-22T20:43:00Z"}
    body = {"device_id": "legacy-group", "queued_incidents": [original, {**resolved, "timestamp": "bad"}]}
    failed = client.post("/api/v1/sync", json=body).json()
    assert failed["processed_incident_ids"] == []
    assert failed["status"] == "PARTIAL"

    body["queued_incidents"] = [original, resolved]
    for _ in range(2):
        result = client.post("/api/v1/sync", json=body).json()
        assert result["processed_incident_ids"] == [original["incident_id"]]
        stored = client.get("/incident/" + result["incident_ids"][original["incident_id"]]).json()
        assert stored["status"] == "RESOLVED"
        assert [event["event_type"] for event in stored["events"]] == ["SOS_TRIGGERED", "INCIDENT_RESOLVED"]


def test_auth_requires_account_and_isolates_incidents(client, monkeypatch):
    monkeypatch.delenv("SAFETRAVEL_DEMO")
    monkeypatch.setenv("FIREBASE_PROJECT_ID", "example")
    body = mobile_event("private")
    assert client.post("/api/safety-events", json=body).status_code == 401
    app.dependency_overrides[get_access] = lambda: Access(uid="integration-owner")
    receipt = client.post("/api/safety-events", json=body)
    assert receipt.status_code == 201
    incident_path = f"/incident/{receipt.json()['incident_id']}"
    assert client.get(incident_path).status_code == 200

    app.dependency_overrides[get_access] = lambda: Access(uid="other-account")
    assert client.get(incident_path).status_code == 404
    assert client.get("/incident", params={"session_id": "integration-owner"}).status_code == 403
    assert client.get("/incident").json() == []
    assert client.post(incident_path + "/resolve").status_code == 404
    assert client.post("/api/safety-events", json=body).status_code == 403


def test_native_sync_rejects_orphans_and_replays_stable_event(client):
    batch = {
        "session_id": "native-retry", "synced_at": CAPTURED_AT,
        "queued_events": [
            {"type": "location", "event_id": "gps-fix-1", "timestamp": CAPTURED_AT,
             "lat": 19.07, "lon": 72.87, "source": "GPS", "confidence": 0.9},
            {"type": "incident_event", "incident_id": "missing"},
        ],
    }
    assert client.post("/sync", json=batch).json()["processed"] == 1
    retry = client.post("/sync", json=batch).json()
    assert retry["successes"] == [{"index": 0, "type": "location", "status": "duplicate"}]
    assert retry["failed"] == 1


def test_upload_preserves_cells_and_ignores_identical_replay(client):
    reports = [
        {"lat": 19.2862, "lon": 73.0799, "crime_type": "audit-sample", "date": "2026-08-22", "severity": 4},
        {"lat": 18.8021, "lon": 72.7046, "crime_type": "audit-sample", "date": "2026-08-22", "severity": 4},
    ]
    for report in reports:
        response = client.post("/hotspots/upload", json=[report])
        assert response.status_code == 200
        assert response.json()["crimes_added"] == 1

    def lookup(report):
        return client.get("/hotspots", params={
            "lat": report["lat"], "lon": report["lon"], "radius_m": 230,
        }).json()["hotspots"][0]

    first, second = map(lookup, reports)
    assert first["id"] != second["id"]
    assert client.post("/hotspots/upload", json=[reports[1]]).json()["crimes_added"] == 0
    assert lookup(reports[0]) == first
    assert lookup(reports[1]) == second
