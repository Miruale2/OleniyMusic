"""Server foundation: explicit RBAC + expiring per-track grants, default deny.

This control-plane scaffold does not make existing catalog/stream routes public.
Those services keep their existing owner checks until shared streaming is wired.
"""
import uuid
from datetime import timedelta
from typing import Literal

from fastapi import Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from music.common import current_user, make_app
from music.db import AccessAudit, ResourceGrant, RoleAssignment, Track, User, get_db, utcnow

app = make_app("access", readiness_checks=(RoleAssignment, ResourceGrant, AccessAudit))
ROLES = {
    "listener": frozenset({"track.read", "track.share"}),
    "uploader": frozenset({"track.read", "track.share", "track.upload"}),
    "admin": frozenset({"track.read", "track.share", "track.upload", "access.manage"}),
}


def roles_for(db, user):
    assigned = set(db.scalars(select(RoleAssignment.role).where(RoleAssignment.user_id == user.id)))
    return {"listener"} | (assigned & ROLES.keys())


def permissions_for(db, user):
    return set().union(*(ROLES[role] for role in roles_for(db, user)))


def require_admin(db, user):
    if "access.manage" not in permissions_for(db, user):
        raise HTTPException(403, "Недостаточно прав")


def require_owner(db, user, track_id):
    track = db.get(Track, track_id)
    if track is None or track.owner_id != user.id:
        # Admin access management does not implicitly grant private audio access.
        raise HTTPException(404, "Трек не найден")
    return track


def can_read(db, user, track_id):
    track = db.get(Track, track_id)
    if track is None:
        return False
    if track.owner_id == user.id:
        return True
    grant = db.get(ResourceGrant, (track_id, user.id, "track.read"))
    return grant is not None and grant.expires_at > utcnow()


def audit(db, user, action, target):
    db.add(AccessAudit(id=str(uuid.uuid4()), actor_id=user.id, action=action, target=target))


@app.get("/api/access/me")
def me(user: User = Depends(current_user), db: Session = Depends(get_db)):
    return {"user_id": user.id, "roles": sorted(roles_for(db, user)),
            "permissions": sorted(permissions_for(db, user))}


class RoleBody(BaseModel):
    role: Literal["listener", "uploader", "admin"]


@app.put("/api/access/users/{user_id}/role")
def assign_role(user_id: str, body: RoleBody, user: User = Depends(current_user),
                db: Session = Depends(get_db)):
    require_admin(db, user)
    if db.get(User, user_id) is None:
        raise HTTPException(404, "Пользователь не найден")
    # Self-demotion is deliberately not exposed; avoids an accidental lockout.
    if user_id == user.id:
        raise HTTPException(409, "Собственную роль меняет другой администратор")
    db.execute(delete(RoleAssignment).where(RoleAssignment.user_id == user_id))
    db.add(RoleAssignment(user_id=user_id, role=body.role))
    audit(db, user, "role.assign", f"{user_id}:{body.role}")
    db.commit()
    return {"user_id": user_id, "role": body.role}


class GrantBody(BaseModel):
    user_id: str = Field(min_length=1, max_length=36)
    expires_in_seconds: int = Field(default=3600, ge=60, le=604800)


@app.post("/api/access/tracks/{track_id}/grants", status_code=201)
def grant(track_id: str, body: GrantBody, user: User = Depends(current_user),
          db: Session = Depends(get_db)):
    require_owner(db, user, track_id)
    if db.get(User, body.user_id) is None:
        raise HTTPException(404, "Пользователь не найден")
    row = db.get(ResourceGrant, (track_id, body.user_id, "track.read"))
    if row is None:
        row = ResourceGrant(track_id=track_id, user_id=body.user_id,
                            permission="track.read", granted_by=user.id)
        db.add(row)
    row.expires_at = utcnow() + timedelta(seconds=body.expires_in_seconds)
    audit(db, user, "grant.read", f"{track_id}:{body.user_id}")
    db.commit()
    return {"track_id": track_id, "user_id": body.user_id,
            "permission": "track.read", "expires_at": row.expires_at.isoformat() + "Z"}


@app.delete("/api/access/tracks/{track_id}/grants/{user_id}")
def revoke(track_id: str, user_id: str, user: User = Depends(current_user),
           db: Session = Depends(get_db)):
    require_owner(db, user, track_id)
    db.execute(delete(ResourceGrant).where(ResourceGrant.track_id == track_id,
                                          ResourceGrant.user_id == user_id))
    audit(db, user, "grant.revoke", f"{track_id}:{user_id}")
    db.commit()
    return {"ok": True}


@app.get("/api/access/tracks/{track_id}/check")
def check(track_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
    if not can_read(db, user, track_id):
        raise HTTPException(404, "Трек не найден")
    return {"track_id": track_id, "permission": "track.read", "allowed": True}


@app.get("/api/access/audit")
def events(limit: int = Query(50, ge=1, le=200), user: User = Depends(current_user),
           db: Session = Depends(get_db)):
    require_admin(db, user)
    rows = db.scalars(select(AccessAudit).order_by(AccessAudit.created_at.desc(), AccessAudit.id)
                      .limit(limit))
    return {"items": [{"id": row.id, "actor_id": row.actor_id, "action": row.action,
                        "target": row.target, "created_at": row.created_at.isoformat() + "Z"}
                       for row in rows]}
