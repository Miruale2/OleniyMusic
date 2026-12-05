ALTER TABLE users ADD COLUMN IF NOT EXISTS role TEXT NOT NULL DEFAULT 'user'
 CHECK (role IN ('user','junior_admin','admin'));
ALTER TABLE users ADD COLUMN IF NOT EXISTS disabled BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE users ADD COLUMN IF NOT EXISTS settings JSONB NOT NULL DEFAULT
 '{"recommendations_consent":false}'::jsonb;
CREATE TABLE IF NOT EXISTS admin_reports (
 id VARCHAR(36) PRIMARY KEY,
 reporter_id VARCHAR(36) REFERENCES users(id) ON DELETE SET NULL,
 target_id VARCHAR(36) REFERENCES users(id) ON DELETE SET NULL,
 reason VARCHAR(2000) NOT NULL,
 status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','resolved','dismissed')),
 resolution VARCHAR(2000) NOT NULL DEFAULT '',
 resolved_by VARCHAR(36) REFERENCES users(id) ON DELETE SET NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS admin_audit (
 id BIGSERIAL PRIMARY KEY,
 actor_id VARCHAR(36) REFERENCES users(id) ON DELETE SET NULL,
 action TEXT NOT NULL, target_id TEXT NOT NULL,
 details JSONB NOT NULL DEFAULT '{}'::jsonb,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS recommendation_events (
 user_id VARCHAR(36) NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 event_id VARCHAR(64) NOT NULL,
 track_id VARCHAR(200) NOT NULL,
 artist VARCHAR(200) NOT NULL,
 kind TEXT NOT NULL CHECK(kind IN ('listen','skip','like','unlike','dislike')),
 seconds INT NOT NULL DEFAULT 0 CHECK(seconds BETWEEN 0 AND 86400),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(user_id,event_id)
);
CREATE INDEX IF NOT EXISTS ix_reports_status ON admin_reports(status,created_at);
CREATE INDEX IF NOT EXISTS ix_audit_created ON admin_audit(created_at);
CREATE INDEX IF NOT EXISTS ix_recommendation_user_created ON recommendation_events(user_id,created_at);
