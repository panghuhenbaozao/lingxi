// Cloudflare Worker clipboard relay v2 (LXRL2) behavior tests.
//
// Covers:
//   1. All relay endpoints (POST/GET/stream) require a 32-byte high-entropy channel secret
//      via X-Relay-Channel-Secret or Authorization: Bearer; missing / 6-digit guesses -> 401;
//   2. POST rejects plaintext, legacy LXRL1 and malformed ciphertext (400) and never extracts OTP;
//   3. Valid LXRL2 ciphertext is stored in clipboard_relays_v2 keyed by channelId hash, returns
//      only ciphertext metadata, and is invisible to a different channel secret;
//   4. Expired rows are physically deleted on GET/stream access even with no later POST, and the
//      scheduled handler purges expired rows;
//   5. The ciphertext written by the client decrypts with HKDF-SHA256 + AES-256-GCM + AAD.

import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";

const subtle = webcrypto.subtle;
const enc = new TextEncoder();
const dec = new TextDecoder();

const SECRET_A = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const SECRET_B = "Hx4dHBsaGRgXFhUUExIREA8ODQwLCgkIBwYFBAMCAQA";

async function importWorker() {
  return import("../CloudflareWorker/src/worker.js");
}

// ---------------------------------------------------------------- crypto helpers (mirror iOS / dashboard)

function b64uDecode(s) {
  const p = s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4);
  return new Uint8Array(Buffer.from(p, "base64"));
}
function b64uEncode(bytes) {
  return Buffer.from(bytes).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
async function channelId(secret) {
  const raw = b64uDecode(secret);
  const dom = enc.encode("lingxi-relay-channel.v2|");
  const buf = new Uint8Array(dom.length + raw.length);
  buf.set(dom, 0);
  buf.set(raw, dom.length);
  return b64uEncode(new Uint8Array(await subtle.digest("SHA-256", buf)));
}
async function deriveKey(secret) {
  const base = await subtle.importKey("raw", b64uDecode(secret), "HKDF", false, ["deriveKey"]);
  return subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: enc.encode("lingxi-relay-kdf-salt.v2"), info: enc.encode("lingxi-relay-aes256gcm.v2") },
    base,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"]
  );
}
function aad(channel, itemId, sender, exp) {
  return enc.encode(`LXRL2-AAD|v2|ch=${channel}|item=${itemId}|sender=${sender}|exp=${exp}`);
}
async function sealRelay(text, secret, itemId, sender, expiresAt) {
  const key = await deriveKey(secret);
  const iv = webcrypto.getRandomValues(new Uint8Array(12));
  const ch = await channelId(secret);
  const ct = new Uint8Array(await subtle.encrypt({ name: "AES-GCM", iv, additionalData: aad(ch, itemId, sender, expiresAt) }, key, enc.encode(text)));
  const combined = new Uint8Array(12 + ct.length);
  combined.set(iv, 0);
  combined.set(ct, 12);
  return "LXRL2:" + Buffer.from(combined).toString("base64");
}
async function openRelay(wire, secret, itemId, sender, expiresAt) {
  const raw = new Uint8Array(Buffer.from(wire.slice(6), "base64"));
  const key = await deriveKey(secret);
  const ch = await channelId(secret);
  const plain = await subtle.decrypt({ name: "AES-GCM", iv: raw.slice(0, 12), additionalData: aad(ch, itemId, sender, expiresAt) }, key, raw.slice(12));
  return dec.decode(plain);
}

// ---------------------------------------------------------------- in-memory D1 stub

function createRelayD1() {
  let seq = 0;
  const rows = [];
  const deleted = [];
  const DB = {
    rows,
    deleted,
    prepare(sql) {
      const norm = sql.replace(/\s+/g, " ").trim();
      return {
        _args: [],
        bind(...args) { this._args = args; return this; },
        async run() {
          if (norm.startsWith("DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?")) {
            const now = this._args[0];
            const keep = [];
            for (const r of rows) {
              if (r.expires_at <= now) deleted.push(r.item_id);
              else keep.push(r);
            }
            rows.length = 0;
            rows.push(...keep);
            return { meta: { changes: deleted.length }, changes: deleted.length };
          }
          if (norm.startsWith("INSERT OR IGNORE INTO clipboard_relays_v2")) {
            const [channel_id, item_id, ciphertext, sender_device, created_at, expires_at] = this._args;
            if (rows.some((r) => r.channel_id === channel_id && r.item_id === item_id)) {
              return { meta: { changes: 0 }, changes: 0 };
            }
            rows.push({ id: ++seq, channel_id, item_id, ciphertext, sender_device, created_at, expires_at });
            return { meta: { changes: 1, last_row_id: seq }, changes: 1 };
          }
          throw new Error("Unhandled SQL in D1 stub (run): " + norm);
        },
        async first() {
          if (norm.includes("WHERE channel_id=? AND item_id=?")) {
            const [channel_id, item_id] = this._args;
            const r = rows.find((x) => x.channel_id === channel_id && x.item_id === item_id);
            return r ? { id: r.id, itemId: r.item_id, ciphertext: r.ciphertext, senderDevice: r.sender_device, createdAt: r.created_at, expiresAt: r.expires_at } : null;
          }
          throw new Error("Unhandled SQL in D1 stub (first): " + norm);
        },
        async all() {
          if (norm.includes("WHERE channel_id=? AND id>? AND expires_at>?")) {
            const [channel_id, since, now] = this._args;
            const res = rows.filter((r) => r.channel_id === channel_id && r.id > since && r.expires_at > now)
              .sort((a, b) => b.id - a.id).slice(0, 15)
              .map((r) => ({ id: r.id, itemId: r.item_id, ciphertext: r.ciphertext, senderDevice: r.sender_device, createdAt: r.created_at, expiresAt: r.expires_at }));
            return { results: res };
          }
          if (norm.includes("WHERE channel_id=? AND expires_at>? ORDER BY id DESC LIMIT 5")) {
            const [channel_id, now] = this._args;
            const res = rows.filter((r) => r.channel_id === channel_id && r.expires_at > now)
              .sort((a, b) => b.id - a.id).slice(0, 5)
              .map((r) => ({ id: r.id, itemId: r.item_id, ciphertext: r.ciphertext, senderDevice: r.sender_device, createdAt: r.created_at, expiresAt: r.expires_at }));
            return { results: res };
          }
          throw new Error("Unhandled SQL in D1 stub (all): " + norm);
        }
      };
    }
  };
  return DB;
}

function relayRequest(method, path, { secret, body } = {}) {
  const headers = { "Content-Type": "application/json", "CF-Connecting-IP": "198.51.100.7" };
  if (secret) headers["X-Relay-Channel-Secret"] = secret;
  return new Request("https://lingxi.example.workers.dev" + path, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined
  });
}

const future = () => Math.floor(Date.now() / 1000) + 600;

// ================================================================ tests

test("relay auth: missing / guessed / 6-digit secrets are rejected with 401 on POST, GET and stream", async () => {
  const worker = await importWorker();
  const DB = createRelayD1();
  const env = { DB };

  const missingPost = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { body: { itemId: "0".repeat(32), ciphertext: "LXRL2:" + "A".repeat(64), senderDevice: "x", expiresAt: future() } }), env);
  assert.equal(missingPost.status, 401);

  for (const guess of ["123456", "886699", "LXR2.123456." + SECRET_A.slice(0, 10), "A".repeat(42), "not-base64url!".repeat(3)]) {
    const post = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret: guess, body: { itemId: "0".repeat(32), ciphertext: "LXRL2:" + "A".repeat(64), senderDevice: "x", expiresAt: future() } }), env);
    assert.equal(post.status, 401, `POST with ${guess} must be 401`);
    const get = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/clipboard", { secret: guess }), env);
    assert.equal(get.status, 401, `GET with ${guess} must be 401`);
  }

  const legacyQuery = await worker.default.fetch(new Request("https://lingxi.example.workers.dev/api/v1/relay/clipboard?code=123456"), env);
  assert.equal(legacyQuery.status, 401, "legacy ?code= query must not authenticate");
  const streamNoAuth = await worker.default.fetch(new Request("https://lingxi.example.workers.dev/api/v1/relay/stream?code=123456"), env);
  assert.equal(streamNoAuth.status, 401, "stream must require header auth, not query");

  // low-entropy / malformed secret in Authorization: Bearer is also rejected
  const badBearer = await worker.default.fetch(new Request("https://lingxi.example.workers.dev/api/v1/relay/clipboard", { headers: { Authorization: "Bearer 123456" } }), env);
  assert.equal(badBearer.status, 401);
  assert.equal(DB.rows.length, 0, "nothing may be stored for unauthorized requests");
});

test("relay POST rejects plaintext, legacy LXRL1 and malformed ciphertext and stores no plaintext", async () => {
  const worker = await importWorker();
  const DB = createRelayD1();
  const env = { DB };
  const secret = SECRET_A;

  const invalidBodies = [
    { pairCode: "886699", contentText: "验证码 123456 请查收", senderDevice: "Web" },
    { pairCode: "886699", contentText: "身份证号 11010519900307281X", senderDevice: "Web" },
    { itemId: "a".repeat(32), ciphertext: "验证码 123456 请查收", senderDevice: "iPhone", expiresAt: future() },
    { itemId: "a".repeat(32), ciphertext: "LXRL1:" + Buffer.from("x".repeat(40)).toString("base64"), senderDevice: "iPhone", expiresAt: future() },
    { itemId: "a".repeat(32), ciphertext: "LXRL2:not-valid-base64!!", senderDevice: "iPhone", expiresAt: future() },
    { itemId: "short", ciphertext: "LXRL2:" + Buffer.from("x".repeat(48)).toString("base64"), senderDevice: "iPhone", expiresAt: future() }
  ];
  for (const body of invalidBodies) {
    const resp = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret, body }), env);
    assert.equal(resp.status, 400, `invalid relay body must be 400: ${JSON.stringify(body)}`);
    const out = await resp.json();
    assert.equal(out.error.code, "BAD_REQUEST");
  }
  assert.equal(DB.rows.length, 0, "invalid payloads must not be persisted");

  // Valid ciphertext with plaintext embedded inside the JSON body payload: server stores only the LXRL2 string
  const itemId = "00112233445566778899aabbccddeeff";
  const exp = future();
  const wire = await sealRelay("验证码 654321 仅客户端可见", secret, itemId, "iPhone", exp);
  const ok = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret, body: { itemId, ciphertext: wire, senderDevice: "iPhone", expiresAt: exp } }), env);
  assert.equal(ok.status, 201);
  const created = await ok.json();
  assert.equal(created.itemId, itemId);
  assert.equal(created.ciphertext, wire);
  assert.equal(created.pairCode, undefined);
  assert.equal(created.contentText, undefined);
  assert.equal(created.extractedCode, undefined);
  assert.equal(created.category, undefined);

  assert.equal(DB.rows.length, 1);
  const row = DB.rows[0];
  assert.equal(row.channel_id, await channelId(secret));
  assert.notEqual(row.channel_id, secret);
  assert.equal(row.ciphertext, wire);
  assert.ok(!JSON.stringify(row).includes("654321"), "D1 row must not contain plaintext OTP");
  assert.ok(!("pair_code" in row) && !("content_text" in row) && !("extracted_code" in row));
});

test("relay channel isolation, Bearer auth, streaming payload and client-side decryption", async () => {
  const worker = await importWorker();
  const DB = createRelayD1();
  const env = { DB };
  const itemId = "ffeeddccbbaa99887766554433221100";
  const exp = future();
  const wire = await sealRelay("跨屏验证码 668899", SECRET_A, itemId, "Cloudflare Web", exp);
  const post = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret: SECRET_A, body: { itemId, ciphertext: wire, senderDevice: "Cloudflare Web", expiresAt: exp } }), env);
  assert.equal(post.status, 201);

  // channel A can read; response contains only ciphertext metadata
  const getA = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/clipboard", { secret: SECRET_A }), env);
  assert.equal(getA.status, 200);
  const bodyA = await getA.json();
  assert.equal(bodyA.items.length, 1);
  assert.equal(bodyA.items[0].itemId, itemId);
  assert.equal(bodyA.items[0].ciphertext, wire);
  assert.ok(!JSON.stringify(bodyA).includes("668899"));
  assert.equal(bodyA.items[0].pairCode, undefined);
  assert.equal(await openRelay(bodyA.items[0].ciphertext, SECRET_A, itemId, "Cloudflare Web", exp), "跨屏验证码 668899");

  // channel B sees nothing
  const getB = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/clipboard", { secret: SECRET_B }), env);
  assert.equal(getB.status, 200);
  assert.deepEqual((await getB.json()).items, []);

  // Authorization: Bearer with the high-entropy secret is accepted
  const bearerReq = new Request("https://lingxi.example.workers.dev/api/v1/relay/clipboard", { headers: { Authorization: `Bearer ${SECRET_A}` } });
  const bearerResp = await worker.default.fetch(bearerReq, env);
  assert.equal(bearerResp.status, 200);
  assert.equal((await bearerResp.json()).items[0].itemId, itemId);

  // Stream with auth returns SSE containing only the ciphertext item
  const streamResp = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/stream", { secret: SECRET_A }), env);
  assert.equal(streamResp.status, 200);
  assert.match(streamResp.headers.get("Content-Type") || "", /text\/event-stream/);
  const streamText = await streamResp.text();
  assert.ok(streamText.includes("data:"));
  const streamPayload = JSON.parse(streamText.split("\n").find((l) => l.startsWith("data:")).slice(5));
  assert.equal(streamPayload.items[0].itemId, itemId);
  assert.ok(!streamText.includes("668899"));
});

test("expired relay rows are physically deleted on GET/stream access and by scheduled cleanup without later POST", async () => {
  const worker = await importWorker();
  const DB = createRelayD1();
  const env = { DB };
  const now = Math.floor(Date.now() / 1000);

  // Seed an already-expired row directly (no later POST occurs)
  DB.rows.push({ id: 9001, channel_id: await channelId(SECRET_A), item_id: "1".repeat(32), ciphertext: "LXRL2:" + Buffer.from("z".repeat(48)).toString("base64"), sender_device: "iPhone", created_at: now - 700, expires_at: now - 10 });
  assert.equal(DB.rows.length, 1);

  const get = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/clipboard", { secret: SECRET_A }), env);
  assert.equal(get.status, 200);
  assert.deepEqual((await get.json()).items, []);
  assert.equal(DB.rows.length, 0, "GET must physically DELETE expired rows");
  assert.ok(DB.deleted.includes("1".repeat(32)));

  // SSE access purges expired rows too
  DB.rows.push({ id: 9002, channel_id: await channelId(SECRET_A), item_id: "2".repeat(32), ciphertext: "LXRL2:" + Buffer.from("z".repeat(48)).toString("base64"), sender_device: "iPhone", created_at: now - 700, expires_at: now - 5 });
  const stream = await worker.default.fetch(relayRequest("GET", "/api/v1/relay/stream", { secret: SECRET_A }), env);
  assert.equal(stream.status, 200);
  await stream.text();
  assert.equal(DB.rows.length, 0, "stream access must physically DELETE expired rows");

  // A live row survives GET, then the scheduled handler deletes it once expired
  const liveWire = await sealRelay("scheduled-test", SECRET_A, "3".repeat(32), "iPhone", now + 60);
  const post = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret: SECRET_A, body: { itemId: "3".repeat(32), ciphertext: liveWire, senderDevice: "iPhone", expiresAt: now + 60 } }), env);
  assert.equal(post.status, 201);
  assert.equal(DB.rows.length, 1);
  assert.equal(typeof worker.default.scheduled, "function", "worker must export a scheduled cleanup handler");
  DB.rows[0].expires_at = now - 1;
  const waits = [];
  await worker.default.scheduled({}, env, { waitUntil: (p) => waits.push(p) });
  await Promise.all(waits);
  assert.equal(DB.rows.length, 0, "scheduled handler must physically DELETE expired rows");
});

test("relay rate limiting: burst POSTs are eventually throttled per IP/channel", async () => {
  const worker = await importWorker();
  const DB = createRelayD1();
  const env = { DB };
  let throttled = 0;
  for (let i = 0; i < 35; i++) {
    const itemId = i.toString(16).padStart(32, "0");
    const exp = future();
    const wire = "LXRL2:" + Buffer.from(webcrypto.getRandomValues(new Uint8Array(48))).toString("base64");
    const resp = await worker.default.fetch(relayRequest("POST", "/api/v1/relay/clipboard", { secret: SECRET_A, body: { itemId, ciphertext: wire, senderDevice: "iPhone", expiresAt: exp } }), { DB });
    if (resp.status === 429) throttled++;
    await resp.text();
    if (throttled) break;
  }
  assert.ok(throttled >= 1, "relay POST must be rate limited per IP/channel");
});
