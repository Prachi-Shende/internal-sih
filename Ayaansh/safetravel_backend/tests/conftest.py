"""Exercise the real app lifespan and database against an isolated SQLite file."""
import os
import tempfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

_test_directory = tempfile.TemporaryDirectory(prefix="safetravel-pytest-")
os.environ["DATABASE_URL"] = f"sqlite:///{Path(_test_directory.name, 'app.db').as_posix()}"
os.environ["SAFETRAVEL_DEMO"] = "1"

from database import engine
from main import app


@pytest.fixture(scope="session", autouse=True)
def release_database():
    yield
    engine.dispose()
    _test_directory.cleanup()


@pytest.fixture
def client():
    with TestClient(app) as connection:
        yield connection
    app.dependency_overrides.clear()
