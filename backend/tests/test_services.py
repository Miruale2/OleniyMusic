import hashlib
import io
import json
import math
import shutil
import struct
import subprocess
import uuid
import wave
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta

import pytest
from sqlalchemy import select
from sqlalchemy.dialects import mysql
from sqlalchemy.schema import CreateTable

from music import auth, worker
from music.common import MEDIA_ROOT
from music.db import AuthSession, Base, Session, Track, engine, utcnow


def create_track(account, **values):
    defaults = dict(id=str(uuid.uuid4()), owner_id=account["user"]["id"],
                    title="Северное сияние", artist="Лесная станция", status="ready")
    defaults.update(values)
    with Session.begin() as db:
        row = Track(**defaults)
        db.add(row)
    return row


def test_register_and_token_is_hashed(clients, account, headers):
    assert len(account["token"]) > 32
    with Session() as db:
        stored = db.scalar(select(AuthSession))
        assert stored.digest == hashlib.sha256(account["token"].encode()).hexdigest()
        assert stored.digest != account["token"]
    result = clients["auth"].get("/api/auth/me", headers=headers)
    assert result.status_code == 200
    assert result.json()["display_name"] == "Слушатель"
    assert "password" not in result.text


def test_duplicate_and_invalid_registration(clients, account):
    body = {"email": "LISTENER@example.com", "password": "music-password-123", "display_name": "Другой"}
    assert clients["auth"].post("/api/auth/register", json=body).status_code == 409
    body["email"] = "not-an-email"
    assert clients["auth"].post("/api/auth/register", json=body).status_code == 422
    body.update(email="other@example.com", password="x")
    assert clients["auth"].post("/api/auth/register", json=body).status_code == 422


def test_login_password_verification(clients, account):
    body = {"email": "listener@example.com", "password": "wrong-password"}
    assert clients["auth"].post("/api/auth/login", json=body).status_code == 401
    body["password"] = "music-password-123"
    result = clients["auth"].post("/api/auth/login", json=body)
    assert result.status_code == 200
    assert result.json()["token"] != account["token"]
    assert auth.password_matches("test-password", auth.password_hash("test-password"))
    assert not auth.password_matches("other-password", auth.password_hash("test-password"))
    assert not auth.password_matches("test", "broken")


def test_logout_revokes_token_for_other_services(clients, headers):
    assert clients["auth"].post("/api/auth/logout", headers=headers).status_code == 200
    assert clients["catalog"].get("/api/catalog/tracks", headers=headers).status_code == 401


def test_expired_token(clients, headers):
    with Session.begin() as db:
        session = db.scalar(select(AuthSession))
        session.expires_at = utcnow() - timedelta(seconds=1)
    assert clients["auth"].get("/api/auth/me", headers=headers).status_code == 401


@pytest.mark.parametrize("service,path", [
    ("auth", "/api/auth/me"), ("catalog", "/api/catalog/tracks"),
    ("stream", "/api/stream/" + str(uuid.uuid4())),
])
def test_private_api_requires_auth(clients, service, path):
    assert clients[service].get(path).status_code == 401


def test_catalog_601_tracks_pagination_and_search(clients, account, headers):
    with Session.begin() as db:
        db.add_all(Track(id=str(uuid.uuid4()), owner_id=account["user"]["id"],
                         title=f"Трек {number:04}", artist="Лесная станция", status="ready") for number in range(601))
    ids = set()
    for offset in (0, 200, 400, 600):
        result = clients["catalog"].get(f"/api/catalog/tracks?limit=200&offset={offset}", headers=headers)
        assert result.status_code == 200
        assert result.json()["total"] == 601
        ids.update(track["id"] for track in result.json()["items"])
    assert len(ids) == 601
    result = clients["catalog"].get("/api/catalog/tracks?q=0005", headers=headers)
    assert result.json()["total"] == 1
    assert result.json()["items"][0]["title"] == "Трек 0005"


def test_search_escapes_wildcards(clients, account, headers):
    create_track(account, title="100% music")
    create_track(account, title="normal music")
    result = clients["catalog"].get("/api/catalog/tracks", params={"q": "%"}, headers=headers)
    assert result.json()["total"] == 1
    assert result.json()["items"][0]["title"] == "100% music"


def test_favorite_idempotent(clients, account, headers):
    track = create_track(account)
    url = f"/api/catalog/tracks/{track.id}/favorite"
    for _ in range(2):
        assert clients["catalog"].put(url, headers=headers).json()["liked"] is True
    result = clients["catalog"].get("/api/catalog/tracks?favorites=true", headers=headers)
    assert result.json()["total"] == 1
    assert result.json()["items"][0]["liked"] is True
    for _ in range(2):
        assert clients["catalog"].delete(url, headers=headers).status_code == 200
    assert clients["catalog"].get("/api/catalog/tracks?favorites=true", headers=headers).json()["total"] == 0


def test_private_library_cannot_be_read_by_other_account(clients, account, headers):
    track = create_track(account)
    other = clients["auth"].post("/api/auth/register", json={
        "email": "other@example.com", "password": "another-password", "display_name": "Другой",
    }).json()
    outsider = {"Authorization": "Bearer " + other["token"]}
    assert clients["catalog"].get("/api/catalog/tracks", headers=outsider).json()["total"] == 0
    assert clients["catalog"].put(f"/api/catalog/tracks/{track.id}/favorite", headers=outsider).status_code == 404
    assert clients["stream"].get(f"/api/stream/{track.id}", headers=outsider).status_code == 404


@pytest.mark.parametrize("filename,content,status", [
    ("script.exe", b"test", 415), ("empty.mp3", b"", 422),
])
def test_upload_validation(clients, headers, filename, content, status):
    result = clients["ingest"].post("/api/upload/tracks", headers=headers,
                                    data={"title": "Песня"}, files={"file": (filename, content)})
    assert result.status_code == status
    assert list(MEDIA_ROOT.iterdir()) == []


def test_upload_queued_and_filename_does_not_control_path(clients, headers):
    result = clients["ingest"].post("/api/upload/tracks", headers=headers,
        data={"title": "Моя песня", "artist": "Я", "bitrate": "96"},
        files={"file": ("../../escape.mp3", b"not-valid-audio")})
    assert result.status_code == 202, result.text
    row = result.json()
    assert row["status"] == "queued"
    assert [path.name for path in MEDIA_ROOT.iterdir()] == [row["id"] + ".source"]


@pytest.mark.parametrize("range_header,expected_status,expected_data", [
    (None, 200, b"0123456789"), ("bytes=2-4", 206, b"234"), ("bytes=7-", 206, b"789"),
    ("bytes=-3", 206, b"789"), ("bytes=2-200", 206, b"23456789"),
    ("bytes=30-", 416, b""), ("bytes=4-2", 416, b""), ("bytes=-0", 416, b""),
    ("bytes=0-1,3-4", 416, b""),
])
def test_stream_http_ranges(clients, account, headers, range_header, expected_status, expected_data):
    track = create_track(account)
    (MEDIA_ROOT / (track.id + ".opus")).write_bytes(b"0123456789")
    request_headers = {**headers, **({"Range": range_header} if range_header else {})}
    result = clients["stream"].get("/api/stream/" + track.id, headers=request_headers)
    assert result.status_code == expected_status
    assert result.content == expected_data
    if expected_status != 416:
        assert result.headers["Accept-Ranges"] == "bytes"
        assert result.headers["Content-Type"] == "audio/ogg"


def test_head_and_if_range(clients, account, headers):
    track = create_track(account)
    (MEDIA_ROOT / (track.id + ".opus")).write_bytes(b"0123456789")
    url = "/api/stream/" + track.id
    result = clients["stream"].head(url, headers=headers)
    assert result.status_code == 200 and result.content == b""
    assert result.headers["Content-Length"] == "10"
    result = clients["stream"].get(url, headers={**headers, "Range": "bytes=2-4", "If-Range": '"old"'})
    assert result.status_code == 200 and result.content == b"0123456789"


def test_stream_pending_and_missing_file(clients, account, headers):
    track = create_track(account, status="queued")
    assert clients["stream"].get("/api/stream/" + track.id, headers=headers).status_code == 409
    track = create_track(account)
    assert clients["stream"].get("/api/stream/" + track.id, headers=headers).status_code == 503


def test_worker_recovers_expired_lease(account):
    track = create_track(account, status="processing", attempts=1, lease_until=utcnow()-timedelta(seconds=1))
    assert worker.claim() == (track.id, 96)
    with Session() as db:
        row = db.get(Track, track.id)
        assert row.status == "processing" and row.attempts == 2 and row.lease_until > utcnow()
    assert worker.claim() is None


def test_worker_exhausted_lease_does_not_stay_stuck(account):
    track = create_track(account, status="processing", attempts=3, lease_until=utcnow()-timedelta(seconds=1))
    assert worker.claim() is None
    with Session() as db:
        assert db.get(Track, track.id).status == "failed"


@pytest.mark.skipif(engine.dialect.name != "mysql", reason="row locks need real MySQL (TEST_DATABASE_URL)")
def test_concurrent_workers_claim_each_track_once(account):
    ids = {create_track(account, status="queued").id for _ in range(20)}
    with ThreadPoolExecutor(8) as pool:
        claims = [job for job in pool.map(lambda _: worker.claim(), range(40)) if job]
    # A claim may skip a row briefly locked by another claimer; leftovers go to the next poll.
    while job := worker.claim():
        claims.append(job)
    claimed = [track_id for track_id, _ in claims]
    assert len(claimed) == len(set(claimed)) and set(claimed) == ids
    with Session() as db:
        rows = db.scalars(select(Track).where(Track.id.in_(ids))).all()
        assert all(row.status == "processing" and row.attempts == 1 for row in rows)


def test_mysql_schema_and_queue_lock_compile():
    for table in Base.metadata.sorted_tables:
        ddl = str(CreateTable(table).compile(dialect=mysql.dialect()))
        assert "CREATE TABLE" in ddl
    query = select(Track).with_for_update(skip_locked=True)
    assert "FOR UPDATE SKIP LOCKED" in str(query.compile(dialect=mysql.dialect()))


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="ffmpeg required")
def test_real_upload_transcode_opus_and_stream(clients, headers):
    audio = io.BytesIO()
    with wave.open(audio, "wb") as file:
        file.setnchannels(1); file.setsampwidth(2); file.setframerate(48000)
        file.writeframes(b"".join(struct.pack("<h", round(6000*math.sin(2*math.pi*440*i/48000))) for i in range(96000)))
    response = clients["ingest"].post("/api/upload/tracks", headers=headers,
        data={"title": "Original test tone", "artist": "Test", "bitrate": 96},
        files={"file": ("tone.wav", audio.getvalue(), "audio/wav")})
    assert response.status_code == 202
    track_id = response.json()["id"]
    assert worker.claim() == (track_id, 96)
    worker.transcode(track_id, 96)
    with Session() as db:
        row = db.get(Track, track_id)
        assert row.status == "ready", row.error
        assert 1900 <= row.duration_ms <= 2100
        assert 0 < row.encoded_bytes < row.original_bytes
    opus = MEDIA_ROOT / (track_id + ".opus")
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(opus)],
                           check=True, capture_output=True)
    assert json.loads(probe.stdout)["streams"][0]["codec_name"] == "opus"
    assert not (MEDIA_ROOT / (track_id + ".source")).exists()
    result = clients["stream"].get("/api/stream/" + track_id, headers=headers)
    assert result.status_code == 200
    assert result.content == opus.read_bytes()


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="ffmpeg required")
def test_bad_audio_fails_cleanly(clients, headers):
    response = clients["ingest"].post("/api/upload/tracks", headers=headers,
        data={"title": "Bad audio"}, files={"file": ("wrong.mp3", b"invalid audio")})
    track_id = response.json()["id"]
    worker.transcode(track_id, 96)
    with Session() as db:
        assert db.get(Track, track_id).status == "failed"
    assert not (MEDIA_ROOT / (track_id + ".source")).exists()


def test_health(clients):
    for client in clients.values():
        assert client.get("/health/live").status_code == 200
        assert client.get("/health/ready").status_code == 200
