-- P0-6/P0-7: backend auth hardening.
-- 1) auth_codes: short-lived, one-time, PKCE + state + device bound authorization codes.
--    WebAuthn register/verify never return tokens in a callback URL; they return only a code that the
--    App exchanges server-side (code + state + deviceID + codeVerifier) for a real session.
CREATE TABLE IF NOT EXISTS auth_codes (
    code_hash       TEXT PRIMARY KEY,
    user_id         TEXT NOT NULL,
    state           TEXT NOT NULL,
    code_challenge  TEXT NOT NULL,
    device_id       TEXT NOT NULL,
    mode            TEXT NOT NULL,
    expires_at      INTEGER NOT NULL,
    used            INTEGER NOT NULL DEFAULT 0,
    created_at      INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_auth_codes_expires ON auth_codes(expires_at);

-- 2) device_challenges: one-time random nonces for Apple hardware-key (Face ID) sign-in.
--    The client signs "lingxi-apple-device.v1|<hardwareID>|<nonce>|<timestamp>" with its P-256 key.
CREATE TABLE IF NOT EXISTS device_challenges (
    id          TEXT PRIMARY KEY,
    hardware_id TEXT NOT NULL,
    nonce       TEXT NOT NULL UNIQUE,
    expires_at  INTEGER NOT NULL,
    used        INTEGER NOT NULL DEFAULT 0,
    created_at  INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_device_challenges_expires ON device_challenges(expires_at);

-- 3) Bind WebAuthn challenges to mode (register/login), state, PKCE challenge and device.
ALTER TABLE passkey_challenges ADD COLUMN mode TEXT NOT NULL DEFAULT 'login';
ALTER TABLE passkey_challenges ADD COLUMN state TEXT NOT NULL DEFAULT '';
ALTER TABLE passkey_challenges ADD COLUMN code_challenge TEXT NOT NULL DEFAULT '';
ALTER TABLE passkey_challenges ADD COLUMN device_id TEXT NOT NULL DEFAULT '';

-- 4) Authenticator signature counter for clone detection.
ALTER TABLE passkey_credentials ADD COLUMN sign_count INTEGER NOT NULL DEFAULT 0;

INSERT OR IGNORE INTO schema_migrations (version, name) VALUES (3, '0003_auth_hardening');
