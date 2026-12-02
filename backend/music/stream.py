import re

from fastapi import Depends, HTTPException, Request
from fastapi.responses import Response, StreamingResponse
from sqlalchemy.orm import Session

from music.common import current_user, make_app, media_path, owned_track
from music.db import User, get_db

app = make_app("stream")


def byte_range(value, size):
    if value is None:
        return 0, size - 1, False
    match = re.fullmatch(r"bytes=(\d*)-(\d*)", value)
    if not match or not any(match.groups()):
        raise ValueError
    first, last = match.groups()
    if first:
        start, end = int(first), min(int(last), size - 1) if last else size - 1
    else:
        if int(last) <= 0:
            raise ValueError
        start, end = max(0, size - int(last)), size - 1
    if start > end or start >= size:
        raise ValueError
    return start, end, True


@app.api_route("/api/stream/{track_id}", methods=["GET", "HEAD"])
def stream(track_id: str, request: Request, user: User = Depends(current_user), db: Session = Depends(get_db)):
    track = owned_track(db, track_id, user.id)
    if track.status != "ready":
        raise HTTPException(409, "Трек ещё обрабатывается")
    path = media_path(track.id, ".opus")
    try:
        handle = path.open("rb")
    except FileNotFoundError:
        raise HTTPException(503, "Аудиофайл временно недоступен") from None
    size = handle.seek(0, 2)
    etag = f'"{track.id}-{size}"'
    range_header = request.headers.get("range")
    if request.headers.get("if-range") not in (None, etag):
        range_header = None
    try:
        start, end, partial = byte_range(range_header, size)
    except ValueError:
        handle.close()
        return Response(status_code=416, headers={"Content-Range": f"bytes */{size}"})
    headers = {"Accept-Ranges": "bytes", "Content-Length": str(end - start + 1),
               "Cache-Control": "private, no-store", "ETag": etag,
               "X-Content-Type-Options": "nosniff"}
    if partial:
        headers["Content-Range"] = f"bytes {start}-{end}/{size}"
    status = 206 if partial else 200
    if request.method == "HEAD":
        handle.close()
        return Response(status_code=status, media_type="audio/ogg", headers=headers)

    def chunks():
        with handle:
            handle.seek(start)
            remaining = end - start + 1
            while remaining:
                chunk = handle.read(min(128 * 1024, remaining))
                if not chunk:
                    break
                remaining -= len(chunk)
                yield chunk

    return StreamingResponse(chunks(), status_code=status, media_type="audio/ogg", headers=headers)
