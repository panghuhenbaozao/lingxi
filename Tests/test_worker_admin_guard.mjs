// requireAdmin 与管理路由准入的集成测试（worker.js）。
//
// 覆盖：
//   1. requireAdmin 的优先级：Access 校验先于 ADMIN_TOKEN，合法管理员令牌在 Access 拒绝时仍 403；
//   2. Access 通过 + 合法 ADMIN_TOKEN → 放行；错误/缺失 ADMIN_TOKEN → 401 / 503；
//   3. partial ACCESS 配置 → 503 ACCESS_CONFIG_INVALID（fail-closed，不降级放行）；
//   4. 端到端 /api/v1/dashboard/overview：注入 D1 桩，验证 Access 开启时
//      「合法管理员 + 合法断言 → 200」「合法管理员但缺断言 → 403 ACCESS_DENIED」。
//
// 运行：
//   node --test Tests/test_worker_admin_guard.mjs

import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";

const TEST_FILE = "Tests/test_worker_admin_guard.mjs";

const subtle = webcrypto.subtle;
const enc = new TextEncoder();

async function importWorker() {
  try {
    return await import("../CloudflareWorker/src/worker.js");
  } catch (err) {
    const esmHint = [
      "ERR_UNKNOWN_FILE_EXTENSION",
      "ERR_MODULE_NOT_FOUND",
      "ERR_UNSUPPORTED_ESM_URL_SCHEME",
      "ERR_UNSUPPORTED_DIR_IMPORT"
    ];
    if (esmHint.includes(err?.code)) {
      throw new Error(
        `worker.js 为 ESM，请确认 CloudflareWorker/src/package.json 的 type=module 与 Node 20+：\n` +
          `  node --test ${TEST_FILE}\n` +
          `（原始错误：${err.message}）`
      );
    }
    throw err;
  }
}

// ---------------------------------------------------------------- JWT 工具

const b64u = (buf) =>
  Buffer.from(buf).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

const nowSec = () => Math.floor(Date.now() / 1000);

async function generateKeyPair(kid) {
  const pair = await subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256"
    },
    true,
    ["sign", "verify"]
  );
  const jwk = await subtle.exportKey("jwk", pair.publicKey);
  jwk.kid = kid;
  return { pair, jwk };
}

async function signAccessAssertion({ team, aud, kid, keyPair, overrides = {} }) {
  const header = { alg: "RS256", typ: "JWT", kid };
  const payload = {
    iss: `https://${team}.cloudflareaccess.com`,
    aud,
    sub: "user-1",
    iat: nowSec(),
    exp: nowSec() + 300,
    ...overrides
  };
  const input = `${b64u(enc.encode(JSON.stringify(header)))}.${b64u(enc.encode(JSON.stringify(payload)))}`;
  const sig = await subtle.sign({ name: "RSASSA-PKCS1-v1_5" }, keyPair.privateKey, enc.encode(input));
  return `${input}.${b64u(sig)}`;
}

function adminRequest(assertion, adminToken) {
  const headers = new Headers();
  if (assertion) headers.set("Cf-Access-Jwt-Assertion", assertion);
  if (adminToken) headers.set("X-Admin-Token", adminToken);
  return { headers };
}

async function readError(resp) {
  assert.ok(resp, "requireAdmin 应返回拒绝响应");
  const body = await resp.json();
  return { status: resp.status, code: body?.error?.code, message: body?.error?.message };
}

// ---------------------------------------------------------------- D1 桩

function createD1Stub() {
  const statements = [];
  const DB = {
    prepare(sql) {
      statements.push(String(sql));
      return {
        bind(...args) {
          this._args = args;
          return this;
        },
        async first() {
          return null;
        },
        async all() {
          return { results: [] };
        },
        async run() {
          return { meta: {}, changes: 0 };
        }
      };
    }
  };
  return { DB, statements };
}

// ================================================================ requireAdmin

test("requireAdmin：未配置 Access 时，合法 ADMIN_TOKEN 直接放行", async () => {
  const worker = await importWorker();
  const res = await worker.requireAdmin(adminRequest(null, "admin-token-123"), { ADMIN_TOKEN: "admin-token-123" }, "访问管理看板");
  assert.equal(res, null, "Access 未配置 + 合法令牌应放行");
});

test("requireAdmin：Access 开启时，合法 ADMIN_TOKEN 仍被 Access-denied（403）", async () => {
  const worker = await importWorker();
  const { jwk } = await generateKeyPair("guard-kid");
  const team = "guardacme";
  const env = {
    ADMIN_TOKEN: "admin-token-123",
    ACCESS_TEAM_DOMAIN: team,
    ACCESS_AUD: "lingxi-cloud",
    ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] })
  };

  // 完全没有断言：即使 ADMIN_TOKEN 合法也必须 403。
  const denied = await readError(await worker.requireAdmin(adminRequest(null, "admin-token-123"), env, "访问管理看板"));
  assert.deepEqual(denied, {
    status: 403,
    code: "ACCESS_DENIED",
    message: "访问管理看板需要通过 Cloudflare Access 校验（Cf-Access-Jwt-Assertion）"
  });

  // 断言签名错误：同样 403，且不会退化为只校验 ADMIN_TOKEN。
  const { pair } = await generateKeyPair("other-kid");
  const badAssertion = await signAccessAssertion({ team, aud: "lingxi-cloud", kid: "guard-kid", keyPair: pair });
  const denied2 = await readError(await worker.requireAdmin(adminRequest(badAssertion, "admin-token-123"), env, "访问管理看板"));
  assert.equal(denied2.status, 403);
  assert.equal(denied2.code, "ACCESS_DENIED");
});

test("requireAdmin：Access 通过后，错误 ADMIN_TOKEN → 401，缺失 ADMIN_TOKEN → 503", async () => {
  const worker = await importWorker();
  const { pair, jwk } = await generateKeyPair("guard-kid-2");
  const team = "guardacme2";
  const env = {
    ADMIN_TOKEN: "admin-token-123",
    ACCESS_TEAM_DOMAIN: team,
    ACCESS_AUD: "lingxi-cloud",
    ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] })
  };
  const assertion = await signAccessAssertion({ team, aud: "lingxi-cloud", kid: "guard-kid-2", keyPair: pair });

  assert.equal(await worker.requireAdmin(adminRequest(assertion, "admin-token-123"), env, "访问管理看板"), null, "双因子齐备应放行");

  const wrong = await readError(await worker.requireAdmin(adminRequest(assertion, "wrong-token"), env, "访问管理看板"));
  assert.equal(wrong.status, 401);
  assert.equal(wrong.code, "ADMIN_AUTH_REQUIRED");

  const envNoAdmin = { ...env, ADMIN_TOKEN: "" };
  const missing = await readError(await worker.requireAdmin(adminRequest(assertion, null), envNoAdmin, "访问管理看板"));
  assert.equal(missing.status, 503);
  assert.equal(missing.code, "ADMIN_NOT_CONFIGURED");
});

test("requireAdmin：partial ACCESS 配置 → 503 ACCESS_CONFIG_INVALID（fail-closed）", async () => {
  const worker = await importWorker();
  for (const env of [
    { ADMIN_TOKEN: "admin-token-123", ACCESS_TEAM_DOMAIN: "guardacme3" },
    { ADMIN_TOKEN: "admin-token-123", ACCESS_AUD: "lingxi-cloud" },
    { ADMIN_TOKEN: "admin-token-123", ACCESS_TEAM_DOMAIN: "bad/domain", ACCESS_AUD: "lingxi-cloud" }
  ]) {
    const err = await readError(await worker.requireAdmin(adminRequest(null, "admin-token-123"), env, "访问管理看板"));
    assert.equal(err.status, 503, `partial/畸形配置应 503：${JSON.stringify(env)}`);
    assert.equal(err.code, "ACCESS_CONFIG_INVALID");
  }
});

// ================================================================ 端到端管理路由

test("端到端 overview：Access 开启时，合法管理员 + 合法断言 → 200（D1 桩）", async () => {
  const worker = await importWorker();
  const { pair, jwk } = await generateKeyPair("e2e-kid");
  const team = "e2eacme";
  const { DB } = createD1Stub();
  const env = {
    ADMIN_TOKEN: "admin-token-123",
    ACCESS_TEAM_DOMAIN: team,
    ACCESS_AUD: "lingxi-cloud",
    ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] }),
    DB
  };
  const assertion = await signAccessAssertion({ team, aud: "lingxi-cloud", kid: "e2e-kid", keyPair: pair });

  const resp = await worker.default.fetch(
    new Request("https://lingxi.example.workers.dev/api/v1/dashboard/overview", {
      method: "GET",
      headers: adminRequest(assertion, "admin-token-123").headers
    }),
    env
  );

  assert.equal(resp.status, 200, "Access + ADMIN_TOKEN 齐备时应返回 200");
  const body = await resp.json();
  assert.equal(body.stats.status, "ok");
  assert.equal(body.version, "5.3.0");
  assert.equal(body.communityPacks.length, 3, "内置词包应被列出");
  assert.equal(body.consentSummary.total, 0, "consent 只返回聚合计数");
  assert.ok(resp.headers.get("X-Request-Id"), "安全响应头 X-Request-Id 应存在");
  assert.equal(resp.headers.get("X-Content-Type-Options"), "nosniff");
});

test("端到端 overview：合法管理员但缺 Access 断言 → 403 ACCESS_DENIED", async () => {
  const worker = await importWorker();
  const { jwk } = await generateKeyPair("e2e-kid-2");
  const team = "e2eacme2";
  const { DB } = createD1Stub();
  const env = {
    ADMIN_TOKEN: "admin-token-123",
    ACCESS_TEAM_DOMAIN: team,
    ACCESS_AUD: "lingxi-cloud",
    ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] }),
    DB
  };

  const resp = await worker.default.fetch(
    new Request("https://lingxi.example.workers.dev/api/v1/dashboard/overview", {
      method: "GET",
      headers: adminRequest(null, "admin-token-123").headers
    }),
    env
  );
  assert.equal(resp.status, 403);
  const body = await resp.json();
  assert.equal(body.error.code, "ACCESS_DENIED");
});

test("端到端 overview：Access 通过但缺管理员令牌 → 401 ADMIN_AUTH_REQUIRED", async () => {
  const worker = await importWorker();
  const { pair, jwk } = await generateKeyPair("e2e-kid-3");
  const team = "e2eacme3";
  const { DB } = createD1Stub();
  const env = {
    ADMIN_TOKEN: "admin-token-123",
    ACCESS_TEAM_DOMAIN: team,
    ACCESS_AUD: "lingxi-cloud",
    ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] }),
    DB
  };
  const assertion = await signAccessAssertion({ team, aud: "lingxi-cloud", kid: "e2e-kid-3", keyPair: pair });

  const resp = await worker.default.fetch(
    new Request("https://lingxi.example.workers.dev/api/v1/dashboard/overview", {
      method: "GET",
      headers: adminRequest(assertion, null).headers
    }),
    env
  );
  assert.equal(resp.status, 401);
  assert.equal((await resp.json()).error.code, "ADMIN_AUTH_REQUIRED");
});

test("端到端 overview：未配置 Access 且未配置 ADMIN_TOKEN → 503 ADMIN_NOT_CONFIGURED", async () => {
  const worker = await importWorker();
  const { DB } = createD1Stub();
  const resp = await worker.default.fetch(
    new Request("https://lingxi.example.workers.dev/api/v1/dashboard/overview", { method: "GET" }),
    { DB }
  );
  assert.equal(resp.status, 503);
  assert.equal((await resp.json()).error.code, "ADMIN_NOT_CONFIGURED");
});
