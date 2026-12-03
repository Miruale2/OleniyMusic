import hashlib
import os
from pathlib import Path

from fastapi import Depends, FastAPI, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select, text
from sqlalchemy.orm import Session

from music.db import AuthSession, Track, User, get_db, utcnow

bearer = HTTPBearer(auto_error=False)
MEDIA_ROOT = Path(os.environ.get("MEDIA_ROOT", "./data/media")).resolve()


def make_app(name, *, readiness_checks=()):
    app = FastAPI(title=f"Олений Пенис / {name}", docs_url=None, redoc_url=None, openapi_url=None)

    @app.get("/health/live")
    def live():
        return {"status": "ok", "service": name}

    @app.get("/health/ready")
    def ready(db: Session = Depends(get_db)):
        try:
            db.execute(text("SELECT 1"))
            db.execute(text("SELECT id FROM users LIMIT 1"))
            db.execute(text("SELECT id FROM tracks LIMIT 1"))
            for model in readiness_checks:
                db.execute(select(model).limit(0))
        except Exception:
            raise HTTPException(503, "MySQL недоступен") from None
        return {"status": "ready"}

    return app


def digest_token(token):
    return hashlib.sha256(token.encode()).hexdigest()


def current_user(credentials: HTTPAuthorizationCredentials | None = Depends(bearer),
                 db: Session = Depends(get_db)):
    if credentials is None or len(credentials.credentials) > 512:
        raise HTTPException(401, "Войдите в аккаунт", headers={"WWW-Authenticate": "Bearer"})
    auth = db.get(AuthSession, digest_token(credentials.credentials))
    if auth is None or auth.expires_at <= utcnow():
        raise HTTPException(401, "Сеанс истёк. Войдите ещё раз")
    user = db.get(User, auth.user_id)
    if user is None:
        raise HTTPException(401, "Аккаунт не найден")
    return user


def owned_track(db, track_id, user_id):
    track = db.scalar(select(Track).where(Track.id == track_id, Track.owner_id == user_id))
    if track is None:
        raise HTTPException(404, "Трек не найден")
    return track


def track_json(track, liked=False):
    return {
        "id": track.id, "title": track.title, "artist": track.artist, "album": track.album,
        "status": track.status, "duration_ms": track.duration_ms, "liked": liked,
        "bitrate_kbps": track.bitrate, "codec": "opus",
        "original_bytes": track.original_bytes, "encoded_bytes": track.encoded_bytes,
        "error": track.error, "stream_url": f"/api/stream/{track.id}",
    }


def media_path(track_id, suffix):
    # IDs come from our UUID primary keys, never from an uploaded filename.
    import uuid
    try:
        normalized = str(uuid.UUID(track_id))
    except (ValueError, AttributeError):
        raise HTTPException(404, "Трек не найден") from None
    return MEDIA_ROOT / (normalized + suffix)
