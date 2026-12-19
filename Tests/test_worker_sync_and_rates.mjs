// Cloudflare Worker P1-1 / P1-8 backend behavior tests (Node 20, no external deps).
//
// Covers:
//   1. POST /api/v1/sync/push: single-statement atomic UPSERT allocates unique server_seq inline,
//      applies LWW (lamportTS, deviceID >=), returns conflicts with serverRecord, rejects invalid
//      entries with 400 BAD_REQUEST + rejected indices (no partial apply, no skipped-as-accepted);
//   2. Analytics routes: DB-backed fixed-window rate limits (typing-events 120/3600, api-usage
//      120/3600, lexicon-habits 30/3600) return 429 RATE_LIMITED + Retry-After; consent remains
//      fail-closed before consuming quota; scheduled() purges expired windows;
//   3. B2B: POST /api/v1/b2b/clients persists clamped rateLimit (1..1000), aggregate-profiles
//      honors api_clients.rate_limit per client and audits 429 without billing a unit;
//   4. lexicon-habits caps: words <= 200, each word <= 64 chars, domainScores <= 50 keys.
//
// Run: node --test Tests/test_worker_sync_and_rates.mjs

import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";

const WORKER_URL = "https://lingxi.example.workers.dev";
const ADMIN_TOKEN = "sync-rate-admin-token";
const API_KEY = "lx_live_test_sync_rates_key";
const sha256Hex = (s) => createHash("sha256").update(s).digest("hex");

// ---------------------------------------------------------------- in-memory D1 stub

function createD1() {
  const tables = {
    users: [],
    sync_records: [],
    rate_limit_windows: [],
    typing_habit_events: [],
    ai_api_usage_logs: [],
    user_typing_profiles: [],
    api_clients: [],
    b2b_audit_logs: [],
    clipboard_relays_v2: []
  };
  const norm = (sql) => sql.replace(/\s+/g, " ").trim();

  function exec(rawSql, args) {
    const sql = norm(rawSql);

    if (sql === "SELECT * FROM users WHERE api_key_hash = ?") {
      const row = tables.users.find((u) => u.api_key_hash === args[0]);
      return { rows: row ? [{ ...row }] : [], changes: 0 };
    }

    // Atomic sync upsert: inline MAX(server_seq)+1 and conditional LWW ON CONFLICT DO UPDATE WHERE.
    if (sql.startsWith("INSERT INTO sync_records")) {
      const [uid, ns, key, ct, nonce, lt, dev, tb, sv, uid2, now] = args;
      if (uid !== uid2) throw new Error("sync upsert user mismatch");
      const maxSeq = tables.sync_records
        .filter((r) => r.user_id === uid)
        .reduce((m, r) => Math.max(m, r.server_seq), 0);
      const existing = tables.sync_records.find(
        (r) => r.user_id === uid && r.namespace === ns && r.record_key === key
      );
      if (!existing) {
        tables.sync_records.push({
          user_id: uid, namespace: ns, record_key: key, ciphertext_b64: ct, nonce,
          lamport_ts: lt, device_id: dev, tombstone: tb, schema_version: sv,
          server_seq: maxSeq + 1, updated_at: now
        });
        return { rows: [], changes: 1 };
      }
      const wins = lt > existing.lamport_ts || (lt === existing.lamport_ts && dev >= existing.device_id);
      if (!wins) return { rows: [], changes: 0 };
      Object.assign(existing, {
        ciphertext_b64: ct, nonce, lamport_ts: lt, device_id: dev,
        tombstone: tb, schema_version: sv, server_seq: maxSeq + 1, updated_at: now
      });
      return { rows: [], changes: 1 };
    }
    if (sql === "SELECT * FROM sync_records WHERE user_id=? AND namespace=? AND record_key=?") {
      const row = tables.sync_records.find(
        (r) => r.user_id === args[0] && r.namespace === args[1] && r.record_key === args[2]
      );
      return { rows: row ? [{ ...row }] : [], changes: 0 };
    }

    // Atomic fixed-window rate limit upsert with conditional increment + RETURNING count.
    if (sql.startsWith("INSERT INTO rate_limit_windows")) {
      const [bucket, windowStart, maxCalls] = args;
      let row = tables.rate_limit_windows.find((r) => r.bucket === bucket && r.window_start === windowStart);
      if (!row) {
        row = { bucket, window_start: windowStart, count: 1 };
        tables.rate_limit_windows.push(row);
        return { rows: [{ count: 1 }], changes: 1 };
      }
      if (row.count < maxCalls) {
        row.count += 1;
        return { rows: [{ count: row.count }], changes: 1 };
      }
      return { rows: [], changes: 0 };
    }
    if (sql === "DELETE FROM rate_limit_windows WHERE window_start < ?") {
      const cutoff = args[0];
      const before = tables.rate_limit_windows.length;
      tables.rate_limit_windows = tables.rate_limit_windows.filter((r) => r.window_start >= cutoff);
      return { rows: [], changes: before - tables.rate_limit_windows.length };
    }
    if (sql === "DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?") {
      return { rows: [], changes: 0 };
    }

    if (sql === "SELECT * FROM typing_habit_events WHERE user_id = ? ORDER BY started_at DESC LIMIT 500") {
      return { rows: tables.typing_habit_events.filter((r) => r.user_id === args[0]), changes: 0 };
    }
    if (sql === "SELECT * FROM ai_api_usage_logs WHERE user_id = ? ORDER BY created_at DESC LIMIT 300") {
      return { rows: tables.ai_api_usage_logs.filter((r) => r.user_id === args[0]), changes: 0 };
    }
    if (sql === "SELECT domain_affinity_json FROM user_typing_profiles WHERE user_id = ?") {
      const row = tables.user_typing_profiles.find((r) => r.user_id === args[0]);
      return { rows: row ? [{ domain_affinity_json: row.domain_affinity_json ?? null }] : [], changes: 0 };
    }
    if (sql.startsWith("INSERT INTO user_typing_profiles")) {
      const uid = args[0];
      let row = tables.user_typing_profiles.find((r) => r.user_id === uid);
      if (!row) {
        row = { user_id: uid, avg_cpm: 0, domain_affinity_json: null };
        tables.user_typing_profiles.push(row);
      }
      row.avg_cpm = Number(args[5]) || 0;
      return { rows: [], changes: 1 };
    }
    if (sql.startsWith("UPDATE user_typing_profiles SET domain_affinity_json=?")) {
      const [json, now, uid] = args;
      const row = tables.user_typing_profiles.find((r) => r.user_id === uid);
      if (row) {
        row.domain_affinity_json = json;
        row.updated_at = now;
      }
      return { rows: [], changes: row ? 1 : 0 };
    }

    if (sql.startsWith("INSERT INTO api_clients")) {
      const [id, org, key_hash, key_prefix, scopes, rate_limit, created_at] = args;
      tables.api_clients.push({
        id, org, key_hash, key_prefix, scopes, rate_limit,
        call_count: 0, billable_units: 0, created_at
      });
      return { rows: [], changes: 1 };
    }
    if (sql === "SELECT * FROM api_clients WHERE key_hash=?") {
      const row = tables.api_clients.find((c) => c.key_hash === args[0]);
      return { rows: row ? [{ ...row }] : [], changes: 0 };
    }
    if (sql === "DELETE FROM b2b_audit_logs WHERE created_at < ?") {
      const cutoff = args[0];
      const before = tables.b2b_audit_logs.length;
      tables.b2b_audit_logs = tables.b2b_audit_logs.filter((r) => r.created_at >= cutoff);
      return { rows: [], changes: before - tables.b2b_audit_logs.length };
    }
    if (sql === "UPDATE api_clients SET call_count=call_count+1, billable_units=billable_units+1 WHERE id=?") {
      const row = tables.api_clients.find((c) => c.id === args[0]);
      if (!row) return { rows: [], changes: 0 };
      row.call_count += 1;
      row.billable_units += 1;
      return { rows: [], changes: 1 };
    }
    if (sql.startsWith("INSERT INTO b2b_audit_logs")) {
      const statusMatch = sql.match(/,\s*(\d{3}),\s*\?\)\s*$/);
      const [client_id, org, scope_used, ip, created_at] = args;
      tables.b2b_audit_logs.push({
        client_id, org, scope_used, ip,
        status_code: statusMatch ? Number(statusMatch[1]) : 0,
        created_at
      });
      return { rows: [], changes: 1 };
    }
    if (sql === "SELECT p.avg_cpm FROM user_typing_profiles p JOIN users u ON u.id = p.user_id WHERE u.analytics_opt_in = 1") {
      const optedIn = new Set(tables.users.filter((u) => Number(u.analytics_opt_in) === 1).map((u) => u.id));
      const rows = tables.user_typing_profiles
        .filter((p) => optedIn.has(p.user_id))
        .map((p) => ({ avg_cpm: Number(p.avg_cpm) || 0 }));
      return { rows, changes: 0 };
    }

    throw new Error("Unhandled SQL in D1 stub: " + sql);
  }

  const DB = {
    tables,
    prepare(rawSql) {
      const sql = norm(rawSql);
      return {
        _args: [],
        bind(...args) { this._args = args; return this; },
        async run() {
          const out = exec(sql, this._args);
          return { meta: { changes: out.changes }, changes: out.changes };
        },
        async first() {
          const out = exec(sql, this._args);
          return out.rows[0] || null;
        },
        async all() {
          const out = exec(sql, this._args);
          return { results: out.rows };
        }
      };
    }
  };
  return DB;
}

// ---------------------------------------------------------------- helpers

async function setup() {
  const worker = await import("../CloudflareWorker/src/worker.js");
  const DB = createD1();
  const env = { DB, ADMIN_TOKEN, __worker: worker };
  let ipCounter = 0;
  async function req(method, path, body = undefined, headers = {}) {
    const hdrs = {
      "Content-Type": "application/json",
      "CF-Connecting-IP": `198.51.100.${(++ipCounter % 250) + 1}`,
      ...headers
    };
    const resp = await worker.default.fetch(
      new Request(WORKER_URL + path, {
        method,
        headers: hdrs,
        body: body === undefined ? undefined : JSON.stringify(body)
      }),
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
    id: "u-test",
    email: "u-test@example.test",
    username: "u-test",
    api_key_hash: sha256Hex(API_KEY),
    analytics_opt_in: 1,
    ...overrides
  };
  DB.tables.users.push(user);
  return user;
}

async function withFixedClock(fn) {
  const realNow = Date.now;
  Date.now = () => 1_800_000_000_000;
  try {
    return await fn();
  } finally {
    Date.now = realNow;
  }
}

// ================================================================ sync push

test("sync push: atomic LWW upsert, unique server_seq, conflict serverRecord and validation", async () => {
  const { DB, req } = await setup();
  seedUser(DB);
  const auth = { "X-API-Key": API_KEY };
  const push = (changes) => req("POST", "/api/v1/sync/push", { changes }, auth);

  // Legacy fixture "AA==" accepted (no LXE prefix requirement).
  let r = await push([{ namespace: "settings", key: "k1", ciphertext: "AA==", lamportTS: 5, deviceID: "dev-a", schemaVersion: 1 }]);
  assert.equal(r.status, 200, r.text);
  assert.deepEqual(r.body, { accepted: 1, conflicts: [] });

  // Lower lamportTS loses -> conflict returns current server record, no seq consumed.
  r = await push([{ namespace: "settings", key: "k1", ciphertext: "bG9zdA==", lamportTS: 4, deviceID: "dev-z" }]);
  assert.equal(r.status, 200, r.text);
  assert.equal(r.body.accepted, 0);
  assert.equal(r.body.conflicts.length, 1);
  assert.equal(r.body.conflicts[0].key, "k1");
  assert.deepEqual(r.body.conflicts[0].serverRecord, {
    namespace: "settings",
    key: "k1",
    ciphertext: "AA==",
    lamportTS: 5,
    deviceID: "dev-a",
    tombstone: false,
    schemaVersion: 1
  });

  // Equal lamportTS: lexicographically smaller deviceID loses, equal/larger wins.
  r = await push([{ namespace: "settings", key: "k1", ciphertext: "bG9zdA==", lamportTS: 5, deviceID: "dev-0" }]);
  assert.equal(r.body.accepted, 0);
  assert.equal(r.body.conflicts.length, 1);
  r = await push([{ namespace: "settings", key: "k1", ciphertext: "d2luMQ==", lamportTS: 5, deviceID: "dev-a" }]);
  assert.equal(r.body.accepted, 1);
  assert.deepEqual(r.body.conflicts, []);
  r = await push([{ namespace: "settings", key: "k1", ciphertext: "d2luMg==", lamportTS: 6, deviceID: "dev-0" }]);
  assert.equal(r.body.accepted, 1);
  r = await push([{ namespace: "settings", key: "k1", ciphertext: "d2luMw==", lamportTS: 7, deviceID: "dev-0" }]);
  assert.equal(r.body.accepted, 1);
  r = await push([{ namespace: "settings", key: "k2", ciphertext: "AA==", lamportTS: 1, deviceID: "dev-a", tombstone: true }]);
  assert.equal(r.body.accepted, 1);

  const k1 = DB.tables.sync_records.find((x) => x.record_key === "k1");
  const k2 = DB.tables.sync_records.find((x) => x.record_key === "k2");
  assert.equal(k1.ciphertext_b64, "d2luMw==");
  assert.equal(k1.lamport_ts, 7);
  assert.equal(k1.server_seq, 4, "each accepted LWW update allocates the next inline server_seq");
  assert.equal(k2.server_seq, 5);
  assert.equal(k2.tombstone, 1);
  const seqs = DB.tables.sync_records.map((x) => x.server_seq);
  assert.equal(new Set(seqs).size, seqs.length, "server_seq must be unique");

  // Legacy LXE1 ciphertext remains accepted.
  r = await push([{ namespace: "settings", key: "legacy", ciphertext: "LXE1legacy", lamportTS: 1, deviceID: "dev-a" }]);
  assert.equal(r.status, 200);
  assert.equal(r.body.accepted, 1);

  // Invalid entries -> 400 BAD_REQUEST with rejected index; valid sibling entry must NOT be applied.
  const before = DB.tables.sync_records.length;
  r = await push([
    { namespace: "settings", key: "valid-but-rejected", ciphertext: "AA==", lamportTS: 1 },
    { namespace: "", key: "bad", ciphertext: "AA==", lamportTS: 1 }
  ]);
  assert.equal(r.status, 400, r.text);
  assert.equal(r.body.error.code, "BAD_REQUEST");
  assert.ok(Array.isArray(r.body.error.rejected));
  assert.equal(r.body.error.rejected[0].index, 1);
  assert.equal(DB.tables.sync_records.length, before, "invalid batch must not partially apply");
  assert.equal(r.body.accepted, undefined, "invalid batch must not report accepted");

  for (const bad of [
    { namespace: "settings", key: "", ciphertext: "AA==", lamportTS: 1 },
    { namespace: "settings", key: "k", ciphertext: 123, lamportTS: 1 },
    { namespace: "settings", key: "k", ciphertext: "AA==", lamportTS: -1 },
    { namespace: "settings", key: "k", ciphertext: "AA==", lamportTS: 1.5 },
    { namespace: "settings", key: "k", ciphertext: "AA==", lamportTS: 1, schemaVersion: 0 },
    { namespace: "n".repeat(65), key: "k", ciphertext: "AA==", lamportTS: 1 },
    { namespace: "settings", key: "k".repeat(257), ciphertext: "AA==", lamportTS: 1 }
  ]) {
    const res = await push([bad]);
    assert.equal(res.status, 400, `expected 400 for ${JSON.stringify(bad)}: ${res.text}`);
    assert.equal(res.body.error.code, "BAD_REQUEST");
  }

  r = await push(Array.from({ length: 201 }, (_, i) => ({ namespace: "settings", key: `b${i}`, ciphertext: "AA==", lamportTS: 1 })));
  assert.equal(r.status, 400);
  assert.equal(r.body.error.code, "BATCH_TOO_LARGE");
});

// ================================================================ analytics rate limits

test("analytics: DB-backed rate limits return 429 RATE_LIMITED + Retry-After; scheduled purges expired windows", async () => {
  await withFixedClock(async () => {
    const { worker, DB, env, req } = await setup();
    seedUser(DB);
    const auth = { "X-API-Key": API_KEY };
    const cases = [
      ["/api/v1/analytics/typing-events", { events: Array.from({ length: 101 }, () => ({})) }, 120],
      ["/api/v1/analytics/api-usage", { logs: Array.from({ length: 101 }, () => ({ feature: "polish" })) }, 120],
      ["/api/v1/analytics/lexicon-habits", { words: Array.from({ length: 201 }, () => "w") }, 30]
    ];
    for (const [path, body, limit] of cases) {
      for (let i = 0; i < limit; i++) {
        const r = await req("POST", path, body, auth);
        assert.equal(r.status, 400, `${path} call ${i + 1} should pass rate limit then hit batch cap: ${r.status} ${r.text}`);
        assert.equal(r.body.error.code, "BATCH_TOO_LARGE");
      }
      const limited = await req("POST", path, body, auth);
      assert.equal(limited.status, 429, `${path} call ${limit + 1} must be 429: ${limited.text}`);
      assert.equal(limited.body.error.code, "RATE_LIMITED");
      const retry = Number(limited.headers.get("Retry-After"));
      assert.ok(Number.isInteger(retry) && retry >= 1 && retry <= 3600, `invalid Retry-After: ${limited.headers.get("Retry-After")}`);
    }
    const counts = new Map(DB.tables.rate_limit_windows.map((w) => [w.bucket, w.count]));
    assert.equal(counts.get("analytics:typing-events:u-test"), 120);
    assert.equal(counts.get("analytics:api-usage:u-test"), 120);
    assert.equal(counts.get("analytics:lexicon-habits:u-test"), 30);

    // Consent remains fail-closed before consuming quota.
    seedUser(DB, { id: "u-noconsent", api_key_hash: sha256Hex("lx_live_noconsent"), analytics_opt_in: 0 });
    const noConsent = await req("POST", "/api/v1/analytics/lexicon-habits", { words: [] }, { "X-API-Key": "lx_live_noconsent" });
    assert.equal(noConsent.status, 403, noConsent.text);
    assert.equal(noConsent.body.error.code, "CONSENT_REQUIRED");
    assert.ok(!DB.tables.rate_limit_windows.some((w) => w.bucket.endsWith(":u-noconsent")));

    // scheduled() removes expired windows and keeps current ones.
    DB.tables.rate_limit_windows.push({ bucket: "expired:bucket", window_start: 1, count: 5 });
    const waits = [];
    await worker.default.scheduled({}, env, { waitUntil: (p) => waits.push(p) });
    await Promise.all(waits);
    assert.ok(!DB.tables.rate_limit_windows.some((w) => w.bucket === "expired:bucket"), "scheduled() must purge expired windows");
    assert.equal(DB.tables.rate_limit_windows.length, 3, "current windows must be retained");
  });
});

// ================================================================ B2B rateLimit

test("b2b: POST /clients persists clamped rateLimit; aggregate enforces per-client limit with 429 audit and no billing", async () => {
  await withFixedClock(async () => {
    const { DB, env, req } = await setup();
    const admin = { "X-Admin-Token": env.ADMIN_TOKEN };

    const created = await req("POST", "/api/v1/b2b/clients", { org: "RateCo", scopes: "profile:read,aggregate:read", rateLimit: 2 }, admin);
    assert.equal(created.status, 201, created.text);
    assert.equal(created.body.rateLimit, 2);
    const high = await req("POST", "/api/v1/b2b/clients", { org: "High", rateLimit: 5000 }, admin);
    assert.equal(high.body.rateLimit, 1000);
    const low = await req("POST", "/api/v1/b2b/clients", { org: "Low", rateLimit: 0 }, admin);
    assert.equal(low.body.rateLimit, 1);
    const dflt = await req("POST", "/api/v1/b2b/clients", { org: "Default" }, admin);
    assert.equal(dflt.body.rateLimit, 120);
    assert.equal(DB.tables.api_clients.find((c) => c.id === created.body.id).rate_limit, 2);
    assert.equal(DB.tables.api_clients.find((c) => c.id === high.body.id).rate_limit, 1000);
    assert.equal(DB.tables.api_clients.find((c) => c.id === low.body.id).rate_limit, 1);
    assert.equal(DB.tables.api_clients.find((c) => c.id === dflt.body.id).rate_limit, 120);

    // Seed an opted-in profile so aggregate returns a cohort result.
    seedUser(DB, { id: "u-cohort", analytics_opt_in: 1 });
    DB.tables.user_typing_profiles.push({ user_id: "u-cohort", avg_cpm: 80 });

    const svc = { "X-Service-Key": created.body.serviceKey };
    for (let i = 0; i < 2; i++) {
      const ok = await req("GET", "/api/v1/b2b/aggregate-profiles", undefined, svc);
      assert.equal(ok.status, 200, `aggregate call ${i + 1} failed: ${ok.text}`);
      assert.equal(ok.body.auditLogged, true);
      assert.equal(ok.body.billableUnitsCharged, 1);
    }
    const limited = await req("GET", "/api/v1/b2b/aggregate-profiles", undefined, svc);
    assert.equal(limited.status, 429, limited.text);
    assert.equal(limited.body.error.code, "RATE_LIMITED");
    const retry = Number(limited.headers.get("Retry-After"));
    assert.ok(Number.isInteger(retry) && retry >= 1 && retry <= 60, `invalid Retry-After: ${limited.headers.get("Retry-After")}`);

    const row = DB.tables.api_clients.find((c) => c.id === created.body.id);
    assert.equal(row.call_count, 2, "429 must not increment call_count");
    assert.equal(row.billable_units, 2, "429 must not charge billable_units");
    const audits = DB.tables.b2b_audit_logs.filter((a) => a.client_id === created.body.id).map((a) => a.status_code);
    assert.deepEqual(audits, [200, 200, 429], `429 must be audited: ${audits}`);

    // Separate client has its own rate-limit bucket.
    const other = await req("POST", "/api/v1/b2b/clients", { org: "Other", rateLimit: 1 }, admin);
    const otherSvc = { "X-Service-Key": other.body.serviceKey };
    assert.equal((await req("GET", "/api/v1/b2b/aggregate-profiles", undefined, otherSvc)).status, 200);
    assert.equal((await req("GET", "/api/v1/b2b/aggregate-profiles", undefined, otherSvc)).status, 429);
  });
});

// ================================================================ lexicon-habits caps

test("lexicon-habits caps: words <= 200, each word <= 64 chars, domainScores <= 50 keys", async () => {
  await withFixedClock(async () => {
    const { DB, req } = await setup();
    seedUser(DB);
    const auth = { "X-API-Key": API_KEY };
    const post = (body) => req("POST", "/api/v1/analytics/lexicon-habits", body, auth);

    let r = await post({ words: Array.from({ length: 201 }, () => "词") });
    assert.equal(r.status, 400, r.text);
    assert.equal(r.body.error.code, "BATCH_TOO_LARGE");
    r = await post({ words: ["a".repeat(65)] });
    assert.equal(r.status, 400, r.text);
    assert.equal(r.body.error.code, "BAD_REQUEST");
    r = await post({ words: "not-an-array" });
    assert.equal(r.status, 400);
    assert.equal(r.body.error.code, "BAD_REQUEST");
    r = await post({ words: [123] });
    assert.equal(r.status, 400);
    assert.equal(r.body.error.code, "BAD_REQUEST");
    const manyDomains = Object.fromEntries(Array.from({ length: 51 }, (_, i) => [`领域${i}`, i + 1]));
    r = await post({ words: [], domainScores: manyDomains });
    assert.equal(r.status, 400, r.text);
    assert.equal(r.body.error.code, "BATCH_TOO_LARGE");
    r = await post({ words: [], domainScores: ["not", "an-object"] });
    assert.equal(r.status, 400);
    assert.equal(r.body.error.code, "BAD_REQUEST");

    // Boundary payloads are accepted.
    r = await post({ words: ["a".repeat(64)] });
    assert.equal(r.status, 200, r.text);
    const fiftyDomains = Object.fromEntries(Array.from({ length: 50 }, (_, i) => [`领域${i}`, i + 1]));
    r = await post({ words: [], domainScores: fiftyDomains });
    assert.equal(r.status, 200, r.text);
  });
});
