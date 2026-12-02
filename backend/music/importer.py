"""Durable ZIP/Yandex imports. OAuth secrets are encrypted at rest, erased at end."""
import json
import shutil
import signal
import stat
import threading
import time
import uuid
import zipfile
from datetime import timedelta
from pathlib import PurePosixPath
from urllib.parse import urlsplit

import mutagen
import requests
from sqlalchemy import or_, select, update
from yandex_music import Client
from yandex_music.utils.request import Request

from music.common import MEDIA_ROOT
from music.db import ImportJob, Playlist, PlaylistItem, Session, SourceTrack, Track, utcnow
from music.import_api import decrypt, encrypt

stopping = threading.Event()


class Cancelled(Exception):
    pass


def patch(job_id, **values):
    with Session.begin() as db:
        job = db.get(ImportJob, job_id)
        if job.status == "cancelled":
            raise Cancelled
        for key, value in values.items():
            setattr(job, key, value)
        job.lease_until = utcnow() + timedelta(minutes=5)


def claim():
    now = utcnow()
    with Session.begin() as db:
        db.execute(update(ImportJob).where(ImportJob.attempts >= 3,
            ImportJob.status == "running", ImportJob.lease_until < now
        ).values(status="failed", payload_enc="", message="Импорт прерван после трёх попыток"))
        job = db.scalar(select(ImportJob).where(
            ImportJob.status.in_(["waiting", "queued", "running"]),
            or_(ImportJob.next_poll.is_(None), ImportJob.next_poll <= now),
            or_(ImportJob.lease_until.is_(None), ImportJob.lease_until < now),
            ImportJob.attempts < 3,
        ).order_by(ImportJob.created_at).limit(1).with_for_update(skip_locked=True))
        if job is None:
            return None
        job.lease_until = now + timedelta(minutes=5)
        if job.status != "waiting":
            job.status = "running"
            job.attempts += 1
        return job.id


def playlist_for(owner, name, source):
    with Session.begin() as db:
        playlist = db.scalar(select(Playlist).where(Playlist.owner_id == owner, Playlist.source_key == source))
        if playlist is None:
            playlist = Playlist(id=str(uuid.uuid4()), owner_id=owner, title=name[:200], source_key=source)
            db.add(playlist); db.flush()
        return playlist.id


def link(playlist, track, position):
    with Session.begin() as db:
        if db.get(PlaylistItem, (playlist, track)) is None:
            db.add(PlaylistItem(playlist_id=playlist, track_id=track, position=position))


def add_track(job, key, source, title, artist, album=""):
    """Commit source mapping and metadata together; identity makes retries idempotent."""
    with Session.begin() as db:
        mapping = db.get(SourceTrack, (job.owner_id, job.kind, key))
        if mapping is not None:
            return mapping.track_id
        track_id = str(uuid.uuid4())
        destination = MEDIA_ROOT / (track_id + ".source")
        source.replace(destination)
        track = Track(id=track_id, owner_id=job.owner_id, title=(title or key)[:200],
                      artist=(artist or "Неизвестный исполнитель")[:200], album=album[:200],
                      status="queued", original_bytes=destination.stat().st_size, bitrate=96)
        try:
            db.add(track); db.flush()
            db.add(SourceTrack(owner_id=job.owner_id, provider=job.kind, external_id=key, track_id=track_id))
            db.flush()
        except Exception:
            destination.unlink(missing_ok=True)
            raise
        return track_id


def existing(job, key):
    with Session() as db:
        mapping = db.get(SourceTrack, (job.owner_id, job.kind, key))
        return mapping.track_id if mapping is not None else None


def unzip(job):
    archive = MEDIA_ROOT / (job.id + ".zip")
    name = json.loads(job.payload_enc)["name"]
    playlist = playlist_for(job.owner_id, name, "zip:" + job.id)
    imported = skipped = 0
    report = []
    try:
        with zipfile.ZipFile(archive) as zipped:
            entries = [item for item in zipped.infolist() if not item.is_dir()
                       and PurePosixPath(item.filename).suffix.lower() == ".mp3"]
            if not entries:
                raise ValueError("В архиве нет MP3")
            if len(entries) > 50000:
                raise ValueError("В архиве слишком много файлов")
            patch(job.id, total=len(entries))
            for position, entry in enumerate(entries):
                patch(job.id, message="Распаковка MP3")
                key = job.id + ":" + str(position)
                staging = MEDIA_ROOT / (job.id + ".entry")
                try:
                    track_id = existing(job, key)
                    if track_id is None:
                        if (entry.flag_bits & 1 or stat.S_ISLNK(entry.external_attr >> 16)
                            or entry.file_size == 0 or
                            (entry.file_size > 32 * 1024 * 1024 and entry.file_size > max(entry.compress_size, 1) * 1000)):
                            raise ValueError("Зашифрованный/небезопасный файл")
                        if entry.file_size > shutil.disk_usage(MEDIA_ROOT).free - 16 * 1024 * 1024:
                            raise OSError("Недостаточно места")
                        # Never extract a user-controlled path: Zip Slip cannot escape MEDIA_ROOT.
                        with zipped.open(entry) as source, staging.open("wb") as output:
                            heartbeat = time.monotonic()
                            while chunk := source.read(256 * 1024):
                                output.write(chunk)
                                if time.monotonic() - heartbeat >= 10:
                                    patch(job.id, message="Распаковка MP3")
                                    heartbeat = time.monotonic()
                        tags = mutagen.File(staging, easy=True)
                        title = (tags.get("title", [""])[0] if tags else "") or PurePosixPath(entry.filename).stem
                        artist = tags.get("artist", [""])[0] if tags else ""
                        album = tags.get("album", [""])[0] if tags else ""
                        track_id = add_track(job, key, staging, title, artist, album)
                    link(playlist, track_id, position)
                    imported += 1
                except (OSError, Cancelled):
                    raise
                except Exception:
                    skipped += 1
                    if len(report) < 500:
                        report.append({"file": entry.filename[:300], "reason": "Файл не удалось импортировать"})
                finally:
                    staging.unlink(missing_ok=True)
                patch(job.id, processed=position+1, imported=imported, skipped=skipped,
                      report=json.dumps(report, ensure_ascii=False))
        patch(job.id, status="partial" if skipped else "done", payload_enc="",
              message=f"Добавлено в плейлист: {imported}. Пропущено: {skipped}")
    finally:
        archive.unlink(missing_ok=True)


def download_yandex(track, target, heartbeat=lambda: None):
    infos = [info for info in track.get_download_info() if info.codec == "mp3" and not info.preview]
    if not infos:
        raise ValueError("Нет доступного полного MP3")
    info = max(infos, key=lambda item: int(item.bitrate_in_kbps or 0))
    url = info.get_direct_link()
    if urlsplit(url).scheme != "https":
        raise ValueError("Insecure source")
    with requests.get(url, stream=True, timeout=(15, 45)) as response:
        response.raise_for_status()
        if urlsplit(response.url).scheme != "https":
            raise ValueError("Insecure redirect")
        with target.open("wb") as output:
            last = time.monotonic()
            for chunk in response.iter_content(256*1024):
                output.write(chunk)
                if time.monotonic() - last >= 10:
                    heartbeat()
                    last = time.monotonic()
    with target.open("rb") as file:
        signature = file.read(3)
    if not (signature == b"ID3" or len(signature) >= 2 and signature[0] == 0xff and signature[1] & 0xe0 == 0xe0):
        raise ValueError("Not an MP3")


def yandex(job):
    payload = decrypt(job.payload_enc)
    if job.status == "waiting":
        if job.expires_at is None or job.expires_at < utcnow():
            raise ValueError("Код Яндекса истёк")
        token = Client(request=Request(timeout=25)).poll_device_token(payload["device_code"])
        if token is None:
            with Session.begin() as db:
                current = db.get(ImportJob, job.id)
                if current.status == "cancelled":
                    return
                current.next_poll = utcnow() + timedelta(seconds=payload["interval"])
                current.lease_until = None
            return
        patch(job.id, status="queued", payload_enc=encrypt({
            "token": token.access_token, "include_playlists": payload["include_playlists"]
        }), next_poll=None, user_code="", verification_url="")
        with Session.begin() as db:
            db.get(ImportJob, job.id).lease_until = None
        return
    client = Client(payload["token"], request=Request(timeout=30)).init()
    likes = client.users_likes_tracks()
    if likes is None:
        raise ValueError("Яндекс не вернул библиотеку")
    collections = [("Мне нравится · Яндекс", "likes", list(likes.tracks))]
    if payload.get("include_playlists"):
        for summary in client.users_playlists_list() or []:
            playlist = client.users_playlists(summary.kind)
            collections.append((playlist.title or "Яндекс", str(summary.kind), list(playlist.tracks or [])))
    total = sum(len(refs) for _, _, refs in collections)
    patch(job.id, total=total, processed=0, imported=0, skipped=0, message="Перенос из Яндекс Музыки")
    processed = imported = skipped = 0
    report = []
    for name, remote_id, refs in collections:
        playlist = playlist_for(job.owner_id, name, "yandex:" + remote_id)
        for offset in range(0, len(refs), 50):
            patch(job.id, message="Перенос: " + name[:150])
            batch = refs[offset:offset+50]
            try:
                tracks = {str(track.id): track for track in client.tracks([ref.track_id for ref in batch]) or []}
            except Exception:
                tracks = {}
            for index, ref in enumerate(batch):
                key = str(ref.id)
                staging = MEDIA_ROOT / (job.id + ".download")
                try:
                    track_id = existing(job, key)
                    if track_id is None:
                        track = tracks.get(key)
                        if track is None or not track.available:
                            raise ValueError("Недоступный трек")
                        download_yandex(track, staging, lambda: patch(job.id, message="Скачивание трека из Яндекса"))
                        track_id = add_track(job, key, staging, track.title,
                            ", ".join(artist.name for artist in track.artists),
                            track.albums[0].title if track.albums else "")
                    link(playlist, track_id, offset+index)
                    imported += 1
                except (OSError, Cancelled):
                    raise
                except Exception:
                    skipped += 1
                    if len(report) < 500:
                        report.append({"id": key, "reason": "Полный MP3 недоступен или ошибка API"})
                finally:
                    staging.unlink(missing_ok=True)
                processed += 1
                patch(job.id, processed=processed, imported=imported, skipped=skipped,
                      report=json.dumps(report, ensure_ascii=False))
    patch(job.id, status="partial" if skipped else "done", payload_enc="",
          message=f"Перенос завершён. Добавлено: {imported}, пропущено: {skipped}")


def process(job_id):
    try:
        with Session() as db:
            job = db.get(ImportJob, job_id)
        if job is None:
            return
        if job.status == "cancelled":
            (MEDIA_ROOT / (job_id + ".zip")).unlink(missing_ok=True)
            return
        if job.kind == "zip":
            unzip(job)
        elif job.kind == "yandex":
            yandex(job)
    except Cancelled:
        (MEDIA_ROOT / (job_id + ".zip")).unlink(missing_ok=True)
    except Exception:
        (MEDIA_ROOT / (job_id + ".zip")).unlink(missing_ok=True)
        try:
            patch(job_id, status="failed", payload_enc="",
                  message="Импорт не завершён. Проверьте место, доступность источника и повторите вход при необходимости.")
        except Cancelled:
            pass


def run():
    MEDIA_ROOT.mkdir(parents=True, exist_ok=True)
    while not stopping.is_set():
        try:
            job_id = claim()
            if job_id:
                process(job_id)
            else:
                stopping.wait(2)
        except Exception:
            stopping.wait(5)


if __name__ == "__main__":
    for event in (signal.SIGINT, signal.SIGTERM):
        signal.signal(event, lambda *_: stopping.set())
    run()
