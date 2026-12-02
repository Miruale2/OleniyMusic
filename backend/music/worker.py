import json
import os
import signal
import subprocess
import threading
from datetime import timedelta

from sqlalchemy import or_, select, update

from music.common import MEDIA_ROOT, media_path
from music.db import Session, Track, utcnow

stopping = threading.Event()


def claim():
    with Session.begin() as db:
        db.execute(update(Track).where(
            Track.status == "processing", Track.lease_until < utcnow(), Track.attempts >= 3
        ).values(status="failed", lease_until=None, error="Конвертация прервана после трёх попыток"))
        track = db.scalar(select(Track).where(
            or_(Track.status == "queued",
                (Track.status == "processing") & (Track.lease_until < utcnow())),
            Track.attempts < 3,
        ).order_by(Track.created_at).limit(1).with_for_update(skip_locked=True))
        if track is None:
            return None
        track.status = "processing"
        track.attempts += 1
        track.lease_until = utcnow() + timedelta(hours=2)
        return track.id, track.bitrate


def transcode(track_id, bitrate):
    source = media_path(track_id, ".source")
    output = media_path(track_id, ".opus")
    temporary = media_path(track_id, ".encoding")
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LANG": "C.UTF-8"}
    formats = "aac,aiff,asf,flac,matroska,webm,mov,mp3,ogg,wav"
    try:
        probe = subprocess.run([
            "ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe",
            "-format_whitelist", formats, "-show_entries", "format=duration",
            "-of", "json", str(source),
        ], capture_output=True, check=True, timeout=60, env=env)
        duration = float(json.loads(probe.stdout)["format"]["duration"])
        if duration <= 0 or duration > 24 * 60 * 60:
            raise ValueError("Invalid duration")
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
            "-protocol_whitelist", "file,pipe", "-format_whitelist", formats,
            "-i", str(source), "-map", "0:a:0", "-vn", "-sn", "-dn",
            "-map_metadata", "-1", "-ac", "2", "-ar", "48000",
            "-c:a", "libopus", "-b:a", f"{bitrate}k", "-vbr", "on",
            "-compression_level", "10", "-application", "audio", "-f", "opus", str(temporary),
        ], capture_output=True, check=True, timeout=5400, env=env)
        if temporary.stat().st_size == 0:
            raise ValueError("Empty output")
        temporary.replace(output)
        with Session.begin() as db:
            track = db.get(Track, track_id)
            track.status, track.error = "ready", ""
            track.duration_ms = round(duration * 1000)
            track.encoded_bytes = output.stat().st_size
            track.lease_until = None
        source.unlink(missing_ok=True)
    except Exception:
        temporary.unlink(missing_ok=True)
        with Session.begin() as db:
            track = db.get(Track, track_id)
            track.status = "failed"
            track.error = "Не удалось декодировать аудио. Попробуйте другой исходный файл."
            track.lease_until = None
        source.unlink(missing_ok=True)


def run():
    MEDIA_ROOT.mkdir(parents=True, exist_ok=True)
    while not stopping.is_set():
        try:
            job = claim()
            if job:
                transcode(*job)
            else:
                stopping.wait(2)
        except Exception:
            # No credentials, paths or untrusted ffmpeg messages in logs.
            print("Worker: MySQL unavailable; retrying.", flush=True)
            stopping.wait(5)


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stopping.set())
    run()
