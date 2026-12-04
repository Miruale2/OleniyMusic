import io
import json
import uuid
import zipfile
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

import pytest
from sqlalchemy import select

from music import importer
from music.common import MEDIA_ROOT
from music.db import ImportJob, Playlist, PlaylistItem, Session, SourceTrack, Track, engine, utcnow
from music.import_api import decrypt, encrypt


def zip_bytes(items):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w") as archive:
        for name, data in items:
            archive.writestr(name, data)
    return output.getvalue()


def test_zip_playlist_background_import_and_repeat_is_idempotent(clients, headers):
    audio = b"ID3" + b"\0" * 500
    response = clients["ingest"].post("/api/upload/zip", headers=headers,
        data={"playlist_name": "Мой архив"}, files={"file": ("music.zip", zip_bytes([
            ("../../outside.mp3", audio), ("folder/second.MP3", audio), ("report.json", b"{}")
        ]))})
    assert response.status_code == 202, response.text
    job_id = response.json()["id"]
    assert importer.claim() == job_id
    with patch("music.importer.mutagen.File", return_value={"title": ["Песня"], "artist": ["Автор"]}):
        importer.process(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "done" and job.imported == 2
        assert len(list(db.scalars(select(Track)))) == 2
        assert len(list(db.scalars(select(PlaylistItem)))) == 2
        assert db.scalar(select(Playlist)).title == "Мой архив"
        assert job.payload_enc == ""
    assert not (MEDIA_ROOT / (job_id+".zip")).exists()
    assert not (MEDIA_ROOT.parent / "outside.mp3").exists()
    playlists = clients["catalog"].get("/api/catalog/playlists", headers=headers).json()["items"]
    assert playlists[0]["count"] == 2
    tracks = clients["catalog"].get(f'/api/catalog/playlists/{playlists[0]["id"]}/tracks', headers=headers)
    assert len(tracks.json()["items"]) == 2


def test_zip_no_mp3_fails_with_no_tracks(clients, headers):
    response = clients["ingest"].post("/api/upload/zip", headers=headers,
        files={"file": ("empty.zip", zip_bytes([("notes.txt", b"hi")]))})
    importer.process(response.json()["id"])
    with Session() as db:
        assert db.get(ImportJob, response.json()["id"]).status == "failed"
        assert list(db.scalars(select(Track))) == []


def test_import_ownership_and_cancellation(clients, headers, account):
    result = clients["ingest"].post("/api/upload/zip", headers=headers,
        files={"file": ("music.zip", zip_bytes([("track.mp3", b"ID3" + b"\0"*100)]))})
    job_id = result.json()["id"]
    other = clients["auth"].post("/api/auth/register", json={
        "email": "outsider@example.com", "password": "password-123", "display_name": "Другой"
    }).json()
    outsider = {"Authorization": "Bearer " + other["token"]}
    assert clients["ingest"].get("/api/upload/imports", headers=outsider).json()["items"] == []
    assert clients["ingest"].post(f"/api/upload/imports/{job_id}/cancel", headers=outsider).status_code == 404
    assert clients["ingest"].post(f"/api/upload/imports/{job_id}/cancel", headers=headers).json()["status"] == "cancelled"
    assert importer.claim() is None


def test_yandex_device_code_does_not_leak_and_token_erased(clients, headers):
    client = Mock()
    client.request_device_code.return_value = NS(device_code="SECRET_DEVICE_CODE", user_code="ABCD-EFGH",
        verification_url="https://ya.ru/device", expires_in=600, interval=5)
    with patch("music.import_api.Client", return_value=client):
        response = clients["ingest"].post("/api/upload/yandex", headers=headers, json={"include_playlists": False})
    assert response.status_code == 202, response.text
    assert response.json()["user_code"] == "ABCD-EFGH"
    assert "SECRET_DEVICE_CODE" not in response.text
    job_id = response.json()["id"]
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert "SECRET_DEVICE_CODE" not in job.payload_enc
        assert decrypt(job.payload_enc)["device_code"] == "SECRET_DEVICE_CODE"
    client.poll_device_token.return_value = NS(access_token="SECRET_YANDEX_TOKEN")
    with patch("music.importer.Client", return_value=client):
        assert importer.claim() == job_id
        importer.process(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "queued"
        assert "SECRET_YANDEX_TOKEN" not in job.payload_enc
    client.init.return_value = client
    client.users_likes_tracks.return_value = NS(tracks=[])
    with patch("music.importer.Client", return_value=client):
        assert importer.claim() == job_id
        importer.process(job_id)
    with Session() as db:
        job = db.get(ImportJob, job_id)
        assert job.status == "done" and job.payload_enc == ""
    assert "SECRET" not in clients["ingest"].get("/api/upload/imports", headers=headers).text


def test_yandex_pending_releases_lease_and_waits(clients, headers):
    client = Mock()
    client.request_device_code.return_value = NS(device_code="secret", user_code="CODE",
        verification_url="https://ya.ru/device", expires_in=600, interval=10)
    with patch("music.import_api.Client", return_value=client):
        result = clients["ingest"].post("/api/upload/yandex", headers=headers, json={})
    client.poll_device_token.return_value = None
    with patch("music.importer.Client", return_value=client):
        importer.process(result.json()["id"])
    with Session() as db:
        job = db.get(ImportJob, result.json()["id"])
        assert job.status == "waiting" and job.lease_until is None
        assert job.next_poll > utcnow()
    assert importer.claim() is None


@pytest.mark.skipif(engine.dialect.name != "mysql", reason="row locks need real MySQL (TEST_DATABASE_URL)")
def test_concurrent_importers_claim_each_job_once(account):
    ids = {str(uuid.uuid4()) for _ in range(20)}
    with Session.begin() as db:
        db.add_all(ImportJob(id=job_id, owner_id=account["user"]["id"], kind="zip") for job_id in ids)
    with ThreadPoolExecutor(8) as pool:
        claimed = [job for job in pool.map(lambda _: importer.claim(), range(40)) if job]
    # A claim may skip a row briefly locked by another claimer; leftovers go to the next poll.
    while job := importer.claim():
        claimed.append(job)
    assert len(claimed) == len(set(claimed)) and set(claimed) == ids
    with Session() as db:
        rows = db.scalars(select(ImportJob).where(ImportJob.id.in_(ids))).all()
        assert all(row.status == "running" and row.attempts == 1 for row in rows)


def test_yandex_migration_deduplicates_tracks_across_collections(clients, headers, account):
    job = ImportJob(id="test-import", owner_id=account["user"]["id"], kind="yandex", status="running",
                    payload_enc=encrypt({"token": "SECRET", "include_playlists": True}))
    with Session.begin() as db:
        db.add(job)
    client = Mock()
    client.init.return_value = client
    ref = NS(id=123, track_id="123:10")
    client.users_likes_tracks.return_value = NS(tracks=[ref])
    client.users_playlists_list.return_value = [NS(kind=42)]
    client.users_playlists.return_value = NS(title="Мой плейлист", tracks=[ref])
    client.tracks.return_value = [NS(id=123, available=True, title="Песня", artists=[NS(name="Автор")], albums=[])]
    def download(track, output, heartbeat=None):
        output.write_bytes(b"ID3" + b"\0"*100)
    with patch("music.importer.Client", return_value=client), patch("music.importer.download_yandex", side_effect=download) as mock:
        importer.process(job.id)
    assert mock.call_count == 1
    with Session() as db:
        assert len(list(db.scalars(select(Track)))) == 1
        assert len(list(db.scalars(select(Playlist)))) == 2
        assert len(list(db.scalars(select(PlaylistItem)))) == 2
        assert db.get(ImportJob, job.id).status == "done"


def test_hitmos_import_removed(clients, headers):
    response = clients["catalog"].post("/api/catalog/providers/hitmos/resolve", headers=headers,
        json={"url": "https://hitmos.me/song/test"})
    assert response.status_code == 404


def test_playlist_cannot_be_read_by_other_user(clients, headers):
    result = clients["catalog"].post("/api/catalog/playlists", headers=headers, json={"title": "Личный"})
    assert result.status_code == 201
    other = clients["auth"].post("/api/auth/register", json={
        "email": "outsider@example.com", "password": "password-123", "display_name": "Другой"
    }).json()
    response = clients["catalog"].get(f'/api/catalog/playlists/{result.json()["id"]}/tracks',
        headers={"Authorization": "Bearer " + other["token"]})
    assert response.status_code == 404
