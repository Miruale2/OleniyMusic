CREATE TABLE IF NOT EXISTS users (
 id VARCHAR(36) PRIMARY KEY, email VARCHAR(254) NOT NULL UNIQUE,
 display_name VARCHAR(60) NOT NULL, password_hash VARCHAR(256) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL
);
CREATE TABLE IF NOT EXISTS auth_sessions (
 digest VARCHAR(64) PRIMARY KEY, user_id VARCHAR(36) NOT NULL,
 expires_at TIMESTAMPTZ NOT NULL, FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS tracks (
 id VARCHAR(36) PRIMARY KEY, owner_id VARCHAR(36) NOT NULL,
 title VARCHAR(200) NOT NULL, artist VARCHAR(200) NOT NULL DEFAULT 'Неизвестный исполнитель',
 album VARCHAR(200) NOT NULL DEFAULT '', status VARCHAR(20) NOT NULL DEFAULT 'queued',
 bitrate INT NOT NULL DEFAULT 96, duration_ms BIGINT NOT NULL DEFAULT 0,
 original_bytes BIGINT NOT NULL DEFAULT 0, encoded_bytes BIGINT NOT NULL DEFAULT 0,
 attempts INT NOT NULL DEFAULT 0, lease_until TIMESTAMPTZ NULL,
 error VARCHAR(200) NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL,
 FOREIGN KEY(owner_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS favorites (
 user_id VARCHAR(36) NOT NULL, track_id VARCHAR(36) NOT NULL, PRIMARY KEY(user_id,track_id),
 FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE,
 FOREIGN KEY(track_id) REFERENCES tracks(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS playlists (
 id VARCHAR(36) PRIMARY KEY, owner_id VARCHAR(36) NOT NULL, title VARCHAR(200) NOT NULL,
 source_key VARCHAR(120) NULL, created_at TIMESTAMPTZ NOT NULL, UNIQUE(owner_id,source_key),
 FOREIGN KEY(owner_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS playlist_items (
 playlist_id VARCHAR(36) NOT NULL, track_id VARCHAR(36) NOT NULL, position INT NOT NULL DEFAULT 0,
 PRIMARY KEY(playlist_id,track_id), FOREIGN KEY(playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
 FOREIGN KEY(track_id) REFERENCES tracks(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS import_jobs (
 id VARCHAR(36) PRIMARY KEY, owner_id VARCHAR(36) NOT NULL, kind VARCHAR(24) NOT NULL,
 status VARCHAR(24) NOT NULL DEFAULT 'queued', payload_enc TEXT NOT NULL,
 user_code VARCHAR(30) NOT NULL DEFAULT '', verification_url VARCHAR(300) NOT NULL DEFAULT '',
 expires_at TIMESTAMPTZ NULL, next_poll TIMESTAMPTZ NULL, lease_until TIMESTAMPTZ NULL,
 attempts INT NOT NULL DEFAULT 0, total INT NOT NULL DEFAULT 0, processed INT NOT NULL DEFAULT 0,
 imported INT NOT NULL DEFAULT 0, skipped INT NOT NULL DEFAULT 0,
 message VARCHAR(300) NOT NULL DEFAULT '', report TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL,
 FOREIGN KEY(owner_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS source_tracks (
 owner_id VARCHAR(36) NOT NULL, provider VARCHAR(24) NOT NULL, external_id VARCHAR(100) NOT NULL,
 track_id VARCHAR(36) NOT NULL, PRIMARY KEY(owner_id,provider,external_id),
 FOREIGN KEY(owner_id) REFERENCES users(id) ON DELETE CASCADE,
 FOREIGN KEY(track_id) REFERENCES tracks(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS ix_auth_sessions_user_id ON auth_sessions(user_id);
CREATE INDEX IF NOT EXISTS ix_auth_sessions_expires_at ON auth_sessions(expires_at);
CREATE INDEX IF NOT EXISTS ix_tracks_owner_created ON tracks(owner_id,created_at);
CREATE INDEX IF NOT EXISTS ix_tracks_status ON tracks(status);
CREATE INDEX IF NOT EXISTS ix_tracks_created_at ON tracks(created_at);
CREATE INDEX IF NOT EXISTS ix_import_jobs_status ON import_jobs(status);
CREATE INDEX IF NOT EXISTS ix_import_jobs_owner_id ON import_jobs(owner_id);
