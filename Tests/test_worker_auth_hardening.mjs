// Cloudflare Worker P0-6 / P0-7 auth hardening behavior tests (Node 20, no external deps).
//
// Covers:
//   1. Apple identityToken: fail-closed 503 when APPLE_CLIENT_ID is unset; mandatory aud + nonce sha256 binding;
//   2. WebAuthn passkey: challenge bound to mode/state/PKCE/device, register/verify return only a one-time
//      authCode (never tokens/callbackPayload), exchange (code+state+deviceID+codeVerifier) issues a session,
//      replay/wrong-binding is rejected, UV flag and signCount clone detection are enforced, duplicate cred 409;
//   3. Sessions: bearer tokens carry sid and are validated against auth_sessions; logout / logout-all revoke
//      access+refresh immediately; legacy tokens without sid are rejected; API-key logout is 400;
//   4. Password change: current-password step-up (401 STEP_UP_REQUIRED), API key rotation, session revocation,
//      rotateE2EESalt=false keeps e2eeSalt;
//   5. Apple hardware key (Face ID): one-time challenge nonce, replay rejected with 401 INVALID_CHALLENGE;
//   6. /auth/apple-passkey page: invalid params fail visibly, valid params embed STATE/CODE_CHALLENGE and the
//      callback only carries code+state (never a base64 session payload), CSP nonce matches inline script.
//
// Run: node --test Tests/test_worker_auth_hardening.mjs

import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto, createHmac, randomBytes, randomUUID, createHash } from "node:crypto";

const nodeCrypto = { randomBytes, randomUUID, createHash, createHmac };

const subtle = webcrypto.subtle;
const enc = new TextEncoder();

let importCounter = 0;
async function importWorker() {
  return import("../CloudflareWorker/src/worker.js");
}

// ---------------------------------------------------------------- in-memory D1 stub (subset of SQL used by auth flows)

const PRIMARY_KEYS = {
  users: ["id"],
  auth_sessions: ["token_id"],
  passkey_challenges: ["id"],
  passkey_credentials: ["cred_id"],
  auth_codes: ["code_hash"],
  device_challenges: ["id"],
  devices: ["user_id", "id"]
};

function splitTopLevel(text) {
  const parts = [];
  let depth = 0;
  let quote = false;
  let cur = "";
  for (const ch of text) {
    if (ch === "'") quote = !quote;
    else if (!quote && ch === "(") depth++;
    else if (!quote && ch === ")") depth--;
    if (!quote && depth === 0 && ch === ",") {
      parts.push(cur.trim());
      cur = "";
    } else {
      cur += ch;
    }
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts;
}

function parseLiteral(tok) {
  const s = tok.trim();
  if (s === "?") return { placeholder: true };
  if (s.startsWith("'") && s.endsWith("'")) return { value: s.slice(1, -1).replace(/''/g, "'") };
  if (/^-?\d+$/.test(s)) return { value: Number(s) };
  if (s === "NULL") return { value: null };
  throw new Error("Unsupported SQL literal: " + s);
}

function matchWhere(row, clause, args, argOffset) {
  if (!clause) return { ok: true, nextIdx: argOffset };
  let idx = argOffset;
  for (const raw of clause.split(/\s+AND\s+/i)) {
    const m = raw.trim().match(/^(lower\([a-z_][a-z0-9_]*\)|[a-z_][a-z0-9_]*)\s*(=|>=|<=|>|<)\s*(.+)$/i);
    if (!m) throw new Error("Unsupported WHERE condition: " + raw);
    const colExpr = m[1];
    const op = m[2];
    const lit = parseLiteral(m[3]);
    let val = lit.value;
    if (lit.placeholder) val = args[idx++];
    let cur;
    const lower = colExpr.match(/^lower\(([a-z_][a-z0-9_]*)\)$/i);
    if (lower) {
      cur = String(row[lower[1]] ?? "").toLowerCase();
      val = String(val ?? "").toLowerCase();
    } else {
      cur = row[colExpr];
    }
    let ok;
    if (op === "=") ok = cur === val || (cur == null && val == null);
    else if (op === ">=") ok = cur >= val;
    else if (op === "<=") ok = cur <= val;
    else if (op === ">") ok = cur > val;
    else ok = cur < val;
    if (!ok) return { ok: false, nextIdx: idx };
  }
  return { ok: true, nextIdx: idx };
}

function createAuthD1() {
  const tables = new Map();
  const t = (name) => {
    if (!tables.has(name)) tables.set(name, []);
    return tables.get(name);
  };
  const findPk = (name, row) => {
    const pks = PRIMARY_KEYS[name] || [];
    return t(name).findIndex((r) => pks.length && pks.every((k) => r[k] === row[k]));
  };
  const normalize = (sql) => sql.replace(/\s+/g, " ").trim();

  const executeFirst = (sql, args) => {
    if (/^(CREATE|ALTER)\b/i.test(sql)) return null;
    if (/^SELECT\b/i.test(sql)) {
      const m = sql.match(/^SELECT (.+?) FROM ([a-z_][a-z0-9_]*)(?: WHERE (.*?))?(?: ORDER BY .*?)?(?: LIMIT (\d+))?$/i);
      if (!m) throw new Error("Unsupported SELECT: " + sql);
      const [, proj, table, where, limit] = m;
      const matched = t(table).filter((row) => matchWhere(row, where, args, 0).ok).map((row) => {
        if (proj.trim() === "*") return { ...row };
        const out = {};
        for (const part of splitTopLevel(proj)) {
          const pm = part.match(/^([a-z_][a-z0-9_]*)(?:\s+AS\s+([a-z_][a-z0-9_]*))?$/i);
          if (!pm) throw new Error("Unsupported projection: " + part);
          out[pm[2] || pm[1]] = row[pm[1]];
        }
        return out;
      });
      return limit ? matched.slice(0, Number(limit)) : matched;
    }
    const del = sql.match(/^DELETE FROM ([a-z_][a-z0-9_]*)(?: WHERE (.*))?$/i);
    if (del) {
      const [, table, where] = del;
      const rows = t(table);
      const removed = [];
      const keep = [];
      for (const row of rows) {
        if (matchWhere(row, where, args, 0).ok) removed.push(row);
        else keep.push(row);
      }
      rows.length = 0;
      rows.push(...keep);
      return { __run: { changes: removed.length } };
    }
    const ins = sql.match(/^INSERT (OR IGNORE )?INTO ([a-z_][a-z0-9_]*) \(([^)]*)\) VALUES \(([^)]*)\)(?: ON CONFLICT\(([^)]*)\) DO UPDATE SET (.*))?$/i);
    if (ins) {
      const [, orIgnore, table, colsRaw, valsRaw, conflictRaw, updateRaw] = ins;
      const cols = colsRaw.split(",").map((c) => c.trim());
      const vals = splitTopLevel(valsRaw);
      let idx = 0;
      const row = {};
      cols.forEach((c, i) => {
        const lit = parseLiteral(vals[i]);
        row[c] = lit.placeholder ? args[idx++] : lit.value;
      });
      const rows = t(table);
      if (orIgnore) {
        const exists = findPk(table, row) >= 0;
        if (exists) return { __run: { changes: 0 } };
        rows.push(row);
        return { __run: { changes: 1 } };
      }
      if (conflictRaw) {
        const keyCols = conflictRaw.split(",").map((c) => c.trim());
        const existing = rows.find((r) => keyCols.every((k) => r[k] === row[k]));
        if (existing) {
          for (const assignment of updateRaw.split(",")) {
            const am = assignment.trim().match(/^([a-z_][a-z0-9_]*)\s*=\s*excluded\.([a-z_][a-z0-9_]*)$/i);
            if (!am) throw new Error("Unsupported ON CONFLICT assignment: " + assignment);
            existing[am[1]] = row[am[2]];
          }
          return { __run: { changes: 1 } };
        }
        rows.push(row);
        return { __run: { changes: 1 } };
      }
      rows.push(row);
      return { __run: { changes: 1 } };
    }
    const upd = sql.match(/^UPDATE ([a-z_][a-z0-9_]*) SET (.*?) WHERE (.*)$/i);
    if (upd) {
      const [, table, assignRaw, where] = upd;
      const assigns = splitTopLevel(assignRaw).map((a) => {
        const am = a.match(/^([a-z_][a-z0-9_]*)\s*=\s*(.+)$/i);
        if (!am) throw new Error("Unsupported UPDATE assignment: " + a);
        return { col: am[1], lit: parseLiteral(am[2]) };
      });
      const setArgCount = assigns.filter((a) => a.lit.placeholder).length;
      let vi = 0;
      const values = assigns.map((a) => (a.lit.placeholder ? args[vi++] : a.lit.value));
      let changed = 0;
      for (const row of t(table)) {
        if (!matchWhere(row, where, args, setArgCount).ok) continue;
        assigns.forEach((a, i) => { row[a.col] = values[i]; });
        changed++;
      }
      return { __run: { changes: changed } };
    }
    throw new Error("Unhandled SQL: " + sql);
  };

  const DB = {
    tables,
    prepare(rawSql) {
      const sql = normalize(rawSql);
      return {
        _args: [],
        bind(...args) { this._args = args; return this; },
        async run() {
          const out = executeFirst(sql, this._args);
          if (!out || !out.__run) throw new Error("Expected write statement: " + sql);
          return { meta: { changes: out.__run.changes }, changes: out.__run.changes };
        },
        async first() {
          const out = executeFirst(sql, this._args);
          if (Array.isArray(out)) return out[0] || null;
          return null;
        },
        async all() {
          const out = executeFirst(sql, this._args);
          return { results: Array.isArray(out) ? out : [] };
        }
      };
    }
  };
  return DB;
}

// ---------------------------------------------------------------- helpers

const b64u = (buf) => Buffer.from(buf).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const b64uDec = (s) => new Uint8Array(Buffer.from(s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4), "base64"));
const nowSec = () => Math.floor(Date.now() / 1000);
const JWT_SECRET = "worker-auth-test-secret-0123456789abcdef";

function freshEnv(DB, overrides = {}) {
  return {
    DB,
    JWT_SECRET,
    APPLE_CLIENT_ID: "com.lingxi.ime",
    APPLE_JWKS_JSON: JSON.stringify({ keys: [] }),
    ...overrides
  };
}

function makeRequester(env, ipTag = "a") {
  let counter = 0;
  return async function req(method, path, body = undefined, headers = {}) {
    const hdrs = { "Content-Type": "application/json", "CF-Connecting-IP": `203.0.113.${(ipTag.charCodeAt(0) + (++counter) % 200) % 250 + 1}` };
    for (const [k, v] of Object.entries(headers)) if (v !== undefined) hdrs[k] = v;
    const request = new Request("https://lingxi.example.workers.dev" + path, {
      method,
      headers: hdrs,
      body: body === undefined ? undefined : JSON.stringify(body)
    });
    const resp = await env.__worker.default.fetch(request, env);
    const text = await resp.text();
    let json = null;
    try { json = JSON.parse(text); } catch { /* html */ }
    return { status: resp.status, body: json, text, headers: resp.headers };
  };
}

async function loadApp() {
  const worker = await importWorker();
  return worker;
}

async function setup(overrides = {}) {
  const worker = await loadApp();
  const DB = createAuthD1();
  importCounter++;
  const env = freshEnv(DB, overrides);
  env.__worker = worker;
  const req = makeRequester(env, String.fromCharCode(97 + (importCounter % 26)));
  return { worker, DB, env, req };
}

function signHmacToken(payload, secret = JWT_SECRET) {
  const body = b64u(enc.encode(JSON.stringify(payload)));
  const sig = b64u(createHmac("sha256", secret).update(body).digest());
  return `lxt.${body}.${sig}`;
}

async function registerUser(req, email, password = "password123", deviceID = "dev-a") {
  const r = await req("POST", "/api/v1/auth/register", { email, username: email.split("@")[0], password, deviceID });
  assert.equal(r.status, 201, `register failed: ${r.status} ${r.text}`);
  return r.body;
}

async function generatePasskeyKeyPair() {
  const pair = await subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const spki = new Uint8Array(await subtle.exportKey("spki", pair.publicKey));
  return { pair, spkiB64: b64u(spki) };
}

async function webauthnAssertion(pair, rpId, kind, challenge, origin, { flags = 0x45, signCount = 1 } = {}) {
  const clientData = enc.encode(JSON.stringify({ type: kind, challenge, origin }));
  const rpHash = new Uint8Array(await subtle.digest("SHA-256", enc.encode(rpId)));
  const authData = new Uint8Array(37);
  authData.set(rpHash, 0);
  authData[32] = flags;
  new DataView(authData.buffer).setUint32(33, signCount, false);
  const clientHash = new Uint8Array(await subtle.digest("SHA-256", clientData));
  const signed = new Uint8Array(authData.length + clientHash.length);
  signed.set(authData, 0);
  signed.set(clientHash, authData.length);
  const sig = new Uint8Array(await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, signed));
  return {
    clientDataJSON: b64u(clientData),
    authenticatorData: b64u(authData),
    signature: b64u(sig)
  };
}

async function signAppleJwt(claims, kid = "kid-test") {
  const pair = await subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"]
  );
  const jwk = await subtle.exportKey("jwk", pair.publicKey);
  jwk.kid = kid;
  jwk.alg = "RS256";
  jwk.use = "sig";
  const header = b64u(enc.encode(JSON.stringify({ alg: "RS256", kid, typ: "JWT" })));
  const payload = b64u(enc.encode(JSON.stringify(claims)));
  const sig = await subtle.sign({ name: "RSASSA-PKCS1-v1_5" }, pair.privateKey, enc.encode(`${header}.${payload}`));
  return { jwt: `${header}.${payload}.${b64u(new Uint8Array(sig))}`, jwk };
}

// ================================================================ Apple identityToken

test("Apple 登录：未配置 APPLE_CLIENT_ID 时 fail-closed 503，且强制 aud + nonce sha256 绑定", async () => {
  const { env, req, DB } = await setup();
  const nonce = "apple-nonce-" + nodeCrypto.randomBytes(16).toString("hex");
  const nonceHash = nodeCrypto.createHash("sha256").update(nonce).digest("hex");
  const { jwt, jwk } = await signAppleJwt({
    iss: "https://appleid.apple.com",
    sub: "apple-sub-worker-1",
    aud: "com.lingxi.ime",
    nonce: nonceHash,
    iat: nowSec(),
    exp: nowSec() + 600
  });
  env.APPLE_JWKS_JSON = JSON.stringify({ keys: [jwk] });

  for (const missing of [undefined, "", "   "]) {
    const envNoAud = freshEnv(DB);
    if (missing === undefined) delete envNoAud.APPLE_CLIENT_ID;
    else envNoAud.APPLE_CLIENT_ID = missing;
    envNoAud.__worker = env.__worker;
    const r = await envNoAud.__worker.default.fetch(
      new Request("https://lingxi.example.workers.dev/api/v1/auth/apple", {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.201" },
        body: JSON.stringify({ identityToken: jwt, user: "apple-sub-worker-1", nonce })
      }),
      envNoAud
    );
    assert.equal(r.status, 503, "missing APPLE_CLIENT_ID must fail closed 503");
    assert.equal((await r.json()).error.code, "APPLE_CLIENT_ID_NOT_CONFIGURED");
  }

  // 缺少 nonce / 错误 nonce -> 401 INVALID_APPLE_TOKEN
  for (const body of [
    { identityToken: jwt, user: "apple-sub-worker-1" },
    { identityToken: jwt, user: "apple-sub-worker-1", nonce: "wrong-nonce" }
  ]) {
    const r = await req("POST", "/api/v1/auth/apple", body);
    assert.equal(r.status, 401, `nonce failure expected 401: ${r.text}`);
    assert.equal(r.body.error.code, "INVALID_APPLE_TOKEN");
  }

  // 正确 nonce（十六进制大小写不敏感）-> 200 并签发会话
  const upperJwt = await signAppleJwt({
    iss: "https://appleid.apple.com",
    sub: "apple-sub-worker-1",
    aud: "com.lingxi.ime",
    nonce: nonceHash.toUpperCase(),
    iat: nowSec(),
    exp: nowSec() + 600
  });
  env.APPLE_JWKS_JSON = JSON.stringify({ keys: [upperJwt.jwk] });
  const ok = await req("POST", "/api/v1/auth/apple", { identityToken: upperJwt.jwt, user: "apple-sub-worker-1", nonce });
  assert.equal(ok.status, 200, `valid Apple login failed: ${ok.status} ${ok.text}`);
  assert.ok(ok.body.accessToken && ok.body.refreshToken);

  // aud 不在逗号分隔白名单 -> 401
  env.APPLE_CLIENT_ID = "com.lingxi.ime,com.lingxi.ime.staging";
  const wrongAud = await signAppleJwt({
    iss: "https://appleid.apple.com",
    sub: "apple-sub-worker-1",
    aud: "com.evil.other",
    nonce: nonceHash,
    iat: nowSec(),
    exp: nowSec() + 600
  });
  env.APPLE_JWKS_JSON = JSON.stringify({ keys: [wrongAud.jwk] });
  const badAud = await req("POST", "/api/v1/auth/apple", { identityToken: wrongAud.jwt, user: "apple-sub-worker-1", nonce });
  assert.equal(badAud.status, 401);
  assert.equal(badAud.body.error.code, "INVALID_APPLE_TOKEN");
});

// ================================================================ Passkey register / verify / exchange

test("Passkey 注册 + PKCE 换码：只返回 authCode；exchange 返回带 issuer/audience/nonce 的会话，重放与错绑均失败", async () => {
  const { req } = await setup();
  const { pair, spkiB64 } = await generatePasskeyKeyPair();
  const state = b64u(nodeCrypto.randomBytes(32));
  const verifier = b64u(nodeCrypto.randomBytes(32));
  const codeChallenge = b64u(nodeCrypto.createHash("sha256").update(verifier).digest());
  const deviceID = "ios-passkey";
  const rpId = "lingxi.example.workers.dev";
  const origin = "https://lingxi.example.workers.dev";

  // 非法 challenge 参数 -> 400
  for (const bad of [
    { mode: "signup", state, codeChallenge, deviceID },
    { mode: "register", state: "short", codeChallenge, deviceID },
    { mode: "register", state, codeChallenge: "short", deviceID },
    { mode: "register", state, codeChallenge, deviceID: "bad device" },
    {}
  ]) {
    const r = await req("POST", "/api/v1/auth/passkey/challenge", bad);
    assert.equal(r.status, 400, `invalid challenge should be 400: ${JSON.stringify(bad)} -> ${r.text}`);
  }

  const ch = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
  assert.equal(ch.status, 200, ch.text);
  assert.equal(ch.body.expiresIn, 300);
  const assertion = await webauthnAssertion(pair, rpId, "webauthn.create", ch.body.challenge, origin, { flags: 0x45, signCount: 1 });
  const credID = "cred-worker-test-1";

  // 缺少 UV 位 -> 401；state/device 不匹配 -> 401
  for (const [label, overrides] of [
    ["missing_uv", { flags: 0x41 }],
    ["missing_up", { flags: 0x04 }]
  ]) {
    const c2 = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
    const badAssert = await webauthnAssertion(pair, rpId, "webauthn.create", c2.body.challenge, origin, overrides);
    const r = await req("POST", "/api/v1/auth/passkey/register", {
      challengeID: c2.body.challengeID, credentialID: credID, publicKeySPKI: spkiB64, username: "Owner",
      deviceID, state, ...badAssert
    });
    assert.equal(r.status, 401, `${label} expected 401: ${r.text}`);
    assert.equal(r.body.error.code, "INVALID_WEBAUTHN_ASSERTION");
  }
  for (const [label, patch] of [
    ["wrong_state", { state: b64u(nodeCrypto.randomBytes(32)) }],
    ["wrong_device", { deviceID: "other-device" }]
  ]) {
    const c3 = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
    const a = await webauthnAssertion(pair, rpId, "webauthn.create", c3.body.challenge, origin);
    const r = await req("POST", "/api/v1/auth/passkey/register", {
      challengeID: c3.body.challengeID, credentialID: credID, publicKeySPKI: spkiB64, username: "Owner",
      deviceID, state, ...a, ...patch
    });
    assert.equal(r.status, 401, `${label} expected 401: ${r.text}`);
    assert.equal(r.body.error.code, "INVALID_WEBAUTHN_ASSERTION");
  }

  const regCh = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
  const regAssert = await webauthnAssertion(pair, rpId, "webauthn.create", regCh.body.challenge, origin, { flags: 0x45, signCount: 3 });
  const regBody = {
    challengeID: regCh.body.challengeID, credentialID: credID, publicKeySPKI: spkiB64, username: "Owner",
    deviceID, state, ...regAssert
  };
  const reg = await req("POST", "/api/v1/auth/passkey/register", regBody);
  assert.equal(reg.status, 201, `register failed: ${reg.status} ${reg.text}`);
  assert.deepEqual(Object.keys(reg.body).sort(), ["authCode", "expiresIn", "state"]);
  assert.equal(reg.body.state, state);
  assert.equal(reg.body.expiresIn, 120);
  assert.match(reg.body.authCode, /^[A-Za-z0-9_-]{43}$/);
  for (const forbidden of ["accessToken", "refreshToken", "apiKey", "callbackPayload", "e2eeSalt"]) {
    assert.equal(reg.body[forbidden], undefined, `register must not leak ${forbidden}`);
  }

  // 重复 credentialID -> 409 CREDENTIAL_EXISTS
  const dupCh = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
  const dupAssert = await webauthnAssertion(pair, rpId, "webauthn.create", dupCh.body.challenge, origin);
  const dup = await req("POST", "/api/v1/auth/passkey/register", {
    challengeID: dupCh.body.challengeID, credentialID: credID, publicKeySPKI: spkiB64, username: "Attacker",
    deviceID, state, ...dupAssert
  });
  assert.equal(dup.status, 409);
  assert.equal(dup.body.error.code, "CREDENTIAL_EXISTS");

  // exchange 错绑均 401 AUTH_CODE_INVALID
  const exchangeBody = { code: reg.body.authCode, state, deviceID, codeVerifier: verifier };
  for (const [label, patch] of [
    ["wrong_state", { state: b64u(nodeCrypto.randomBytes(32)) }],
    ["wrong_device", { deviceID: "other-device" }],
    ["wrong_verifier", { codeVerifier: b64u(nodeCrypto.randomBytes(32)) }],
    ["forged_code", { code: b64u(nodeCrypto.randomBytes(32)) }]
  ]) {
    const r = await req("POST", "/api/v1/auth/passkey/exchange", { ...exchangeBody, ...patch });
    assert.equal(r.status, 401, `${label} expected 401: ${r.text}`);
    assert.equal(r.body.error.code, "AUTH_CODE_INVALID");
  }

  const ex = await req("POST", "/api/v1/auth/passkey/exchange", exchangeBody);
  assert.equal(ex.status, 200, `exchange failed: ${ex.status} ${ex.text}`);
  assert.equal(ex.body.issuer, "lingxi-cloud");
  assert.equal(ex.body.audience, "lingxi-ios-app");
  assert.equal(ex.body.nonce, state);
  assert.equal(ex.body.accountStatus, "active");
  assert.ok(ex.body.accessToken && ex.body.refreshToken && ex.body.userID);
  assert.equal(ex.body.apiKey, undefined);

  // 重放同一授权码失败
  const replay = await req("POST", "/api/v1/auth/passkey/exchange", exchangeBody);
  assert.equal(replay.status, 401);
  assert.equal(replay.body.error.code, "AUTH_CODE_INVALID");

  // 换出的 accessToken 可访问 /api/v1/me
  const me = await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${ex.body.accessToken}` });
  assert.equal(me.status, 200, me.text);
  assert.equal(me.body.user.userID, ex.body.userID);
});

test("Passkey 登录验证：UV 必填、signCount 必须递增、verify 仅返回 authCode 并可 exchange", async () => {
  const { req } = await setup();
  const { pair, spkiB64 } = await generatePasskeyKeyPair();
  const state = b64u(nodeCrypto.randomBytes(32));
  const verifier = b64u(nodeCrypto.randomBytes(32));
  const codeChallenge = b64u(nodeCrypto.createHash("sha256").update(verifier).digest());
  const deviceID = "ios-passkey-verify";
  const rpId = "lingxi.example.workers.dev";
  const origin = "https://lingxi.example.workers.dev";
  const credID = "cred-worker-test-verify";

  const regCh = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "register", state, codeChallenge, deviceID });
  const regAssert = await webauthnAssertion(pair, rpId, "webauthn.create", regCh.body.challenge, origin, { flags: 0x45, signCount: 10 });
  const reg = await req("POST", "/api/v1/auth/passkey/register", {
    challengeID: regCh.body.challengeID, credentialID: credID, publicKeySPKI: spkiB64, username: "Owner",
    deviceID, state, ...regAssert
  });
  assert.equal(reg.status, 201, reg.text);
  const regEx = await req("POST", "/api/v1/auth/passkey/exchange", { code: reg.body.authCode, state, deviceID, codeVerifier: verifier });
  assert.equal(regEx.status, 200, regEx.text);
  const userId = regEx.body.userID;

  async function loginVerify(overrides = {}) {
    const { flags = 0x05, signCount = 11, kind = "webauthn.get", originOverride = origin } = overrides;
    const ch = await req("POST", "/api/v1/auth/passkey/challenge", { mode: "login", state, codeChallenge, deviceID });
    assert.equal(ch.status, 200, ch.text);
    // flags 可能被覆盖为不带 UV/UP
    const assertion = await webauthnAssertion(pair, rpId, kind, ch.body.challenge, originOverride, { flags, signCount });
    return req("POST", "/api/v1/auth/passkey/verify", {
      challengeID: ch.body.challengeID, credentialID: credID, deviceID, state, ...assertion
    });
  }

  for (const [label, overrides, expected] of [
    ["wrong_type", { kind: "webauthn.create" }, "INVALID_WEBAUTHN_ASSERTION"],
    ["wrong_origin", { originOverride: "https://evil.example" }, "INVALID_WEBAUTHN_ASSERTION"],
    ["missing_up", { flags: 0x04 }, "INVALID_WEBAUTHN_ASSERTION"],
    ["missing_uv", { flags: 0x01 }, "INVALID_WEBAUTHN_ASSERTION"],
    ["signcount_same", { signCount: 10 }, "INVALID_WEBAUTHN_ASSERTION"],
    ["signcount_lower", { signCount: 9 }, "INVALID_WEBAUTHN_ASSERTION"]
  ]) {
    const r = await loginVerify(overrides);
    assert.equal(r.status, 401, `${label} expected 401: ${r.text}`);
    assert.equal(r.body.error.code, expected, label);
  }
  const stale = await loginVerify({ signCount: 10 });
  assert.match(stale.body.error.message, /signCount 未递增/);

  const ok = await loginVerify({ signCount: 11 });
  assert.equal(ok.status, 200, `valid assertion failed: ${ok.status} ${ok.text}`);
  assert.deepEqual(Object.keys(ok.body).sort(), ["authCode", "expiresIn", "state"]);
  assert.equal(ok.body.state, state);
  for (const forbidden of ["accessToken", "refreshToken", "apiKey", "callbackPayload"]) {
    assert.equal(ok.body[forbidden], undefined);
  }
  const ex = await req("POST", "/api/v1/auth/passkey/exchange", { code: ok.body.authCode, state, deviceID, codeVerifier: verifier });
  assert.equal(ex.status, 200, ex.text);
  assert.equal(ex.body.userID, userId);
  assert.equal(ex.body.issuer, "lingxi-cloud");
  assert.equal(ex.body.audience, "lingxi-ios-app");
  assert.equal(ex.body.nonce, state);
  assert.equal(ex.body.accountStatus, "active");

  // 已更新为 11：再提交 11 被拒，12 通过
  const same = await loginVerify({ signCount: 11 });
  assert.equal(same.status, 401);
  assert.equal(same.body.error.code, "INVALID_WEBAUTHN_ASSERTION");
  const next = await loginVerify({ signCount: 12 });
  assert.equal(next.status, 200, next.text);
});

// ================================================================ Sessions / logout / password change

test("会话 sid 校验：无 sid/吊销 sid 的 token 401；logout 仅吊销当前会话；logout-all 吊销全部；API-key logout 400", async () => {
  const { req } = await setup();
  const regA = await registerUser(req, "sess-a@lingxi.im", "password123", "dev-a");
  const loginB = await req("POST", "/api/v1/auth/login", { account: "sess-a@lingxi.im", password: "password123", deviceID: "dev-b" });
  assert.equal(loginB.status, 200, loginB.text);
  const regB = loginB.body;
  const bearerA = { Authorization: `Bearer ${regA.accessToken}` };
  const bearerB = { Authorization: `Bearer ${regB.accessToken}` };

  assert.equal((await req("GET", "/api/v1/me", undefined, bearerA)).status, 200);

  // 旧格式（无 sid）token 即使签名合法也必须 401
  const legacy = signHmacToken({ sub: regA.userID, dev: "dev-a", iat: nowSec(), exp: nowSec() + 3600 });
  assert.equal((await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${legacy}` })).status, 401, "legacy token without sid must be rejected");
  // 伪造 sid（auth_sessions 无对应行）→ 401
  const forged = signHmacToken({ sub: regA.userID, dev: "dev-a", sid: nodeCrypto.randomUUID(), iat: nowSec(), exp: nowSec() + 3600 });
  assert.equal((await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${forged}` })).status, 401);

  // API-key 认证无 sid -> logout 400 BAD_REQUEST
  const keyLogout = await req("POST", "/api/v1/auth/logout", {}, { "X-API-Key": regA.apiKey });
  assert.equal(keyLogout.status, 400, keyLogout.text);
  assert.equal(keyLogout.body.error.code, "BAD_REQUEST");

  // logout 只吊销当前会话
  const outA = await req("POST", "/api/v1/auth/logout", {}, bearerA);
  assert.equal(outA.status, 200, outA.text);
  assert.deepEqual(outA.body, { ok: true, revokedSessions: 1 });
  assert.equal((await req("GET", "/api/v1/me", undefined, bearerA)).status, 401, "logged-out bearer must be 401");
  assert.equal((await req("POST", "/api/v1/auth/refresh", { refreshToken: regA.refreshToken })).status, 401, "logged-out refresh must be 401");
  assert.equal((await req("GET", "/api/v1/me", undefined, bearerB)).status, 200, "other device must stay logged in");

  // logout-all 吊销另一设备
  const all = await req("POST", "/api/v1/auth/logout-all", {}, bearerB);
  assert.equal(all.status, 200, all.text);
  assert.equal(all.body.ok, true);
  assert.ok(all.body.revokedSessions >= 1);
  assert.equal((await req("GET", "/api/v1/me", undefined, bearerB)).status, 401, "logout-all must revoke other device bearer");
  assert.equal((await req("POST", "/api/v1/auth/refresh", { refreshToken: regB.refreshToken })).status, 401);

  // refresh 轮换后旧 access token 立即 401
  const loginC = await req("POST", "/api/v1/auth/login", { account: "sess-a@lingxi.im", password: "password123", deviceID: "dev-c" });
  assert.equal(loginC.status, 200);
  const ref = await req("POST", "/api/v1/auth/refresh", { refreshToken: loginC.body.refreshToken });
  assert.equal(ref.status, 200, ref.text);
  assert.equal((await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${loginC.body.accessToken}` })).status, 401);
  assert.equal((await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${ref.body.accessToken}` })).status, 200);
});

test("改密：缺少/错误当前密码 401 STEP_UP_REQUIRED；成功则吊销旧会话与旧 API Key 并轮换；rotateE2EESalt=false 保留盐", async () => {
  const { req } = await setup();
  const reg = await registerUser(req, "pw-worker@lingxi.im", "oldpassword123", "dev-pw");
  const bearer = { Authorization: `Bearer ${reg.accessToken}` };

  const missing = await req("POST", "/api/v1/auth/password/change", { newPassword: "newpassword123", rotateE2EESalt: true }, bearer);
  assert.equal(missing.status, 401, missing.text);
  assert.equal(missing.body.error.code, "STEP_UP_REQUIRED");
  const wrong = await req("POST", "/api/v1/auth/password/change", { currentPassword: "nope", newPassword: "newpassword123", rotateE2EESalt: true }, bearer);
  assert.equal(wrong.status, 401, wrong.text);
  assert.equal(wrong.body.error.code, "STEP_UP_REQUIRED");

  const weak = await req("POST", "/api/v1/auth/password/change", { currentPassword: "oldpassword123", newPassword: "short7!", rotateE2EESalt: false }, bearer);
  assert.equal(weak.status, 400, weak.text);
  assert.equal(weak.body.error.code, "WEAK_PASSWORD");

  const changed = await req("POST", "/api/v1/auth/password/change", {
    currentPassword: "oldpassword123", newPassword: "newpassword123", rotateE2EESalt: true
  }, bearer);
  assert.equal(changed.status, 200, changed.text);
  assert.equal(changed.body.ok, true);
  assert.equal(changed.body.sessionsRevoked, true);
  assert.equal(changed.body.e2eeSalt, changed.body.newE2eeSalt);
  assert.notEqual(changed.body.e2eeSalt, reg.e2eeSalt);
  assert.equal(typeof changed.body.rotatedAt, "string");
  assert.ok(changed.body.apiKey.startsWith("lx_live_"));
  assert.ok(changed.body.apiKeyPrefix);
  assert.notEqual(changed.body.apiKey, reg.apiKey);

  // 旧凭据全部立即失效
  assert.equal((await req("GET", "/api/v1/me", undefined, bearer)).status, 401, "old bearer must be revoked");
  assert.equal((await req("POST", "/api/v1/auth/refresh", { refreshToken: reg.refreshToken })).status, 401, "old refresh must be revoked");
  assert.equal((await req("GET", "/api/v1/me", undefined, { "X-API-Key": reg.apiKey })).status, 401, "old API key must be revoked");
  const newKeyMe = await req("GET", "/api/v1/me", undefined, { "X-API-Key": changed.body.apiKey });
  assert.equal(newKeyMe.status, 200, newKeyMe.text);
  assert.equal(newKeyMe.body.user.userID, reg.userID);
  assert.equal(newKeyMe.body.user.apiKeyPrefix, changed.body.apiKeyPrefix);

  // 旧密码登录失败，新密码成功
  assert.equal((await req("POST", "/api/v1/auth/login", { account: "pw-worker@lingxi.im", password: "oldpassword123" })).status, 401);
  const loginNew = await req("POST", "/api/v1/auth/login", { account: "pw-worker@lingxi.im", password: "newpassword123" });
  assert.equal(loginNew.status, 200, loginNew.text);
  const bearerNew = { Authorization: `Bearer ${loginNew.body.accessToken}` };

  // rotateE2EESalt=false 保留盐
  const saltBefore = loginNew.body.e2eeSalt;
  const keep = await req("POST", "/api/v1/auth/password/change", {
    currentPassword: "newpassword123", newPassword: "anotherpassword", rotateE2EESalt: false
  }, bearerNew);
  assert.equal(keep.status, 200, keep.text);
  assert.equal(keep.body.e2eeSalt, saltBefore, "rotateE2EESalt=false must keep existing e2eeSalt");
  assert.equal(keep.body.newE2eeSalt, saltBefore);
});

// ================================================================ Apple hardware key challenge-response

test("Apple Face ID 硬件密钥：必须使用一次性挑战 nonce，重放/错 nonce/错 challenge 均 401 INVALID_CHALLENGE", async () => {
  const { req } = await setup();
  const pair = await subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const rawPub = new Uint8Array(await subtle.exportKey("raw", pair.publicKey));
  const hardwareID = nodeCrypto.createHash("sha256").update(rawPub).digest("hex").slice(0, 32);
  const pubB64 = b64u(rawPub);

  for (const bad of ["hw_test_0123456789abcdef", "", "ABCDEF0123456789ABCDEF0123456789"]) {
    const r = await req("POST", "/api/v1/auth/apple-device/challenge", { hardwareID: bad });
    assert.equal(r.status, 400, `invalid hardwareID must be 400: ${bad} -> ${r.text}`);
  }
  const missing = await req("POST", "/api/v1/auth/apple-device", { hardwareID, username: "x" });
  assert.equal(missing.status, 400, missing.text);

  async function signPayload(ch, { nonce = ch.nonce, ts = nowSec() } = {}) {
    const msg = enc.encode(`lingxi-apple-device.v1|${hardwareID}|${nonce}|${ts}`);
    const sig = new Uint8Array(await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, msg));
    return {
      hardwareID, publicKeyRawB64: pubB64, signatureB64: b64u(sig), timestamp: ts,
      challengeID: ch.challengeID, nonce, username: "Apple 硬件用户", deviceID: "iphone-16-pro"
    };
  }

  const ch = await req("POST", "/api/v1/auth/apple-device/challenge", { hardwareID });
  assert.equal(ch.status, 200, ch.text);
  assert.deepEqual(Object.keys(ch.body).sort(), ["challengeID", "expiresAt", "nonce", "serverTime"]);
  assert.match(ch.body.nonce, /^[A-Za-z0-9_-]{43}$/);
  assert.ok(ch.body.expiresAt > nowSec());

  const payload = await signPayload(ch.body);
  const ok = await req("POST", "/api/v1/auth/apple-device", payload);
  assert.equal(ok.status, 200, `hardware login failed: ${ok.status} ${ok.text}`);
  assert.ok(ok.body.accessToken && ok.body.refreshToken);

  const replay = await req("POST", "/api/v1/auth/apple-device", payload);
  assert.equal(replay.status, 401, replay.text);
  assert.equal(replay.body.error.code, "INVALID_CHALLENGE");

  const ch2 = await req("POST", "/api/v1/auth/apple-device/challenge", { hardwareID });
  const badNonce = await req("POST", "/api/v1/auth/apple-device", await signPayload(ch2.body, { nonce: b64u(nodeCrypto.randomBytes(32)) }));
  assert.equal(badNonce.status, 401);
  assert.equal(badNonce.body.error.code, "INVALID_CHALLENGE");
  const badChallenge = await req("POST", "/api/v1/auth/apple-device", { ...(await signPayload(ch2.body)), challengeID: nodeCrypto.randomUUID() });
  assert.equal(badChallenge.status, 401);
  assert.equal(badChallenge.body.error.code, "INVALID_CHALLENGE");
  const stale = await req("POST", "/api/v1/auth/apple-device", await signPayload(ch2.body, { ts: nowSec() - 600 }));
  assert.equal(stale.status, 401);
  assert.equal(stale.body.error.code, "INVALID_CHALLENGE");
});

// ================================================================ /auth/apple-passkey page

test("通行密钥页面：缺失 state/code_challenge 显示错误且禁用按钮；合法参数只回调 code+state，CSP nonce 匹配", async () => {
  const { worker } = await setup();
  const fetchPage = (path) => worker.default.fetch(new Request("https://lingxi.example.workers.dev" + path), {});

  const bare = await fetchPage("/auth/apple-passkey");
  assert.equal(bare.status, 200);
  const bareHtml = await bare.text();
  assert.ok(bareHtml.includes("const CONFIG_OK = false;"), "missing state/code_challenge must disable register/login");
  assert.ok(bareHtml.includes('data-action="doRegister" disabled'));
  assert.ok(bareHtml.includes('data-action="doLogin" disabled'));
  assert.ok(!bareHtml.includes("lingxi://auth-callback?payload="));

  const state = b64u(nodeCrypto.randomBytes(32));
  const codeChallenge = b64u(nodeCrypto.randomBytes(32));
  const q = new URLSearchParams({ deviceID: "ios-passkey", state, code_challenge: codeChallenge, code_challenge_method: "S256" });
  const page = await fetchPage("/auth/apple-passkey?" + q.toString());
  assert.equal(page.status, 200);
  const html = await page.text();
  const csp = page.headers.get("Content-Security-Policy") || "";
  const scriptSrc = (csp.match(/(?:^|;)\s*script-src\s+([^;]+)/) || [])[1] || "";
  assert.ok(!scriptSrc.includes("'unsafe-inline'"), "script-src must not allow unsafe-inline");
  const cspNonce = (csp.match(/'nonce-([^']+)'/) || [])[1];
  const scriptTag = html.match(/<script([^>]*)>/);
  assert.ok(cspNonce && scriptTag && scriptTag[1].includes(`nonce="${cspNonce}"`), "inline script nonce must match CSP");
  assert.ok(html.includes(`const STATE = ${JSON.stringify(state)};`));
  assert.ok(html.includes(`const CODE_CHALLENGE = ${JSON.stringify(codeChallenge)};`));
  assert.ok(html.includes("const CONFIG_OK = true;"));
  assert.ok(html.includes("lingxi://auth-callback?code="), "callback must carry only the one-time code + state");
  assert.ok(html.includes("encodeURIComponent(out.authCode)") && html.includes("encodeURIComponent(out.state)"));
  assert.ok(!html.includes("callbackPayload"), "page must not reference base64 session payloads");
  assert.ok(!html.includes("payload="), "page must never put a session payload in the callback URL");
  assert.ok(!/onclick\s*=/.test(html), "page must not use inline event handlers");
});
