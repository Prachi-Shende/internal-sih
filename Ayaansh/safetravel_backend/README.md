# SafeTravel API

The FastAPI service stores account-scoped location estimates, risk assessments, incident timelines, and sync receipts. The default database is SQLite. See the [project README](../../README.md) for a local Android walkthrough.

## Contracts

| Method and path | Role |
| --- | --- |
| `GET /status` | Database startup and health |
| `GET /hotspots`, `GET /safe-locations` | Public layers for caching and display |
| `POST /location`, `GET /location/latest` | Numeric coordinates and confidence |
| `POST /risk`, `GET /risk/latest`, `GET /unified-state` | Risk and dashboard state |
| `POST /api/safety-events` | Durable mobile SOS intake |
| `POST /api/v1/sync` | Legacy P4 batch intake with per-entry results |
| `POST /sync` | Legacy typed-event queue with optional client event IDs |
| `GET /incident`, `GET /incident/{id}`, `POST /incident/{id}/resolve` | Account history and resolution |
| `/p2/*` | Optional P2 routes forwarded to the geospatial service |

Mobile intake returns an `eventId` and `incident_id` after committing an SOS. A repeated event ID for the same account returns the first incident. Reported event time is distinct from the time the server received it. An SOS can be recorded without a known position. The location is then returned as null.

The P4 batch returns `processed_incident_ids` for stored or previously accepted entries. Clients can retain entries outside that list and retry them after correcting the reported errors. A native sync event with an `event_id` can also be retried safely.

## Configuration and tests

Copy `.env.example` to `.env` to configure the database and Firebase project. `SAFETRAVEL_DEMO=1` seeds the sample dataset and enables local test sessions without Firebase. Keep that mode bound to loopback. Operator dataset writes require the configured administrator bearer token when demo mode is off.

Run `python -m pytest -q` from this directory. The suite creates a separate database. Generated database files are ignored by Git. Back up any existing running database before updating a deployment.
