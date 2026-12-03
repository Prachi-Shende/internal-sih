"""Gate private data behind the same Firebase identity used by the app."""
import os
from dataclasses import dataclass

from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

_bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Access:
    uid: str | None
    demo: bool = False

    def session(self, requested: str | None) -> str:
        if self.demo:
            if isinstance(requested, str) and 0 < len(requested) <= 200:
                return requested
            raise HTTPException(422, "A session ID is required in demo mode")
        if self.uid is None or (requested is not None and requested != self.uid):
            raise HTTPException(403, "Session belongs to a different account")
        return self.uid


def get_access(credentials: HTTPAuthorizationCredentials = Depends(_bearer)) -> Access:
    if os.getenv("SAFETRAVEL_DEMO") == "1":
        return Access(uid=None, demo=True)

    project = os.getenv("FIREBASE_PROJECT_ID")
    if not project:
        raise HTTPException(503, "Firebase authentication is not configured")
    if not credentials:
        raise HTTPException(401, "Firebase sign-in required", headers={"WWW-Authenticate": "Bearer"})

    from google.auth import exceptions
    from google.auth.transport.requests import Request
    from google.oauth2 import id_token

    try:
        identity = id_token.verify_firebase_token(credentials.credentials, Request(), audience=project)
        uid = identity.get("sub")
        if (identity.get("iss") != f"https://securetoken.google.com/{project}"
                or not isinstance(uid, str) or not 0 < len(uid) <= 128):
            raise ValueError("Invalid Firebase identity")
    except exceptions.TransportError as exc:
        raise HTTPException(503, "Firebase token verification unavailable") from exc
    except (ValueError, exceptions.GoogleAuthError) as exc:
        raise HTTPException(401, "Invalid Firebase token", headers={"WWW-Authenticate": "Bearer"}) from exc
    return Access(uid=uid)


def dataset_admin(credentials: HTTPAuthorizationCredentials = Depends(_bearer)) -> None:
    import secrets

    if os.getenv("SAFETRAVEL_DEMO") == "1":
        return
    key = os.getenv("SAFETRAVEL_DATASET_ADMIN_TOKEN")
    if not key or not credentials or not secrets.compare_digest(credentials.credentials, key):
        raise HTTPException(403, "Dataset administration requires an administrator token")
