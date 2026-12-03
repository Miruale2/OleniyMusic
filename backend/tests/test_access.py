import uuid
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient
from music import access
from music.db import ResourceGrant, RoleAssignment, Session, Track, engine, utcnow


@pytest.fixture
def control():
    with TestClient(access.app) as client:
        yield client


@pytest.fixture
def friend(clients):
    response = clients["auth"].post("/api/auth/register", json={
        "email": "friend@example.com", "password": "some-password-123",
        "display_name": "Friend", "role": "admin",
    })
    assert response.status_code == 201
    return response.json()


def private_track(account):
    track_id = str(uuid.uuid4())
    with Session.begin() as db:
        db.add(Track(id=track_id, owner_id=account["user"]["id"],
                     title="Private", artist="Owner", status="ready"))
    return track_id


def test_access_endpoints_require_auth(control):
    assert control.get("/api/access/me").status_code == 401
    assert control.get("/api/access/audit").status_code == 401


def test_readiness_requires_access_schema(control):
    assert control.get("/health/ready").status_code == 200
    RoleAssignment.__table__.drop(engine)
    assert control.get("/health/ready").status_code == 503


def test_registration_cannot_elevate_roles(control, friend):
    headers = {"Authorization": "Bearer " + friend["token"]}
    result = control.get("/api/access/me", headers=headers)
    assert result.json()["roles"] == ["listener"]
    assert "access.manage" not in result.json()["permissions"]
    assert control.put(f"/api/access/users/{friend['user']['id']}/role",
                       headers=headers, json={"role": "admin"}).status_code == 403


def test_owner_grants_revoke_and_expiration(control, account, headers, friend):
    track_id = private_track(account)
    guest = {"Authorization": "Bearer " + friend["token"]}
    path = f"/api/access/tracks/{track_id}"
    assert control.get(path + "/check", headers=guest).status_code == 404
    assert control.get(path + "/check", headers=headers).status_code == 200
    assert control.post(path + "/grants", headers=guest,
                        json={"user_id": account["user"]["id"]}).status_code == 404
    result = control.post(path + "/grants", headers=headers,
                          json={"user_id": friend["user"]["id"], "expires_in_seconds": 60})
    assert result.status_code == 201
    assert control.get(path + "/check", headers=guest).status_code == 200
    with Session.begin() as db:
        grant = db.get(ResourceGrant, (track_id, friend["user"]["id"], "track.read"))
        grant.expires_at = utcnow() - timedelta(seconds=1)
    assert control.get(path + "/check", headers=guest).status_code == 404
    assert control.post(path + "/grants", headers=headers,
                        json={"user_id": friend["user"]["id"]}).status_code == 201
    assert control.delete(path + f"/grants/{friend['user']['id']}", headers=headers).status_code == 200
    assert control.get(path + "/check", headers=guest).status_code == 404


def test_admin_can_manage_roles_but_not_read_every_private_track(control, account, headers, friend):
    track_id = private_track(account)
    guest = {"Authorization": "Bearer " + friend["token"]}
    with Session.begin() as db:
        db.add(RoleAssignment(user_id=friend["user"]["id"], role="admin"))
    assert control.get(f"/api/access/tracks/{track_id}/check", headers=guest).status_code == 404
    result = control.put(f"/api/access/users/{account['user']['id']}/role",
                         headers=guest, json={"role": "uploader"})
    assert result.status_code == 200
    assert "track.upload" in control.get("/api/access/me", headers=headers).json()["permissions"]
    events = control.get("/api/access/audit", headers=guest)
    assert events.status_code == 200
    assert events.json()["items"][0]["action"] == "role.assign"
    assert control.get("/api/access/audit", headers=headers).status_code == 403
