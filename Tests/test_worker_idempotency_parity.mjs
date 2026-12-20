// Cloudflare Worker P1-5 / P1-9 / P1-10 parity behavior tests (Node 20+, no external deps).
//
// Covers:
//   1. Idempotency-Key replay/conflict on analytics/consent routes (byte-identical replay,
//      no duplicate side effects, 409 IDEMPOTENCY_CONFLICT on body/endpoint mismatch, 400 on bad key);
//   2. typing-events / api-usage eventID dedupe (partial unique index semantics) and analytics
//      client timestamp clamping;
//   3. optional L3 HMAC request signature: partial headers / missing key / tampered / replay -> 401,
//      valid X-API-Key HMAC -> 200;
//   4. compliance export shape (devices, aiUsageLogs, no secret hashes) and atomic batch delete
//      (double delete -> 401);
//   5. seed-demo returns a random per-call demoPassword (no fixed literal in source);
//   6. b2b aggregate read path does not delete audit rows; scheduled() prunes them;
//   7. CORS_ORIGIN allowlist reflection and Idempotency-Key in allowed headers.
//
// Run: node --test Tests/test_worker_idempotency_parity.mjs

import test from "node:test";
import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";

const WORKER_URL = "https://lingxi.example.workers.dev";
const ADMIN_TOKEN = "parity-admin-token";
const API_KEY = "lx_live_test_idempotency_parity_key";
const sha256Hex = (s) => createHash("sha256").update(s).digest("hex");
const nowSec = () => Math.floor(Date.now() / 1000);

// ---------------------------------------------------------------- in-memory D1 stub

const PRIMARY_KEYS = {
  users: ["id"],
  devices: ["user_id", "id"],
  auth_sessions: ["token_id"],
  passkey_challenges: ["id"],
  passkey_credentials: ["cred_id"],
  auth_codes: ["code_hash"],
  device_challenges: ["id"],
  idempotency_keys: ["user_id", "idem_key"],
  sync_records: ["user_id", "namespace", "record_key"],
  sync_state: ["user_id", "device_id", "namespace"],
  consent_records: ["id"],
  user_typing_profiles: ["user_id"],
  api_clients: ["id"]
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

function createD1() {
  const tables = new Map();
  const counters = new Map();
  const t = (name) => {
    if (!tables.has(name)) tables.set(name, []);
    return tables.get(name);
  };
  const nextId = (table) => {
    const n = (counters.get(table) || 0) + 1;
    counters.set(table, n);
    return n;
  };
  const normalize = (sql) => sql.replace(/\s+/g, " ").trim();

  const executeFirst = (sql, args) => {
    if (/^(CREATE|ALTER)\b/i.test(sql)) return { __run: { changes: 0 } };
    if (sql === "INSERT INTO rate_limit_windows (bucket, window_start, count) VALUES (?, ?, 1) ON CONFLICT(bucket, window_start) DO UPDATE SET count = rate_limit_windows.count + 1 WHERE rate_limit_windows.count < ? RETURNING count") {
      const [bucket, windowStart, maxCalls] = args;
      let row = t("rate_limit_windows").find((r) => r.bucket === bucket && r.window_start === windowStart);
      if (!row) {
        row = { bucket, window_start: windowStart, count: 1 };
        t("rate_limit_windows").push(row);
        return [{ count: 1 }];
      }
      if (row.count < maxCalls) {
        row.count += 1;
        return [{ count: row.count }];
      }
      return [];
    }
    if (sql === "UPDATE api_clients SET call_count=call_count+1, billable_units=billable_units+1 WHERE id=?") {
      const row = t("api_clients").find((c) => c.id === args[0]);
      if (!row) return { __run: { changes: 0 } };
      row.call_count = (Number(row.call_count) || 0) + 1;
      row.billable_units = (Number(row.billable_units) || 0) + 1;
      return { __run: { changes: 1 } };
    }
    if (sql === "SELECT p.avg_cpm FROM user_typing_profiles p JOIN users u ON u.id = p.user_id WHERE u.analytics_opt_in = 1") {
      const optedIn = new Set(t("users").filter((u) => Number(u.analytics_opt_in) === 1).map((u) => u.id));
      return t("user_typing_profiles")
        .filter((p) => optedIn.has(p.user_id))
        .map((p) => ({ avg_cpm: Number(p.avg_cpm) || 0 }));
    }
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
      const keep = [];
      let removed = 0;
      for (const row of rows) {
        if (matchWhere(row, where, args, 0).ok) removed++;
        else keep.push(row);
      }
      rows.length = 0;
      rows.push(...keep);
      return { __run: { changes: removed } };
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
      if (["typing_habit_events", "ai_api_usage_logs", "b2b_audit_logs"].includes(table) && row.id === undefined) {
        row.id = nextId(table);
      }
      if (orIgnore) {
        if (table === "typing_habit_events" || table === "ai_api_usage_logs") {
          if (row.event_id !== null && row.event_id !== undefined) {
            const dup = rows.some((r) => r.user_id === row.user_id && r.event_id === row.event_id);
            if (dup) return { __run: { changes: 0 } };
          }
        } else {
          const pks = PRIMARY_KEYS[table] || [];
          if (pks.length && rows.some((r) => pks.every((k) => r[k] === row[k]))) return { __run: { changes: 0 } };
        }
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
    throw new Error("Unhandled SQL in D1 stub: " + sql);
  };

  const DB = {
    tables,
    prepare(rawSql) {
      const sql = normalize(rawSql);
      return {
        _sql: sql,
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
    },
    async batch(statements) {
      return statements.map((stmt) => {
        const out = executeFirst(stmt._sql, stmt._args);
        const changes = out && out.__run ? out.__run.changes : 0;
        return { meta: { changes }, changes };
      });
    }
  };
  return DB;
}

// ---------------------------------------------------------------- helpers

async function setup(envOverrides = {}) {
  const worker = await import("../CloudflareWorker/src/worker.js");
  const DB = createD1();
  const env = { DB, ADMIN_TOKEN, __worker: worker, ...envOverrides };
  let ipCounter = 0;
  async function req(method, path, body = undefined, headers = {}) {
    const hdrs = {
      "Content-Type": "application/json",
      "CF-Connecting-IP": `198.51.100.${(++ipCounter % 250) + 1}`,
      ...headers
    };
    const rawBody = body === undefined ? undefined : (typeof body === "string" ? body : JSON.stringify(body));
    const resp = await worker.default.fetch(
      new Request(WORKER_URL + path, { method, headers: hdrs, body: rawBody }),
      env
    );
    const text = await resp.text();
    let json = null;
    try { json = JSON.parse(text); } catch { /* non-json */ }
    return { status: resp.status, body: json, text, headers: resp.headers };
  }
  return { worker, DB, env, req };
}

function seedUser(DB, overrides = {}) {
  const user = {
    id: "u-parity",
    email: "parity@example.test",
    username: "parity",
    password_hash: "pbkdf2_sha256$1$deadbeef$secret-pw-hash",
    api_key_hash: sha256Hex(API_KEY),
    refresh_token_hash: "secret-refresh-hash",
    analytics_opt_in: 1,
    ...overrides
  };
  DB.tables.get("users") ? null : DB.tables.set("users", []);
  DB.tables.get("users").push(user);
  return user;
}

function tableRows(DB, name) {
  return DB.tables.get(name) || [];
}

function table(DB, name) {
  if (!DB.tables.has(name)) DB.tables.set(name, []);
  return DB.tables.get(name);
}

// ================================================================ idempotency

test("idempotency: replay returns identical response without duplicate side effects; mismatch -> 409", async () => {
  const { DB, req } = await setup();
  seedUser(DB);
  const auth = { "X-API-Key": API_KEY };

  const typingKey = "idem-typing-" + randomBytes(8).toString("hex");
  const typingBody = { events: [{ eventID: "evt-idem-1", durationSeconds: 20, committedChars: 60, committedWords: 20 }] };
  const r1 = await req("POST", "/api/v1/analytics/typing-events", typingBody, { ...auth, "Idempotency-Key": typingKey });
  assert.equal(r1.status, 200, r1.text);
  assert.equal(r1.body.ingested, 1);
  const r2 = await req("POST", "/api/v1/analytics/typing-events", typingBody, { ...auth, "Idempotency-Key": typingKey });
  assert.equal(r2.status, 200, r2.text);
  assert.equal(r2.text, r1.text, "idempotent replay must return byte-identical stored body");
  assert.equal(tableRows(DB, "typing_habit_events").length, 1, "replay must not insert a second typing event");
  const idemRows = tableRows(DB, "idempotency_keys");
  assert.equal(idemRows.length, 1);
  assert.equal(idemRows[0].endpoint, "/api/v1/analytics/typing-events");
  assert.equal(idemRows[0].request_hash, sha256Hex(JSON.stringify(typingBody)));
  assert.equal(idemRows[0].status, 200);

  // Same key, different body -> 409 IDEMPOTENCY_CONFLICT and no side effect.
  const conflict = await req(
    "POST",
    "/api/v1/analytics/typing-events",
    { events: [{ eventID: "evt-idem-2", durationSeconds: 20, committedChars: 61 }] },
    { ...auth, "Idempotency-Key": typingKey }
  );
  assert.equal(conflict.status, 409, conflict.text);
  assert.equal(conflict.body.error.code, "IDEMPOTENCY_CONFLICT");
  assert.equal(tableRows(DB, "typing_habit_events").length, 1);

  // Same key reused on another endpoint -> 409.
  const conflictEp = await req(
    "POST",
    "/api/v1/analytics/api-usage",
    { logs: [{ feature: "polish" }] },
    { ...auth, "Idempotency-Key": typingKey }
  );
  assert.equal(conflictEp.status, 409, conflictEp.text);
  assert.equal(conflictEp.body.error.code, "IDEMPOTENCY_CONFLICT");

  // api-usage replay.
  const usageKey = "idem-usage-" + randomBytes(8).toString("hex");
  const usageBody = { logs: [{ eventID: "use-idem-1", feature: "polish", provider: "gemini", inputChars: 10, outputChars: 20 }] };
  const u1 = await req("POST", "/api/v1/analytics/api-usage", usageBody, { ...auth, "Idempotency-Key": usageKey });
  assert.equal(u1.status, 200, u1.text);
  const u2 = await req("POST", "/api/v1/analytics/api-usage", usageBody, { ...auth, "Idempotency-Key": usageKey });
  assert.equal(u2.status, 200, u2.text);
  assert.equal(u2.text, u1.text);
  assert.equal(tableRows(DB, "ai_api_usage_logs").length, 1);

  // consent replay.
  const consentKey = "idem-consent-" + randomBytes(8).toString("hex");
  const consentBody = { scope: "typing_analytics", granted: true, policyVersion: "2026.11-v1" };
  const c1 = await req("POST", "/api/v1/compliance/consent", consentBody, { ...auth, "Idempotency-Key": consentKey });
  assert.equal(c1.status, 200, c1.text);
  const c2 = await req("POST", "/api/v1/compliance/consent", consentBody, { ...auth, "Idempotency-Key": consentKey });
  assert.equal(c2.status, 200, c2.text);
  assert.equal(c2.text, c1.text);
  assert.equal(tableRows(DB, "consent_records").length, 1);

  // Invalid key format -> 400 BAD_REQUEST.
  const badKey = await req("POST", "/api/v1/compliance/consent", consentBody, { ...auth, "Idempotency-Key": "short" });
  assert.equal(badKey.status, 400, badKey.text);
  assert.equal(badKey.body.error.code, "BAD_REQUEST");

  // Old clients without the header behave as before (two real inserts).
  const p1 = await req("POST", "/api/v1/analytics/typing-events", { events: [{ durationSeconds: 5, committedChars: 5 }] }, auth);
  const p2 = await req("POST", "/api/v1/analytics/typing-events", { events: [{ durationSeconds: 5, committedChars: 5 }] }, auth);
  assert.equal(p1.status, 200);
  assert.equal(p2.status, 200);
  assert.equal(tableRows(DB, "typing_habit_events").length, 3);
});

// ================================================================ eventID dedupe + timestamp clamp

test("eventID dedupe + analytics client timestamps are clamped", async () => {
  const { DB, req } = await setup();
  seedUser(DB);
  const auth = { "X-API-Key": API_KEY };
  const now = nowSec();

  const futureEvent = { eventID: "evt-dedupe-1", startedAt: now + 10 * 86400, durationSeconds: 10, committedChars: 30 };
  const a1 = await req("POST", "/api/v1/analytics/typing-events", { events: [futureEvent] }, auth);
  assert.equal(a1.status, 200, a1.text);
  assert.equal(a1.body.profile.totalSessions, 1);
  const a2 = await req("POST", "/api/v1/analytics/typing-events", { events: [futureEvent] }, auth);
  assert.equal(a2.status, 200, a2.text);
  assert.equal(a2.body.profile.totalSessions, 1, "duplicate eventID must be ignored");
  const events = tableRows(DB, "typing_habit_events");
  assert.equal(events.length, 1);
  assert.ok(events[0].started_at <= nowSec() + 1, "future startedAt must be clamped to server now");
  assert.ok(Math.abs(events[0].created_at - nowSec()) <= 2, "created_at must be server now");

  const oldEvent = { eventID: "evt-dedupe-old", startedAt: now - 30 * 86400, durationSeconds: 10, committedChars: 15 };
  const a3 = await req("POST", "/api/v1/analytics/typing-events", { events: [oldEvent] }, auth);
  assert.equal(a3.status, 200, a3.text);
  const oldRow = tableRows(DB, "typing_habit_events").find((e) => e.event_id === "evt-dedupe-old");
  assert.ok(oldRow.started_at >= now - 7 * 86400 - 2, "old startedAt must be clamped to now-7d");

  const usage = { eventID: "use-dedupe-1", feature: "polish", provider: "gemini", createdAt: now + 10 * 86400 };
  const u1 = await req("POST", "/api/v1/analytics/api-usage", { logs: [usage] }, auth);
  assert.equal(u1.status, 200, u1.text);
  const u2 = await req("POST", "/api/v1/analytics/api-usage", { logs: [usage] }, auth);
  assert.equal(u2.status, 200, u2.text);
  assert.equal(tableRows(DB, "ai_api_usage_logs").length, 1);
  assert.ok(tableRows(DB, "ai_api_usage_logs")[0].created_at <= nowSec() + 1, "future createdAt must be clamped");

  const bad = await req("POST", "/api/v1/analytics/typing-events", { events: [{ eventID: "bad event id!" }] }, auth);
  assert.equal(bad.status, 400, bad.text);
  assert.equal(bad.body.error.code, "BAD_REQUEST");
});

// ================================================================ L3 signature

test("L3 signature: partial/missing-key/tampered/replay rejected; valid X-API-Key HMAC accepted", async () => {
  const { DB, req } = await setup();
  seedUser(DB);
  const auth = { "X-API-Key": API_KEY };
  const rawBody = JSON.stringify({ events: [{ durationSeconds: 5, committedChars: 5 }] });

  // Partial L3 headers -> 401
  const partial = await req("POST", "/api/v1/analytics/typing-events", rawBody, {
    ...auth,
    "X-Lingxi-Timestamp": String(nowSec())
  });
  assert.equal(partial.status, 401, partial.text);
  assert.equal(partial.body.error.code, "INVALID_SIGNATURE_OR_REPLAY");

  // All three headers but no signing key (no X-API-Key / no env secret) -> 401 (no jwt_secret fallback)
  const noKey = await req("POST", "/api/v1/analytics/typing-events", rawBody, {
    "X-Lingxi-Timestamp": String(nowSec()),
    "X-Lingxi-Nonce": "nonce-" + randomBytes(8).toString("hex"),
    "X-Lingxi-Signature": "00".repeat(32)
  });
  assert.equal(noKey.status, 401, noKey.text);
  assert.equal(noKey.body.error.code, "INVALID_SIGNATURE_OR_REPLAY");

  // Tampered signature -> 401
  const ts = String(nowSec());
  const badNonce = "nonce-" + randomBytes(8).toString("hex");
  const badSig = await req("POST", "/api/v1/analytics/typing-events", rawBody, {
    ...auth,
    "X-Lingxi-Timestamp": ts,
    "X-Lingxi-Nonce": badNonce,
    "X-Lingxi-Signature": "ab".repeat(32)
  });
  assert.equal(badSig.status, 401, badSig.text);

  // Valid HMAC with X-API-Key -> 200
  const nonce = "nonce-" + randomBytes(8).toString("hex");
  const sig = createHmac("sha256", API_KEY).update(`${rawBody}|${ts}|${nonce}`).digest("hex");
  const signedHeaders = {
    ...auth,
    "X-Lingxi-Timestamp": ts,
    "X-Lingxi-Nonce": nonce,
    "X-Lingxi-Signature": sig
  };
  const ok = await req("POST", "/api/v1/analytics/typing-events", rawBody, signedHeaders);
  assert.equal(ok.status, 200, ok.text);

  // Replay of the same nonce -> 401
  const replay = await req("POST", "/api/v1/analytics/typing-events", rawBody, signedHeaders);
  assert.equal(replay.status, 401, replay.text);
  assert.equal(replay.body.error.code, "INVALID_SIGNATURE_OR_REPLAY");

  // Stale timestamp (>300s) -> 401
  const staleTs = String(nowSec() - 1000);
  const staleNonce = "nonce-" + randomBytes(8).toString("hex");
  const staleSig = createHmac("sha256", API_KEY).update(`${rawBody}|${staleTs}|${staleNonce}`).digest("hex");
  const stale = await req("POST", "/api/v1/analytics/typing-events", rawBody, {
    ...auth,
    "X-Lingxi-Timestamp": staleTs,
    "X-Lingxi-Nonce": staleNonce,
    "X-Lingxi-Signature": staleSig
  });
  assert.equal(stale.status, 401, stale.text);
});

// ================================================================ export / delete

test("export shape includes devices + aiUsageLogs and no secret hashes; delete is atomic and double delete 401", async () => {
  const { DB, req } = await setup();
  const user = seedUser(DB);
  const auth = { "X-API-Key": API_KEY };
  table(DB, "devices").push({ id: "dev-1", user_id: user.id, name: "iPhone", platform: "iOS", app_ver: "5.3.0", last_seen: 123 });
  table(DB, "sync_records").push({
    user_id: user.id, namespace: "settings", record_key: "main", ciphertext_b64: "AA==", nonce: "",
    lamport_ts: 5, device_id: "dev-1", tombstone: 0, schema_version: 1, server_seq: 1, updated_at: 100
  });
  table(DB, "consent_records").push({
    id: "c-1", user_id: user.id, scope: "typing_analytics", granted: 1, at: 50, ip: "127.0.0.1", policy_version: "2026.11-v1"
  });
  table(DB, "ai_api_usage_logs").push({
    id: 1, user_id: user.id, feature: "polish", provider: "gemini", target_lang: "英文", formal_tone: 0,
    input_chars: 10, output_chars: 20, latency_ms: 100, created_at: 60, event_id: "use-1"
  });
  // Create an idempotency row and an auth_codes row so delete cascade is exercised.
  const idemKey = "idem-del-" + randomBytes(8).toString("hex");
  const consentResp = await req(
    "POST",
    "/api/v1/compliance/consent",
    { scope: "typing_analytics", granted: true },
    { ...auth, "Idempotency-Key": idemKey }
  );
  assert.equal(consentResp.status, 200, consentResp.text);
  table(DB, "auth_codes").push({
    code_hash: "hash-1", user_id: user.id, state: "s", code_challenge: "c", device_id: "dev", mode: "login",
    expires_at: nowSec() + 100, used: 0, created_at: nowSec()
  });
  const exp = await req("GET", "/api/v1/compliance/export", undefined, auth);
  assert.equal(exp.status, 200, exp.text);
  for (const key of ["account", "user", "syncVaultCiphertext", "consentAuditTrail", "devices", "aiUsageLogs", "typingHabitAggregate", "typingProfile"]) {
    assert.ok(key in exp.body, `export missing ${key}`);
  }
  assert.equal(exp.body.devices.length, 1);
  assert.equal(exp.body.devices[0].id, "dev-1");
  assert.equal(exp.body.aiUsageLogs.length, 1);
  assert.equal(exp.body.aiUsageLogs[0].feature, "polish");
  assert.equal(exp.body.consentAuditTrail.length, 2, "seeded + newly recorded consent rows are exported");
  const rec = exp.body.syncVaultCiphertext[0];
  for (const field of ["namespace", "key", "record_key", "ciphertext", "lamportTS", "deviceID", "tombstone", "schemaVersion", "updatedAt"]) {
    assert.ok(field in rec, `sync entry missing ${field}`);
  }
  assert.equal(rec.key, rec.record_key);
  assert.equal(rec.ciphertext, "AA==");
  const serialized = exp.text;
  for (const forbidden of ["password_hash", "api_key_hash", "refresh_token_hash", user.password_hash, user.api_key_hash, user.refresh_token_hash]) {
    assert.ok(!serialized.includes(forbidden), `export must not include secret material: ${forbidden}`);
  }

  const del1 = await req("DELETE", "/api/v1/compliance/account", undefined, auth);
  assert.equal(del1.status, 200, del1.text);
  assert.equal(del1.body.deletedUserID, user.id);
  for (const table of ["auth_sessions", "auth_codes", "passkey_credentials", "sync_records", "sync_state", "typing_habit_events", "ai_api_usage_logs", "user_typing_profiles", "consent_records", "devices", "idempotency_keys"]) {
    assert.equal(tableRows(DB, table).filter((r) => r.user_id === user.id).length, 0, `delete cascade left rows in ${table}`);
  }
  assert.equal(tableRows(DB, "users").filter((u) => u.id === user.id).length, 0);
  assert.equal(tableRows(DB, "rate_limit_windows").filter((w) => String(w.bucket).endsWith(`:${user.id}`)).length, 0);
  const del2 = await req("DELETE", "/api/v1/compliance/account", undefined, auth);
  assert.equal(del2.status, 401, del2.text);
  assert.equal(del2.body.error.code, "UNAUTHORIZED");
});

// ================================================================ seed-demo

test("seed-demo returns a random per-call demoPassword (no fixed password literal)", async () => {
  const workerSrc = readFileSync(new URL("../CloudflareWorker/src/worker.js", import.meta.url), "utf8");
  const serverSrc = readFileSync(new URL("../Server/lingxi_server.py", import.meta.url), "utf8");
  assert.ok(!workerSrc.includes("lingxi2026"), "worker.js must not contain fixed seed-demo password");
  assert.ok(!workerSrc.includes("lingxi-demo-2026"), "worker.js must not contain fixed seed-demo password");
  assert.ok(!serverSrc.includes("lingxi-demo-2026"), "lingxi_server.py must not contain fixed seed-demo password");
  assert.ok(workerSrc.includes("demoPassword") && serverSrc.includes("demoPassword"));

  const { DB, req } = await setup();
  const admin = { "X-Admin-Token": ADMIN_TOKEN };
  const r1 = await req("POST", "/api/v1/dashboard/seed-demo", {}, admin);
  assert.equal(r1.status, 200, r1.text);
  assert.equal(typeof r1.body.demoPassword, "string");
  assert.ok(r1.body.demoPassword.length >= 16);
  assert.notEqual(r1.body.demoPassword, "lingxi2026");
  const r2 = await req("POST", "/api/v1/dashboard/seed-demo", {}, admin);
  assert.equal(r2.status, 200, r2.text);
  assert.notEqual(r1.body.demoPassword, r2.body.demoPassword, "each seed call must generate a fresh password");
  const demoUser = tableRows(DB, "users").find((u) => u.email === "demo@lingxi.ime");
  assert.ok(demoUser, "seed-demo must create demo user");
  assert.ok(String(demoUser.password_hash).startsWith("pbkdf2_sha256$"));
  assert.ok(!String(demoUser.password_hash).includes("lingxi2026"));
});

// ================================================================ b2b audit retention

test("b2b aggregate does not delete audit rows; scheduled() prunes >180d rows", async () => {
  const { worker, DB, env, req } = await setup();
  const oldTs = nowSec() - 400 * 86400;
  const serviceKey = "lxb_live_test_audit_key";
  table(DB, "api_clients").push({
    id: "cli-1", org: "AuditOrg", key_hash: sha256Hex(serviceKey), key_prefix: "lxb_live_test...",
    scopes: "profile:read,aggregate:read", rate_limit: 100, call_count: 0, billable_units: 0, created_at: oldTs
  });
  table(DB, "b2b_audit_logs").push({
    id: 1, client_id: "cli-1", org: "AuditOrg", endpoint: "/api/v1/b2b/aggregate-profiles",
    target_user_id: "aggregate", scope_used: "aggregate:read", ip: "127.0.0.1", status_code: 200, created_at: oldTs
  });
  const agg = await req("GET", "/api/v1/b2b/aggregate-profiles", undefined, { "X-Service-Key": serviceKey });
  assert.equal(agg.status, 200, agg.text);
  assert.equal(agg.body.auditLogged, true);
  assert.ok(
    tableRows(DB, "b2b_audit_logs").some((r) => r.created_at === oldTs),
    "aggregate read path must not delete historical audit rows"
  );
  const waits = [];
  await worker.default.scheduled({}, env, { waitUntil: (p) => waits.push(p) });
  await Promise.all(waits);
  assert.ok(
    !tableRows(DB, "b2b_audit_logs").some((r) => r.created_at === oldTs),
    "scheduled() must prune audit rows older than 180 days"
  );
});

// ================================================================ CORS

test("CORS: env.CORS_ORIGIN allowlist reflects allowed origins only; default stays *; Idempotency-Key allowed", async () => {
  const { req } = await setup();
  const pre = await req("OPTIONS", "/api/v1/analytics/typing-events", undefined, { Origin: "https://app.example" });
  assert.equal(pre.status, 204);
  assert.equal(pre.headers.get("access-control-allow-origin"), "*");
  assert.ok((pre.headers.get("access-control-allow-headers") || "").includes("Idempotency-Key"));

  const { req: req2 } = await setup({ CORS_ORIGIN: "https://a.example, https://b.example" });
  const allowed = await req2("GET", "/api/v1/health", undefined, { Origin: "https://a.example" });
  assert.equal(allowed.status, 200);
  assert.equal(allowed.headers.get("access-control-allow-origin"), "https://a.example");
  const denied = await req2("GET", "/api/v1/health", undefined, { Origin: "https://evil.example" });
  assert.equal(denied.status, 200);
  assert.equal(denied.headers.get("access-control-allow-origin"), null, "must never reflect arbitrary Origin");
  assert.equal(denied.headers.get("access-control-allow-credentials"), null);
});

test("L3 anti-poisoning, Bearer lx_live_ parity, and malformed packId 400", async () => {
  const { DB, req } = await setup();
  const user = seedUser(DB, { id: "u-l3-parity", email: "l3parity@lingxi.test" });

  // Bearer lx_live_ should authenticate /api/v1/me identically to X-API-Key
  const meByBearerKey = await req("GET", "/api/v1/me", undefined, { Authorization: `Bearer ${API_KEY}` });
  assert.equal(meByBearerKey.status, 200, meByBearerKey.text);
  assert.equal(meByBearerKey.body.user.userID, user.id);

  // Forged L3 signature with nonce must NOT poison the nonce for a subsequent valid request
  const bodyObj = { scope: "typing_analytics", granted: true };
  const rawBody = JSON.stringify(bodyObj);
  const ts = String(nowSec());
  const nonce = `antipoison_${randomBytes(6).toString("hex")}`;
  const forged = await req("POST", "/api/v1/compliance/consent", bodyObj, {
    "X-API-Key": API_KEY,
    "X-Lingxi-Timestamp": ts,
    "X-Lingxi-Nonce": nonce,
    "X-Lingxi-Signature": "0".repeat(64)
  });
  assert.equal(forged.status, 401);

  const validSig = createHmac("sha256", API_KEY).update(`${rawBody}|${ts}|${nonce}`).digest("hex");
  const valid = await req("POST", "/api/v1/compliance/consent", bodyObj, {
    "X-API-Key": API_KEY,
    "X-Lingxi-Timestamp": ts,
    "X-Lingxi-Nonce": nonce,
    "X-Lingxi-Signature": validSig
  });
  assert.equal(valid.status, 200, `forged attempt must not poison valid nonce: ${valid.text}`);

  // Replay of valid nonce must now be rejected
  const replay = await req("POST", "/api/v1/compliance/consent", bodyObj, {
    "X-API-Key": API_KEY,
    "X-Lingxi-Timestamp": ts,
    "X-Lingxi-Nonce": nonce,
    "X-Lingxi-Signature": validSig
  });
  assert.equal(replay.status, 401);

  // Malformed percent encoding in packId must return 400 instead of 500
  const badPack = await req("DELETE", "/api/v1/community/packs/%E0%A4%A", undefined, { "X-Admin-Token": ADMIN_TOKEN });
  assert.equal(badPack.status, 400);
});
