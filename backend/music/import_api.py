import json
import os
import uuid
from datetime import timedelta
from pathlib import Path
from urllib.parse import urlsplit

from cryptography.fernet import Fernet
from fastapi import Depends, File, Form, HTTPException, UploadFile
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.orm import Session
from yandex_music import Client
from yandex_music.utils.request import Request

from music.common import MEDIA_ROOT, current_user
from music.db import ImportJob, User, get_db, utcnow


def cipher():
    key = os.environ.get("IMPORT_KEY")
    if not key:
        raise HTTPException(503, "Импорт Яндекса не настроен: запустите configure.py и обновите Secret")
    return Fernet(key.encode())


def encrypt(payload):
    return cipher().encrypt(json.dumps(payload).encode()).decode()


def decrypt(value):
    return json.loads(cipher().decrypt(value.encode()))


def job_json(job):
    return {key: getattr(job, key) for key in (
        "id", "kind", "status", "user_code", "verification_url", "total", "processed",
        "imported", "skipped", "message"
    )} | {"report": json.loads(job.report)}


class YandexOptions(BaseModel):
    include_playlists: bool = True


def register_routes(app):
    @app.get("/api/upload/imports")
    def jobs(user: User = Depends(current_user), db: Session = Depends(get_db)):
        rows = db.scalars(select(ImportJob).where(ImportJob.owner_id == user.id)
                          .order_by(ImportJob.created_at.desc()).limit(30))
        return {"items": [job_json(job) for job in rows]}

    @app.post("/api/upload/imports/{job_id}/cancel")
    def cancel(job_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
        job = db.get(ImportJob, job_id)
        if job is None or job.owner_id != user.id:
            raise HTTPException(404, "Импорт не найден")
        if job.status in ("waiting", "queued", "running"):
            leased = job.lease_until is not None and job.lease_until > utcnow()
            job.status, job.payload_enc = "cancelled", ""
            db.commit()
            if job.kind == "zip" and not leased:
                (MEDIA_ROOT / (job.id + ".zip")).unlink(missing_ok=True)
        return job_json(job)

    @app.post("/api/upload/yandex", status_code=202)
    def yandex(options: YandexOptions, user: User = Depends(current_user), db: Session = Depends(get_db)):
        # Refuse before requesting OAuth if encryption has not been configured.
        cipher()
        if db.scalar(select(ImportJob.id).where(
            ImportJob.owner_id == user.id, ImportJob.kind == "yandex",
            ImportJob.status.in_(["waiting", "queued", "running"])
        )):
            raise HTTPException(409, "Импорт Яндекса уже запущен")
        try:
            code = Client(request=Request(timeout=25)).request_device_code(device_name="Олений Пенис")
        except Exception:
            raise HTTPException(503, "Яндекс недоступен. Попробуйте позже") from None
        parsed = urlsplit(code.verification_url)
        if parsed.scheme != "https" or parsed.hostname not in {
            "ya.ru", "oauth.yandex.ru", "oauth.yandex.com", "passport.yandex.ru", "passport.yandex.com"
        }:
            raise HTTPException(503, "Яндекс вернул неподдерживаемый адрес подтверждения")
        job = ImportJob(id=str(uuid.uuid4()), owner_id=user.id, kind="yandex", status="waiting",
                        user_code=code.user_code, verification_url=code.verification_url,
                        expires_at=utcnow() + timedelta(seconds=code.expires_in), next_poll=utcnow(),
                        payload_enc=encrypt({"device_code": code.device_code,
                            "interval": max(5, code.interval), "include_playlists": options.include_playlists}))
        db.add(job); db.commit()
        return job_json(job)

    @app.post("/api/upload/zip", status_code=202)
    def archive(file: UploadFile = File(...), playlist_name: str = Form("", max_length=200),
                user: User = Depends(current_user), db: Session = Depends(get_db)):
        if not (file.filename or "").lower().endswith(".zip"):
            raise HTTPException(415, "Выберите ZIP с MP3")
        job_id = str(uuid.uuid4())
        destination = MEDIA_ROOT / (job_id + ".zip")
        temporary = destination.with_suffix(".upload")
        try:
            MEDIA_ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
            with temporary.open("xb") as output:
                while chunk := file.file.read(1024 * 1024):
                    output.write(chunk)
            temporary.replace(destination)
            job = ImportJob(id=job_id, owner_id=user.id, kind="zip", status="queued",
                            payload_enc=json.dumps({"name": playlist_name.strip() or
                                Path(file.filename).stem[:200]}))
            db.add(job); db.commit()
            return job_json(job)
        except Exception:
            db.rollback()
            temporary.unlink(missing_ok=True); destination.unlink(missing_ok=True)
            raise HTTPException(503, "Не удалось сохранить архив. Проверьте свободное место") from None
        finally:
            file.file.close()
