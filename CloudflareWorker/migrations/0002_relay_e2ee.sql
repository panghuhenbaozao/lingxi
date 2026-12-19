-- P0-3: secure clipboard relay v2.
-- Replaces the legacy plaintext clipboard_relays table with a ciphertext-only table.
-- channel_id = base64url(SHA-256("lingxi-relay-channel.v2|" || secretRawBytes))
-- ciphertext = "LXRL2:" || base64(nonce(12) || AES-256-GCM ciphertext || tag(16))
CREATE TABLE IF NOT EXISTS clipboard_relays_v2 (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    channel_id      TEXT NOT NULL,
    item_id         TEXT NOT NULL,
    ciphertext      TEXT NOT NULL,
    sender_device   TEXT NOT NULL DEFAULT 'Web/iPhone',
    created_at      INTEGER NOT NULL,
    expires_at      INTEGER NOT NULL,
    UNIQUE(channel_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_relay_v2_channel_time
    ON clipboard_relays_v2(channel_id, id DESC);
CREATE INDEX IF NOT EXISTS idx_relay_v2_expires
    ON clipboard_relays_v2(expires_at);

-- Legacy plaintext clipboard_relays table is intentionally NOT dropped here:
-- production applies migrations before the new Worker goes live, so dropping it now would break
-- the currently running old Worker during rollout (and after a rollback). The destructive drop
-- lives in 0005_drop_legacy_relay.sql and is applied only after the new Worker is deployed and verified.
INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (2, '0002_relay_e2ee');
