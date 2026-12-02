import os
import uuid
from pathlib import Path

from fastapi import Depends, File, Form, HTTPException, UploadFile
from sqlalchemy.orm import Session

from music.common import MEDIA_ROOT, current_user, make_app, media_path, track_json
from music.db import Track, User, get_db
from music.import_api import register_routes

app = make_app("ingest")
register_routes(app)
ALLOWED = {".mp3", ".wav", ".flac", ".aac", ".m4a", ".ogg", ".opus", ".webm", ".aiff", ".wma"}
MAX_BYTES = int(os.environ.get("MAX_UPLOAD_MB", "0")) * 1024 * 1024


@app.post("/api/upload/tracks", status_code=202)
def upload(file: UploadFile = File(...), title: str = Form(..., min_length=1, max_length=200),
           artist: str = Form("Неизвестный исполнитель", max_length=200),
           bitrate: int = Form(96), user: User = Depends(current_user), db: Session = Depends(get_db)):
    if Path(file.filename or "").suffix.lower() not in ALLOWED:
        raise HTTPException(415, "Выберите аудиофайл: MP3, FLAC, WAV, M4A, Ogg или Opus")
    if bitrate not in (64, 96, 128, 160, 192):
        raise HTTPException(422, "Допустимый битрейт Opus: 64, 96, 128, 160, 192")
    title, artist = title.strip(), artist.strip() or "Неизвестный исполнитель"
    if not title:
        raise HTTPException(422, "Введите название")
    track_id = str(uuid.uuid4())
    target = media_path(track_id, ".source")
    temporary = media_path(track_id, ".upload")
    size = 0
    try:
        MEDIA_ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
        with temporary.open("xb") as output:
            while chunk := file.file.read(1024 * 1024):
                size += len(chunk)
                if MAX_BYTES and size > MAX_BYTES:
                    raise HTTPException(413, "Превышен настроенный администратором лимит")
                output.write(chunk)
        if size == 0:
            raise HTTPException(422, "Файл пуст")
        temporary.replace(target)
        track = Track(id=track_id, owner_id=user.id, title=title, artist=artist,
                      bitrate=bitrate, original_bytes=size, status="queued")
        db.add(track)
        db.commit()
        return track_json(track)
    except HTTPException:
        temporary.unlink(missing_ok=True)
        target.unlink(missing_ok=True)
        raise
    except Exception:
        db.rollback()
        temporary.unlink(missing_ok=True)
        target.unlink(missing_ok=True)
        raise HTTPException(503, "Не удалось сохранить трек. Проверьте диск и базу данных") from None
    finally:
        file.file.close()
