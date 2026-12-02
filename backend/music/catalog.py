import uuid
from fastapi import Depends, Query, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from music.common import current_user, make_app, owned_track, track_json
from music.db import Favorite, Track, User, Playlist, PlaylistItem, get_db

app = make_app("catalog")


@app.get("/api/catalog/tracks")
def tracks(q: str = Query("", max_length=200), favorites: bool = False,
           limit: int = Query(100, ge=1, le=200), offset: int = Query(0, ge=0),
           user: User = Depends(current_user), db: Session = Depends(get_db)):
    filters = [Track.owner_id == user.id]
    if q.strip():
        escaped = q.strip().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        pattern = f"%{escaped}%"
        filters.append(or_(Track.title.ilike(pattern, escape="\\"),
                           Track.artist.ilike(pattern, escape="\\")))
    liked_ids = set(db.scalars(select(Favorite.track_id).where(Favorite.user_id == user.id)))
    if favorites:
        filters.append(Track.id.in_(liked_ids))
    total = db.scalar(select(func.count()).select_from(Track).where(*filters))
    rows = db.scalars(select(Track).where(*filters)
                      .order_by(Track.created_at.desc(), Track.id).offset(offset).limit(limit))
    return {"items": [track_json(track, track.id in liked_ids) for track in rows],
            "total": total, "offset": offset, "limit": limit}


@app.put("/api/catalog/tracks/{track_id}/favorite")
def like(track_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
    owned_track(db, track_id, user.id)
    if db.get(Favorite, (user.id, track_id)) is None:
        db.add(Favorite(user_id=user.id, track_id=track_id))
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
    return {"liked": True}


@app.delete("/api/catalog/tracks/{track_id}/favorite")
def unlike(track_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
    owned_track(db, track_id, user.id)
    db.execute(delete(Favorite).where(Favorite.user_id == user.id, Favorite.track_id == track_id))
    db.commit()
    return {"liked": False}


class PlaylistBody(BaseModel):
    title: str = Field(min_length=1, max_length=200)


@app.get("/api/catalog/playlists")
def playlists(user: User = Depends(current_user), db: Session = Depends(get_db)):
    rows = db.execute(select(Playlist, func.count(PlaylistItem.track_id))
        .outerjoin(PlaylistItem).where(Playlist.owner_id == user.id)
        .group_by(Playlist.id).order_by(Playlist.created_at.desc()))
    return {"items": [{"id": item.id, "title": item.title, "count": count,
                       "source": item.source_key or "upload"} for item, count in rows]}


@app.post("/api/catalog/playlists", status_code=201)
def create_playlist(body: PlaylistBody, user: User = Depends(current_user), db: Session = Depends(get_db)):
    title = body.title.strip()
    if not title:
        raise HTTPException(422, "Введите название")
    item = Playlist(id=str(uuid.uuid4()), owner_id=user.id, title=title)
    db.add(item); db.commit()
    return {"id": item.id, "title": item.title, "count": 0}


@app.get("/api/catalog/playlists/{playlist_id}/tracks")
def playlist_tracks(playlist_id: str, offset: int = Query(0, ge=0), limit: int = Query(200, ge=1, le=200),
                    user: User = Depends(current_user), db: Session = Depends(get_db)):
    playlist = db.get(Playlist, playlist_id)
    if playlist is None or playlist.owner_id != user.id:
        raise HTTPException(404, "Плейлист не найден")
    total = db.scalar(select(func.count()).select_from(PlaylistItem).where(PlaylistItem.playlist_id == playlist_id))
    rows = db.scalars(select(Track).join(PlaylistItem).where(
        PlaylistItem.playlist_id == playlist_id, Track.owner_id == user.id
    ).order_by(PlaylistItem.position, Track.id).offset(offset).limit(limit))
    liked = set(db.scalars(select(Favorite.track_id).where(Favorite.user_id == user.id)))
    return {"items": [track_json(track, track.id in liked) for track in rows], "total": total}
