import atexit
import os
import sys
import tempfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

temporary = tempfile.TemporaryDirectory(prefix="oleniy-tests-")
atexit.register(temporary.cleanup)
# Separate variable on purpose: fixtures drop all tables, so a real DATABASE_URL must never leak in.
os.environ["DATABASE_URL"] = os.environ.get("TEST_DATABASE_URL") or "sqlite:///" + str(Path(temporary.name) / "tests.db")
os.environ["MEDIA_ROOT"] = str(Path(temporary.name) / "media")
from cryptography.fernet import Fernet
os.environ["IMPORT_KEY"] = Fernet.generate_key().decode()
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from music import auth, catalog, ingest, stream
from music.common import MEDIA_ROOT
from music.db import Base, engine


@pytest.fixture(autouse=True)
def clean_database():
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    MEDIA_ROOT.mkdir(parents=True, exist_ok=True)
    yield
    for path in MEDIA_ROOT.iterdir():
        path.unlink()


@pytest.fixture
def clients():
    with (TestClient(auth.app) as auth_client, TestClient(catalog.app) as catalog_client,
          TestClient(ingest.app) as ingest_client, TestClient(stream.app) as stream_client):
        yield {"auth": auth_client, "catalog": catalog_client, "ingest": ingest_client, "stream": stream_client}


@pytest.fixture
def account(clients):
    response = clients["auth"].post("/api/auth/register", json={
        "email": "listener@example.com", "password": "music-password-123", "display_name": "Слушатель",
    })
    assert response.status_code == 201, response.text
    return response.json()


@pytest.fixture
def headers(account):
    return {"Authorization": "Bearer " + account["token"]}
