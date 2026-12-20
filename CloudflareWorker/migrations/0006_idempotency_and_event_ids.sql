-- P1-5: idempotency keys (replay-safe mutating POSTs) and client event dedupe ids.

CREATE TABLE IF NOT EXISTS idempotency_keys (
    user_id      TEXT NOT NULL,
    idem_key     TEXT NOT NULL,
    endpoint     TEXT NOT NULL,
    request_hash TEXT NOT NULL,
    status       INTEGER NOT NULL,
    body         TEXT NOT NULL,
    created_at   INTEGER NOT NULL,
    PRIMARY KEY (user_id, idem_key)
);

CREATE INDEX IF NOT EXISTS idx_idempotency_keys_created
    ON idempotency_keys(created_at);

ALTER TABLE typing_habit_events ADD COLUMN event_id TEXT;
ALTER TABLE ai_api_usage_logs ADD COLUMN event_id TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_typing_events_user_event
    ON typing_habit_events(user_id, event_id) WHERE event_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_ai_usage_user_event
    ON ai_api_usage_logs(user_id, event_id) WHERE event_id IS NOT NULL;

INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (6, '0006_idempotency_and_event_ids');
