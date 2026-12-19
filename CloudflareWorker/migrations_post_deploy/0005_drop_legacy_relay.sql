-- P0-3 follow-up: drop the legacy plaintext relay table only AFTER the new Worker is live.
-- Applied post-deploy by deploy-worker.yml (excluded from pre-deploy `migrations apply`), and by
-- fresh environments that apply every migration in order.
DROP INDEX IF EXISTS idx_relay_code_time;
DROP TABLE IF EXISTS clipboard_relays;

INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (5, '0005_drop_legacy_relay');
