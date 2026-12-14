// Cloudflare Access 断言校验（access.js → verifyAccessAssertion）的可执行行为测试。
//
// 使用 Node 内置 WebCrypto 现场生成临时 RSA 密钥对（RSASSA-PKCS1-v1_5 / SHA-256）签发断言，
// 覆盖：合法断言、数组 audience、缺失/畸形断言、alg/issuer/audience/签名/kid/exp/nbf 各类失败、
// exp == now 视为过期、内联 JWKS 错误、JWKS 缓存复用与密钥轮换、公钥获取失败，
// 以及 ACCESS 配置「只有两者都缺失才关闭、残缺/畸形一律 fail-closed」的行为。
//
// 运行：
//   node --test Tests/test_access_assertion.mjs

import test, { afterEach } from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";

const TEST_FILE = "Tests/test_access_assertion.mjs";

const subtle = webcrypto.subtle;
const enc = new TextEncoder();
const originalFetch = globalThis.fetch;

async function importAccess() {
  try {
    return await import("../CloudflareWorker/src/access.js");
  } catch (err) {
    const esmHint = [
      "ERR_UNKNOWN_FILE_EXTENSION",
      "ERR_MODULE_NOT_FOUND",
      "ERR_UNSUPPORTED_ESM_URL_SCHEME",
      "ERR_UNSUPPORTED_DIR_IMPORT"
    ];
    if (esmHint.includes(err?.code)) {
      throw new Error(
        `access.js 为 ESM，请确认 CloudflareWorker/src/package.json 的 type=module 与 Node 20+：\n` +
          `  node --test ${TEST_FILE}\n` +
          `（原始错误：${err.message}）`
      );
    }
    throw err;
  }
}

// ---------------------------------------------------------------- JWT / JWKS 工具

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

async function signJwt(header, payload, privateKey) {
  const input = `${b64u(enc.encode(JSON.stringify(header)))}.${b64u(enc.encode(JSON.stringify(payload)))}`;
  const sig = await subtle.sign({ name: "RSASSA-PKCS1-v1_5" }, privateKey, enc.encode(input));
  return `${input}.${b64u(sig)}`;
}

function requestWithAssertion(assertion) {
  const headers = new Headers();
  if (assertion) headers.set("Cf-Access-Jwt-Assertion", assertion);
  return { headers };
}

function basePayload(team, aud, overrides = {}) {
  return {
    iss: `https://${team}.cloudflareaccess.com`,
    aud,
    sub: "user-1",
    email: "u***@example.com",
    iat: nowSec(),
    exp: nowSec() + 300,
    ...overrides
  };
}

const accessEnv = (team, aud, extra = {}) => ({ ACCESS_TEAM_DOMAIN: team, ACCESS_AUD: aud, ...extra });

function certsResponse(keys, { ok = true, status = 200, throwOnJson = false } = {}) {
  return {
    ok,
    status,
    json: async () => {
      if (throwOnJson) throw new Error("invalid json");
      return { keys };
    }
  };
}

afterEach(() => {
  globalThis.fetch = originalFetch;
});

// 用给定 handler 替换全局 fetch，返回调用记录。
function stubFetch(handler) {
  const calls = [];
  globalThis.fetch = async (url, options = {}) => {
    calls.push({ url: String(url), options });
    return handler({ url: String(url), options, calls });
  };
  return calls;
}

// ================================================================ 配置开关：fail-open → fail-closed

test("配置开关：仅当 ACCESS_TEAM_DOMAIN 与 ACCESS_AUD 同时缺失时才关闭校验", async () => {
  const { verifyAccessAssertion } = await importAccess();

  // 两者都缺失：关闭校验（不影响 App 正常同步/鉴权流量）
  const disabled = await verifyAccessAssertion(requestWithAssertion("garbage.token.value"), {});
  assert.deepEqual(disabled, { enforced: false, ok: true });

  const disabledEmpty = await verifyAccessAssertion(requestWithAssertion(""), {
    ACCESS_TEAM_DOMAIN: "",
    ACCESS_AUD: ""
  });
  assert.deepEqual(disabledEmpty, { enforced: false, ok: true });

  // 只配一个：partial 配置必须 fail-closed（抛 ACCESS_CONFIG_INVALID），而不是静默放行
  for (const env of [
    accessEnv("onlyteam", ""),
    accessEnv("", "only-aud"),
    accessEnv("   ", "only-aud"),
    accessEnv("onlyteam", "   "),
    accessEnv(".cloudflareaccess.com", ""),
    accessEnv("https://", "")
  ]) {
    await assert.rejects(
      () => verifyAccessAssertion(requestWithAssertion("any.token.value"), env),
      (err) => err?.status === 503 && err?.code === "ACCESS_CONFIG_INVALID",
      `partial 配置应 fail-closed：${JSON.stringify(env)}`
    );
  }
});

test("配置开关：畸形团队域名一律 fail-closed（不拼出非法 issuer/JWKS URL）", async () => {
  const { verifyAccessAssertion } = await importAccess();

  const malformedDomains = [
    "https://acme.cloudflareaccess.com/team/path",
    "acme/path",
    "bad domain with space",
    "acme..cloudflareaccess.com",
    "-leading-dash.cloudflareaccess.com",
    "trailing-dash-.cloudflareaccess.com",
    ".cloudflareaccess.com",
    "acme.cloudflareaccess.com.",
    "a".repeat(300) + ".cloudflareaccess.com",
    "acme_underscore.cloudflareaccess.com"
  ];
  for (const domain of malformedDomains) {
    await assert.rejects(
      () => verifyAccessAssertion(requestWithAssertion("any.token.value"), accessEnv(domain, "aud-1")),
      (err) => err?.code === "ACCESS_CONFIG_INVALID",
      `畸形域名应 fail-closed：${domain}`
    );
  }
});

test("配置开关：畸形 audience（空白/超长）同样 fail-closed", async () => {
  const { verifyAccessAssertion } = await importAccess();
  for (const aud of ["", "   ", " ".repeat(600), "bad aud with space"]) {
    await assert.rejects(
      () => verifyAccessAssertion(requestWithAssertion("any.token.value"), accessEnv("acme", aud)),
      (err) => err?.code === "ACCESS_CONFIG_INVALID",
      `畸形 audience 应 fail-closed：${JSON.stringify(aud)}`
    );
  }
});

test("域名归一化：协议/尾斜杠/后缀大小写均被归一化后用于 issuer", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("norm-kid");
  const team = "normacme";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "norm-kid" },
    basePayload(team, "aud-norm"),
    pair.privateKey
  );

  // 大小写、协议、尾斜杠与 .cloudflareaccess.com 后缀都应归一化成同一个 team。
  const fetchCalls = stubFetch(() => certsResponse([jwk]));
  const res = await verifyAccessAssertion(
    requestWithAssertion(assertion),
    accessEnv("HTTPS://NormAcme.CloudflareAccess.com/", "aud-norm")
  );
  assert.deepEqual(res, { enforced: true, ok: true });
  assert.equal(fetchCalls.length, 1);
  assert.equal(fetchCalls[0].url, `https://${team}.cloudflareaccess.com/cdn-cgi/access/certs`);
});

// ================================================================ 合法 / 数组 audience

test("合法断言：签名、issuer、audience、exp 均正确时校验通过", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("ok-kid");
  const team = "okacme";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "ok-kid" },
    basePayload(team, "aud-ok"),
    pair.privateKey
  );
  const calls = stubFetch(() => certsResponse([jwk]));

  const res = await verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-ok"));
  assert.deepEqual(res, { enforced: true, ok: true });
  assert.equal(calls.length, 1, "应通过 /cdn-cgi/access/certs 获取公钥");
});

test("合法断言：aud 为数组且包含期望值时校验通过，不含时失败", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("aud-kid");
  const team = "audacme";

  const okAssertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "aud-kid" },
    basePayload(team, ["aud-ok", "other-app"], { aud: ["aud-ok", "other-app"] }),
    pair.privateKey
  );
  stubFetch(() => certsResponse([jwk]));
  assert.deepEqual(
    await verifyAccessAssertion(requestWithAssertion(okAssertion), accessEnv(team, "aud-ok")),
    { enforced: true, ok: true }
  );

  const badAssertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "aud-kid" },
    basePayload(team, ["other-app"], { aud: ["other-app"] }),
    pair.privateKey
  );
  assert.deepEqual(
    await verifyAccessAssertion(requestWithAssertion(badAssertion), accessEnv(team, "aud-ok")),
    { enforced: true, ok: false }
  );
});

// ================================================================ 缺失 / 畸形断言

test("缺失或畸形断言：一律 fail-closed 且不发起公钥请求", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const team = "malacme";
  const env = accessEnv(team, "aud-mal");

  const cases = [
    ["", "空断言"],
    ["   ", "空白断言"],
    ["not-a-jwt", "段数不足"],
    ["a.b.c.d", "段数过多"],
    ["!!!.@@@.###", "非法 base64url"],
    ["eyJhbGciOiJIUzI1NiJ9.@@@.!!!", "段内非法 base64"],
    ["eyJhbGciOiJub25lIn0..", "空签名段"]
  ];
  for (const [assertion, label] of cases) {
    const calls = stubFetch(() => certsResponse([]));
    const res = await verifyAccessAssertion(requestWithAssertion(assertion), env);
    assert.equal(res.enforced, true, `${label}: enforced 必须为 true`);
    assert.equal(res.ok, false, `${label}: 必须 fail-closed`);
    assert.equal(calls.length, 0, `${label}: 不应在断言解析前请求公钥`);
  }
});

test("header/payload 不是合法 JSON 时 fail-closed", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const team = "jsonacme";
  const env = accessEnv(team, "aud-json");
  for (const raw of [
    `${b64u(enc.encode("{not json"))}.${b64u(enc.encode(JSON.stringify(basePayload(team, "aud-json"))))}.AAAA`,
    `${b64u(enc.encode(JSON.stringify({ alg: "RS256" })))}.${b64u(enc.encode("{not json"))}.AAAA`
  ]) {
    const res = await verifyAccessAssertion(requestWithAssertion(raw), env);
    assert.deepEqual(res, { enforced: true, ok: false });
  }
});

// ================================================================ 各类校验失败

async function failingCase(assertionBuilder, envOverrides = {}) {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("case-kid");
  const team = "caseacme";
  const env = accessEnv(team, "aud-case", envOverrides);
  const assertion = await assertionBuilder(pair, team);
  stubFetch(() => certsResponse([jwk]));
  const res = await verifyAccessAssertion(requestWithAssertion(assertion), env);
  assert.deepEqual(res, { enforced: true, ok: false });
  return res;
}

test("alg 非 RS256 时失败（即使签名本身有效）", async () => {
  await failingCase(async (pair, team) => {
    // 用同一套 RSA 密钥但声明 HS256：算法不匹配必须拒绝。
    return signJwt({ alg: "HS256", typ: "JWT", kid: "case-kid" }, basePayload(team, "aud-case"), pair.privateKey);
  });
});

test("issuer 不匹配时失败", async () => {
  await failingCase(async (pair, team) =>
    signJwt({ alg: "RS256", typ: "JWT", kid: "case-kid" }, basePayload(team, "aud-case", { iss: "https://evil.cloudflareaccess.com" }), pair.privateKey)
  );
});

test("audience 不匹配时失败", async () => {
  await failingCase(async (pair, team) =>
    signJwt({ alg: "RS256", typ: "JWT", kid: "case-kid" }, basePayload(team, "aud-case", { aud: "another-app" }), pair.privateKey)
  );
});

test("签名不匹配（由其它密钥签发）时失败", async () => {
  const other = await generateKeyPair("other-kid");
  await failingCase(async (pair, team) =>
    signJwt({ alg: "RS256", typ: "JWT", kid: "case-kid" }, basePayload(team, "aud-case"), other.pair.privateKey)
  );
});

test("未知 kid 时失败，且不会在 60 秒内重复拉取公钥（有界重试）", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("known-kid");
  const team = "kidacme-unknown";
  const env = accessEnv(team, "aud-kid");
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "rotated-away-kid" },
    basePayload(team, "aud-kid"),
    pair.privateKey
  );

  const calls = stubFetch(() => certsResponse([jwk]));
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(assertion), env), { enforced: true, ok: false });
  assert.equal(calls.length, 1, "公钥缓存新鲜时不得反复拉取（有界）");
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(assertion), env), { enforced: true, ok: false });
  assert.equal(calls.length, 1, "第二次校验仍应复用缓存，不得重复拉取");
});

test("exp 校验：exp == now 视为已过期，exp 必须严格大于当前时间", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("exp-kid");
  const team = "expacme";
  const env = accessEnv(team, "aud-exp");
  stubFetch(() => certsResponse([jwk]));

  const exactNow = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "exp-kid" },
    basePayload(team, "aud-exp", { exp: nowSec() }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(exactNow), env), { enforced: true, ok: false }, "exp == now 必须判定为过期");

  const past = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "exp-kid" },
    basePayload(team, "aud-exp", { exp: nowSec() - 5 }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(past), env), { enforced: true, ok: false }, "exp < now 必须判定为过期");

  const missingExp = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "exp-kid" },
    basePayload(team, "aud-exp", { exp: undefined }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(missingExp), env), { enforced: true, ok: false }, "缺少 exp 必须拒绝");

  const stringExp = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "exp-kid" },
    basePayload(team, "aud-exp", { exp: String(nowSec() + 300) }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(stringExp), env), { enforced: true, ok: false }, "exp 非数字必须拒绝");

  const nextSecond = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "exp-kid" },
    basePayload(team, "aud-exp", { exp: nowSec() + 300 }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(nextSecond), env), { enforced: true, ok: true }, "有效期充足的未来 exp 应通过");
});

test("nbf 校验：超出 60 秒容差的未生效断言被拒绝", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("nbf-kid");
  const team = "nbfacme";
  const env = accessEnv(team, "aud-nbf");
  stubFetch(() => certsResponse([jwk]));

  const tooFar = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "nbf-kid" },
    basePayload(team, "aud-nbf", { nbf: nowSec() + 120 }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(tooFar), env), { enforced: true, ok: false });

  const withinSlack = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "nbf-kid" },
    basePayload(team, "aud-nbf", { nbf: nowSec() + 30 }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(withinSlack), env), { enforced: true, ok: true });

  const badNbf = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "nbf-kid" },
    basePayload(team, "aud-nbf", { nbf: "soon" }),
    pair.privateKey
  );
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(badNbf), env), { enforced: true, ok: false });
});

// ================================================================ 公钥来源

test("内联 JWKS：合法配置直接校验通过且不发起网络请求", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("inline-kid");
  const team = "inlineacme";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "inline-kid" },
    basePayload(team, "aud-inline"),
    pair.privateKey
  );

  const calls = stubFetch(() => certsResponse([jwk]));
  const res = await verifyAccessAssertion(
    requestWithAssertion(assertion),
    accessEnv(team, "aud-inline", { ACCESS_JWKS_JSON: JSON.stringify({ keys: [jwk] }) })
  );
  assert.deepEqual(res, { enforced: true, ok: true });
  assert.equal(calls.length, 0, "内联 JWKS 不应发起网络请求");
});

test("内联 JWKS 错误：非法 JSON / 空集合 / 结构不符均 fail-closed（503）", async () => {
  const { verifyAccessAssertion } = await importAccess();
  // 断言本身必须合法，才能把「内联公钥配置错误」这条路径真正走到。
  const { pair } = await generateKeyPair("inline-err-kid");
  const team = "inlineerr";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "inline-err-kid" },
    basePayload(team, "aud-inline-err"),
    pair.privateKey
  );

  const calls = stubFetch(() => certsResponse([]));
  for (const [json, label] of [
    ["{not json", "非法 JSON"],
    ['{"keys":[]}', "空密钥集合"],
    ['{"foo":1}', "缺少 keys 字段"],
    ["[]", "顶层不是对象"],
    ['{"keys":"nope"}', "keys 不是数组"]
  ]) {
    await assert.rejects(
      () => verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-inline-err", { ACCESS_JWKS_JSON: json })),
      (err) => err?.status === 503 && err?.code === "ACCESS_KEY_INVALID",
      `内联 JWKS ${label} 应 fail-closed`
    );
  }
  assert.equal(calls.length, 0, "内联 JWKS 错误时不得回退到网络拉取公钥");
});

test("公钥获取：非 2xx 响应 → ACCESS_KEY_UNAVAILABLE", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair } = await generateKeyPair("fetch-kid");
  const team = "fetchfail";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "fetch-kid" },
    basePayload(team, "aud-fetch"),
    pair.privateKey
  );
  stubFetch(() => ({ ok: false, status: 500, json: async () => ({ keys: [] }) }));
  await assert.rejects(
    () => verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-fetch")),
    (err) => err?.status === 503 && err?.code === "ACCESS_KEY_UNAVAILABLE"
  );
});

test("公钥获取：响应体非法 JSON / 空集合 → ACCESS_KEY_INVALID", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair } = await generateKeyPair("fetch-kid2");
  const team = "fetchbad";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "fetch-kid2" },
    basePayload(team, "aud-fetch-bad"),
    pair.privateKey
  );

  stubFetch(() => certsResponse([], { throwOnJson: true }));
  await assert.rejects(
    () => verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-fetch-bad")),
    (err) => err?.code === "ACCESS_KEY_INVALID"
  );

  stubFetch(() => certsResponse([]));
  await assert.rejects(
    () => verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-fetch-bad")),
    (err) => err?.code === "ACCESS_KEY_INVALID"
  );
});

test("公钥获取：网络层异常直接抛出（fail-closed，不降级放行）", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair } = await generateKeyPair("fetch-kid3");
  const team = "fetchthrow";
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "fetch-kid3" },
    basePayload(team, "aud-fetch-throw"),
    pair.privateKey
  );
  stubFetch(() => { throw new Error("network down"); });
  await assert.rejects(
    () => verifyAccessAssertion(requestWithAssertion(assertion), accessEnv(team, "aud-fetch-throw"))
  );
});

test("公钥缓存：同一 team 的多次校验只拉取一次", async () => {
  const { verifyAccessAssertion } = await importAccess();
  const { pair, jwk } = await generateKeyPair("cache-kid");
  const team = "cacheacme";
  const env = accessEnv(team, "aud-cache");
  const assertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "cache-kid" },
    basePayload(team, "aud-cache"),
    pair.privateKey
  );

  const calls = stubFetch(() => certsResponse([jwk]));
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(assertion), env), { enforced: true, ok: true });
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(assertion), env), { enforced: true, ok: true });
  assert.equal(calls.length, 1, "同一 team 的公钥应被缓存复用");
  assert.equal(calls[0].url, `https://${team}.cloudflareaccess.com/cdn-cgi/access/certs`);
});

test("公钥轮换：未知 kid 在刷新节流窗口结束后重新拉取并通过",  async () => {
  const { verifyAccessAssertion } = await importAccess();
  const first = await generateKeyPair("rot-kid-1");
  const second = await generateKeyPair("rot-kid-2");
  const team = "rotacme";
  const env = accessEnv(team, "aud-rot");

  const firstAssertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "rot-kid-1" },
    basePayload(team, "aud-rot"),
    first.pair.privateKey
  );
  const secondAssertion = await signJwt(
    { alg: "RS256", typ: "JWT", kid: "rot-kid-2" },
    basePayload(team, "aud-rot"),
    second.pair.privateKey
  );

  let call = 0;
  const calls = stubFetch(() => {
    call += 1;
    return certsResponse(call === 1 ? [first.jwk] : [second.jwk]);
  });

  // 第一次：拉取 kid-1 并校验通过，写入缓存。
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(firstAssertion), env), { enforced: true, ok: true });
  assert.equal(calls.length, 1);

  // 第二次：缓存新鲜时新 kid 无法命中，且不会反复拉取（有界）。
  assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(secondAssertion), env), { enforced: true, ok: false });
  assert.equal(calls.length, 1, "缓存新鲜时不得重复拉取公钥");

  // 第三次：模拟缓存超过 60 秒后发生密钥轮换，应重新拉取并校验通过。
  const realNow = Date.now;
  try {
    Date.now = () => realNow() + 61_000;
    assert.deepEqual(await verifyAccessAssertion(requestWithAssertion(secondAssertion), env), { enforced: true, ok: true }, "轮换后的新 kid 应校验通过");
  } finally {
    Date.now = realNow;
  }
  assert.equal(calls.length, 2, "未知 kid 在 60 秒节流后应重新拉取一次公钥");
});
