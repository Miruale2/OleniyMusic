ALTER TABLE auth_sessions ADD COLUMN IF NOT EXISTS refresh_digest VARCHAR(64) NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ix_auth_sessions_refresh ON auth_sessions(refresh_digest) WHERE refresh_digest IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_recommendation_events_retention ON recommendation_events(user_id,created_at DESC,event_id DESC);
