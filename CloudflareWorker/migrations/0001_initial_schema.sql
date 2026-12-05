-- Cloudflare D1 canonical initial schema for Lingxi Cloud Backend.
-- Matches Server/schema.sql tables and indexes plus explicit schema_migrations tracking.

CREATE TABLE IF NOT EXISTS schema_migrations (
    version     INTEGER PRIMARY KEY,
    name        TEXT NOT NULL,
    applied_at  INTEGER NOT NULL DEFAULT (strftime('%s', 'now'))
);

CREATE TABLE IF NOT EXISTS users (
    id                  TEXT PRIMARY KEY,
    email               TEXT UNIQUE,
    username            TEXT NOT NULL,
    password_hash       TEXT,
    apple_sub           TEXT UNIQUE,
    api_key_hash        TEXT UNIQUE,
    api_key_prefix      TEXT,
    e2ee_salt           TEXT NOT NULL,
    kdf_params          TEXT NOT NULL DEFAULT '{"alg":"Argon2id/HKDF-SHA256","cipher":"XChaCha20-Poly1305/AES-256-GCM"}',
    plan                TEXT NOT NULL DEFAULT 'free',
    analytics_opt_in    INTEGER NOT NULL DEFAULT 0,
    opt_in_at           INTEGER NOT NULL DEFAULT 0,
    created_at          INTEGER NOT NULL,
    updated_at          INTEGER NOT NULL,
    last_login_at       INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_users_email ON users(email);
CREATE INDEX IF NOT EXISTS idx_users_api_key_hash ON users(api_key_hash);

CREATE TABLE IF NOT EXISTS devices (
    id          TEXT NOT NULL,
    user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name        TEXT NOT NULL DEFAULT 'iPhone',
    platform    TEXT NOT NULL DEFAULT 'iOS',
    app_ver     TEXT NOT NULL DEFAULT '3.0.0',
    last_seen   INTEGER NOT NULL,
    PRIMARY KEY (user_id, id)
);

CREATE TABLE IF NOT EXISTS auth_sessions (
    token_id            TEXT PRIMARY KEY,
    user_id             TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id           TEXT NOT NULL,
    device_name         TEXT NOT NULL DEFAULT 'iOS Device',
    refresh_token_hash  TEXT NOT NULL UNIQUE,
    expires_at          INTEGER NOT NULL,
    created_at          INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_auth_sessions_user ON auth_sessions(user_id);

CREATE TABLE IF NOT EXISTS sync_records (
    user_id         TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    namespace       TEXT NOT NULL,
    record_key      TEXT NOT NULL,
    ciphertext_b64  TEXT NOT NULL,
    nonce           TEXT NOT NULL DEFAULT '',
    lamport_ts      INTEGER NOT NULL,
    device_id       TEXT NOT NULL,
    tombstone       INTEGER NOT NULL DEFAULT 0,
    schema_version  INTEGER NOT NULL DEFAULT 1,
    server_seq      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    PRIMARY KEY (user_id, namespace, record_key)
);

CREATE INDEX IF NOT EXISTS idx_sync_pull
    ON sync_records(user_id, namespace, lamport_ts, device_id);
CREATE INDEX IF NOT EXISTS idx_sync_pull_seq
    ON sync_records(user_id, namespace, server_seq);

CREATE TABLE IF NOT EXISTS sync_state (
    user_id             TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id           TEXT NOT NULL,
    namespace           TEXT NOT NULL DEFAULT 'all',
    last_seen_lamport   INTEGER NOT NULL DEFAULT 0,
    updated_at          INTEGER NOT NULL,
    PRIMARY KEY (user_id, device_id, namespace)
);

CREATE TABLE IF NOT EXISTS consent_records (
    id              TEXT PRIMARY KEY,
    user_id         TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    scope           TEXT NOT NULL,
    granted         INTEGER NOT NULL,
    at              INTEGER NOT NULL,
    ip              TEXT NOT NULL DEFAULT '127.0.0.1',
    policy_version  TEXT NOT NULL DEFAULT '2026.11-v1'
);

CREATE INDEX IF NOT EXISTS idx_consent_user ON consent_records(user_id, at DESC);

CREATE TABLE IF NOT EXISTS typing_habit_events (
    id                      INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id                 TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id               TEXT NOT NULL DEFAULT 'default',
    started_at              INTEGER NOT NULL,
    duration_seconds        INTEGER NOT NULL,
    committed_chars         INTEGER NOT NULL,
    committed_words         INTEGER NOT NULL,
    delete_count            INTEGER NOT NULL DEFAULT 0,
    undo_learn_count        INTEGER NOT NULL DEFAULT 0,
    glide_words             INTEGER NOT NULL DEFAULT 0,
    typo_corrected_count    INTEGER NOT NULL DEFAULT 0,
    ai_invocations          INTEGER NOT NULL DEFAULT 0,
    translate_chars         INTEGER NOT NULL DEFAULT 0,
    scheme_id               TEXT NOT NULL DEFAULT 'quanpin',
    layout_id               TEXT NOT NULL DEFAULT 'qwerty26',
    active_hour             INTEGER NOT NULL DEFAULT 12,
    confusion_json          TEXT NOT NULL DEFAULT '{}',
    created_at              INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_habit_events_user_time
    ON typing_habit_events(user_id, started_at DESC);

CREATE TABLE IF NOT EXISTS ai_api_usage_logs (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id         TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    feature         TEXT NOT NULL,
    provider        TEXT NOT NULL,
    target_lang     TEXT NOT NULL DEFAULT '英文',
    formal_tone     INTEGER NOT NULL DEFAULT 0,
    input_chars     INTEGER NOT NULL DEFAULT 0,
    output_chars    INTEGER NOT NULL DEFAULT 0,
    latency_ms      INTEGER NOT NULL DEFAULT 0,
    created_at      INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_ai_usage_user_time
    ON ai_api_usage_logs(user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS user_typing_profiles (
    user_id                     TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    total_chars                 INTEGER NOT NULL DEFAULT 0,
    total_words                 INTEGER NOT NULL DEFAULT 0,
    total_duration_seconds      INTEGER NOT NULL DEFAULT 0,
    total_sessions              INTEGER NOT NULL DEFAULT 0,
    avg_cpm                     REAL NOT NULL DEFAULT 0.0,
    peak_cpm                    REAL NOT NULL DEFAULT 0.0,
    avg_word_length             REAL NOT NULL DEFAULT 0.0,
    backspace_rate              REAL NOT NULL DEFAULT 0.0,
    undo_learn_rate             REAL NOT NULL DEFAULT 0.0,
    glide_ratio                 REAL NOT NULL DEFAULT 0.0,
    typo_correction_rate        REAL NOT NULL DEFAULT 0.0,
    primary_scheme              TEXT NOT NULL DEFAULT 'quanpin',
    primary_layout              TEXT NOT NULL DEFAULT 'qwerty26',
    scheme_breakdown_json       TEXT NOT NULL DEFAULT '{}',
    hourly_rhythm_json          TEXT NOT NULL DEFAULT '{}',
    ai_feature_breakdown_json   TEXT NOT NULL DEFAULT '{}',
    confusion_matrix_json       TEXT NOT NULL DEFAULT '{}',
    domain_affinity_json        TEXT NOT NULL DEFAULT '{}',
    habit_tags_json             TEXT NOT NULL DEFAULT '[]',
    tuning_recommendations_json TEXT NOT NULL DEFAULT '[]',
    updated_at                  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS api_clients (
    id              TEXT PRIMARY KEY,
    org             TEXT NOT NULL,
    key_hash        TEXT NOT NULL UNIQUE,
    key_prefix      TEXT NOT NULL,
    scopes          TEXT NOT NULL DEFAULT 'profile:read,aggregate:read',
    rate_limit      INTEGER NOT NULL DEFAULT 120,
    call_count      INTEGER NOT NULL DEFAULT 0,
    billable_units  INTEGER NOT NULL DEFAULT 0,
    created_at      INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS b2b_audit_logs (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    client_id       TEXT NOT NULL REFERENCES api_clients(id) ON DELETE CASCADE,
    org             TEXT NOT NULL,
    endpoint        TEXT NOT NULL,
    target_user_id  TEXT NOT NULL DEFAULT 'aggregate',
    scope_used      TEXT NOT NULL,
    ip              TEXT NOT NULL DEFAULT '127.0.0.1',
    status_code     INTEGER NOT NULL DEFAULT 200,
    created_at      INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_b2b_audit_time ON b2b_audit_logs(created_at DESC);

CREATE TABLE IF NOT EXISTS clipboard_relays (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    pair_code       TEXT NOT NULL,
    content_text    TEXT NOT NULL,
    category        TEXT NOT NULL DEFAULT 'text',
    extracted_code  TEXT,
    sender_device   TEXT NOT NULL DEFAULT 'PC/Web',
    created_at      INTEGER NOT NULL,
    expires_at      INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_relay_code_time
    ON clipboard_relays(pair_code, id DESC);

CREATE TABLE IF NOT EXISTS passkey_credentials (
    cred_id             TEXT PRIMARY KEY,
    user_id             TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    public_key_spki_b64 TEXT NOT NULL,
    label               TEXT NOT NULL DEFAULT '',
    created_at          INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS passkey_challenges (
    id          TEXT PRIMARY KEY,
    challenge   TEXT NOT NULL,
    expires_at  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS community_lexicons (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    category    TEXT NOT NULL DEFAULT '社区专题',
    author      TEXT NOT NULL DEFAULT 'Community',
    version     TEXT NOT NULL DEFAULT '1.0.0',
    description TEXT NOT NULL DEFAULT '',
    tsv         TEXT NOT NULL,
    created_at  INTEGER NOT NULL
);

INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (1, '0001_initial_schema');
