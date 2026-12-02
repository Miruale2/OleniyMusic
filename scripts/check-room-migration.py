#!/usr/bin/env python3
"""Exercise the exact Kotlin v1→v3 migrations against actual SQLite."""
import json
import re
import sqlite3
from pathlib import Path

root = Path(__file__).resolve().parents[1]
schemas = root / "android/app/schemas/dev.oleniy.music.data.MusicDatabase"
old = json.loads((schemas / "1.json").read_text())["database"]
new = json.loads((schemas / "3.json").read_text())["database"]
connection = sqlite3.connect(":memory:")
connection.execute("PRAGMA foreign_keys=ON")
for table in old["entities"]:
    connection.execute(table["createSql"].replace("${TABLE_NAME}", table["tableName"]))
record = {
    "id": "upgrade-track", "title": "До обновления", "artist": "Исполнитель", "album": "Архив",
    "durationMs": 123000, "sourceUri": "", "localPath": "/private/tracks/test.audio",
    "kind": "local", "scope": "device", "remoteId": "", "liked": 1, "status": "ready",
}
columns = ", ".join(record)
connection.execute(f"INSERT INTO tracks ({columns}) VALUES ({', '.join('?' for _ in record)})", list(record.values()))
connection.execute("INSERT INTO playlists (id,title,scope,kind,remoteId,remoteCount) VALUES (?,?,?,?,?,?)",
                   ("upgrade-list", "Мой ZIP", "device", "local", "", 0))
connection.execute("INSERT INTO playlist_items (playlistId,trackId,position) VALUES (?,?,?)",
                   ("upgrade-list", record["id"], 0))
code = (root / "android/app/src/main/java/dev/oleniy/music/data/Database.kt").read_text()
statements = re.findall(r'db.execSQL\("([^"]+)"\)', code)
assert len(statements) == 11
for statement in statements:
    connection.execute(statement)
connection.row_factory = sqlite3.Row
preserved = dict(connection.execute("SELECT * FROM tracks").fetchone())
assert all(preserved[key] == value for key, value in record.items())
assert preserved["artwork"] == "" and preserved["downloadAllowed"] == 1
assert preserved["sourceBytes"] == 0 and preserved["storageCodec"] == ""
assert connection.execute("SELECT count(*) FROM playlist_items").fetchone()[0] == 1
assert connection.execute("PRAGMA foreign_key_check").fetchall() == []
actual = {row["name"]: row for row in connection.execute("PRAGMA table_info(tracks)")}
expected = next(table for table in new["entities"] if table["tableName"] == "tracks")
assert set(actual) == {field["columnName"] for field in expected["fields"]}
for field in expected["fields"]:
    row = actual[field["columnName"]]
    assert row["type"] == field["affinity"]
    assert row["notnull"] == field.get("notNull", False)
    if "defaultValue" in field:
        assert row["dflt_value"] == field["defaultValue"]
print("Room 1→2: exact migration SQL verified on SQLite; tracks, favorites and playlist membership preserved.")
connection.execute("INSERT INTO listening_entries VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                   ("session:2026-12-02", "session", "device", record['id'], "Трек", "Автор", "2026-12-02", 1, 32000, 1, 32001))
# Upserts replace cumulative counters, rather than adding them a second time.
connection.execute("INSERT OR REPLACE INTO listening_entries VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                   ("session:2026-12-02", "session", "device", record['id'], "Трек", "Автор", "2026-12-02", 1, 33000, 1, 33001))
assert connection.execute("SELECT SUM(listenedMs),SUM(plays) FROM listening_entries").fetchone()[:]==(33000,1)
print("Room 2→3: storage fields and listening table created; cumulative statistics upsert is idempotent.")
