# Travara · SafeTravel

Travara is a Smart India Hackathon prototype for travel safety when GPS or network coverage becomes unreliable. It shows how the position was estimated, keeps reported-incident areas and nearby places on the device, and gives each SOS an explicit delivery status.

## What you can demonstrate

| Workflow | Behavior |
| --- | --- |
| Location resilience | GPS anchors pedestrian dead reckoning. The app shows the current source and confidence, and can recover when GPS returns. |
| Safety Assist | On-device risk reasons and ranked nearby places are available from saved safety layers. Opening Safety Assist leaves SOS as a separate user action. |
| Offline SOS | The app stores an SOS in platform-protected storage before attempting a network request. A server receipt must match the event ID before the app marks it recorded. |
| Incident timeline | FastAPI persists the original event time, the position when available, delivery context, and a SHA-256 event digest. Replaying an event returns the same incident. |
| Trusted contact | A traveler can save a contact and open an editable SMS in the phone’s messaging app. The traveler sends the message. |

A server receipt confirms persistence in SafeTravel. Emergency-service dispatch, peer relay, and blockchain anchoring are outside this prototype. Saved safety layers include places and reported-incident areas. Street tiles and walking routes depend on the map provider. The bundled Mumbai data is for demonstrations and is labelled in the app.

## Run the local Android demo

Use Python 3.12 and Flutter 3.44.8. From the repository root, start P5 in one terminal.

```powershell
cd Ayaansh/safetravel_backend
python -m venv .venv
.venv\Scripts\python -m pip install -r requirements.txt
$env:SAFETRAVEL_DEMO = '1'
.venv\Scripts\python -m uvicorn main:app --host 127.0.0.1 --port 8000
```

From the repository root in a second terminal, connect one Android device or emulator.

```powershell
adb reverse tcp:8000 tcp:8000
flutter pub get
flutter run --dart-define=SAFETRAVEL_DEMO=true
```

Let dependency setup finish before building. Windows requires symlink support when the Flutter desktop target is enabled.

With an Android emulator and no reverse tunnel, pass `--dart-define=SAFETRAVEL_API_URL=http://10.0.2.2:8000` to `flutter run`. The backend documentation is at [localhost:8000/docs](http://localhost:8000/docs).

Open **Get Started → Safety → Resilience status**. Choose **Simulate GPS fix**, then **Simulate GPS loss** to see the positioning source change. Choose **Simulate offline**, return to Safety, and open **I Feel Unsafe**. Record an explicit SOS, restart the app, and reopen **Incident timeline** to verify the saved event. Reconnect or tap **Sync now**. The same event should appear as one server incident.

## How the pieces fit

```mermaid
flowchart LR
    Sensors[GPS and motion sensors] --> Position[Position and confidence]
    Position --> Risk[On-device risk and safe-place ranking]
    Layers[P5 safety layers] --> Risk
    Risk --> Assist[Safety Assist]
    SOS[Explicit SOS] --> Queue[Protected device queue]
    Position --> Queue
    Queue --> API[FastAPI event ingestion]
    API --> DB[(SQLite)]
    DB --> Timeline[Incident timeline]
    API --> Queue
```

- `lib/p1` contains Prachi’s positioning and resilience modules. `lib/services` connects the phone’s state to Shipra’s risk and safe-place logic and the Travara screens.
- `Ayaansh/safetravel_backend` is the primary API and database. It accepts the mobile event format and Krish’s legacy batch at `POST /api/v1/sync`.
- `p2_geospatial` contains Sourish’s optional demo and geofence API. P5 proxies it under `/p2`. Travara uses P5’s hotspot and place layers to keep the offline and online views consistent.

## Live configuration

Set `FIREBASE_PROJECT_ID` on P5 and run Flutter without the demo flag. Use `--dart-define=SAFETRAVEL_API_URL=https://your-api-host` for a deployed API. P5 verifies Firebase ID tokens on private routes and scopes data to the token’s user ID. Configure an allowed web origin and a separate dataset administrator token if needed. Use demo mode only on a local development backend with sample data. [Firebase ID token verification](https://firebase.google.com/docs/auth/admin/verify-id-tokens)

## Checks

```text
flutter analyze --no-fatal-infos
flutter test
cd Ayaansh/safetravel_backend
python -m pytest -q
```

The backend suite tests each import and incident flow against a temporary SQLite database. The Flutter tests cover location transitions, queue persistence, and server receipt validation.

GitHub Actions also runs the Dart queue against a local FastAPI demo server. That check reopens the queue after an offline SOS, discards the first server receipt, and verifies that retrying leaves one incident with the original PDR position and timestamp. To run it locally, start the demo backend and set `SAFETRAVEL_TEST_API_URL` to its URL before running `flutter test test/safety_backend_integration_test.dart`.

## Team

Diksha Thongire · Ayaansh Churi · Sourish Phate · Prachi Shende · Krish Shah · Shipra Singh
