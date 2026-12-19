-- P1-1 / P1-8: atomic sync sequencing support and DB-backed rate limit windows.
--
-- 1) Server sequence lookups for sync push/pull are per-user. Existing deployments may contain
--    duplicate server_seq values created by the legacy SELECT MAX -> UPSERT race, so this migration
--    intentionally creates a non-unique index (safe to apply without a destructive dedupe pass).
--    New writes allocate server_seq inline inside one atomic UPSERT statement, so no new duplicates
--    can be produced.
CREATE INDEX IF NOT EXISTS idx_sync_records_user_seq
    ON sync_records(user_id, server_seq);

-- 2) Fixed-window rate limit counters shared across Worker isolates (replaces per-isolate memory only
--    for business endpoints; the in-memory auth limiter is intentionally unchanged).
CREATE TABLE IF NOT EXISTS rate_limit_windows (
    bucket       TEXT NOT NULL,
    window_start INTEGER NOT NULL,
    count        INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (bucket, window_start)
);

CREATE INDEX IF NOT EXISTS idx_rate_limit_windows_start
    ON rate_limit_windows(window_start);

INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (4, '0004_sync_and_rate_limits');
