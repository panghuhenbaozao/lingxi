import { renderDashboardHTML } from "./dashboard.js";
import { verifyAccessAssertion } from "./access.js";

const VERSION = "5.3.0";
const ACCESS_TTL_SEC = 86400;
const REFRESH_TTL_SEC = 86400 * 30;
const AUTH_CODE_TTL_SEC = 120;
const DEVICE_CHALLENGE_TTL_SEC = 120;
const DEVICE_TIMESTAMP_WINDOW_SEC = 300;
const PBKDF2_ITERATIONS = 100000;

const BUILTIN_PACKS = [
  {
    id: "tech_dev",
    name: "科技与程序员高频词包",
    category: "科技研发",
    author: "Lingxi Open Community",
    version: "1.4.0",
    description: "大模型、云原生、iOS/Swift、Cloudflare Workers 高频术语与快捷短语",
    tsv: "dm\t大模型\nllm\t大语言模型\nk8s\tKubernetes\nsw\tSwiftUI\ncf\tCloudflare Workers\ngit\tGitHub Actions\napi\tRESTful API\ne2ee\t端到端零知识加密\nsql\tSQLite D1\n"
  },
  {
    id: "business_office",
    name: "职场商务与高情商沟通词包",
    category: "商务职场",
    author: "Lingxi Open Community",
    version: "1.2.0",
    description: "周报、邮件、会议纪要与高频商务礼貌用语",
    tsv: "sd\t收到，马上处理\nxk\t辛苦了，感谢支持\nhy\t会议纪要如下\njz\t进展同步一下\nqr\t麻烦确认一下\ngx\t感谢您的耐心配合\n"
  },
  {
    id: "daily_slang",
    name: "日常社交与流行表达词包",
    category: "日常社交",
    author: "Lingxi Open Community",
    version: "1.1.0",
    description: "轻松日常聊天高频词组与温暖回复",
    tsv: "wsm\t为什么呀\nzaima\t在吗方便聊两句吗\nhde\t好的没问题\nxie\t太感谢啦\nwanan\t晚安好梦\n"
  }
];

const enc = new TextEncoder();
const dec = new TextDecoder();
const toHex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
const fromHex = (h) => {
  const o = new Uint8Array(h.length / 2);
  for (let i = 0; i < o.length; i++) o[i] = parseInt(h.slice(i * 2, i * 2 + 2), 16);
  return o;
};
const randHex = (n) => {
  const a = new Uint8Array(n);
  crypto.getRandomValues(a);
  return toHex(a);
};
const b64uEnc = (b) => {
  let s = "";
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};
const b64uDec = (s) => {
  const p = s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4);
  const bin = atob(p);
  const o = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) o[i] = bin.charCodeAt(i);
  return o;
};
const eqSafe = (a, b) => {
  const ab = enc.encode(String(a));
  const bb = enc.encode(String(b));
  if (ab.length !== bb.length) return false;
  let d = 0;
  for (let i = 0; i < ab.length; i++) d |= ab[i] ^ bb[i];
  return d === 0;
};
// Constant-time secret comparison for high-entropy secrets (ADMIN_TOKEN, HMAC tags).
// Unlike eqSafe, it does NOT early-return on length: it iterates over the longer
// input with zero-padding so timing does not depend on a length mismatch, and
// reports equality only from the accumulated XOR delta.
const ctEqualSecret = (a, b) => {
  const ab = enc.encode(String(a ?? ""));
  const bb = enc.encode(String(b ?? ""));
  const n = Math.max(ab.length, bb.length);
  if (n === 0) return false;
  let d = ab.length ^ bb.length;
  for (let i = 0; i < n; i++) d |= (ab[i] || 0) ^ (bb[i] || 0);
  return d === 0;
};
const sha256 = async (t) => toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(t))));
const hmacSha256Hex = async (data, secret) => {
  const k = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(new Uint8Array(await crypto.subtle.sign("HMAC", k, enc.encode(data))));
};
const nowSec = () => Math.floor(Date.now() / 1000);

// P1-5: idempotency keys for authenticated mutating POST routes.
const IDEMPOTENCY_KEY_RE = /^[A-Za-z0-9_-]{16,64}$/;
const IDEMPOTENCY_TTL_SEC = 24 * 3600;
const IDEMPOTENT_POST_ROUTES = new Set([
  "/api/v1/analytics/typing-events",
  "/api/v1/analytics/api-usage",
  "/api/v1/analytics/lexicon-habits",
  "/api/v1/compliance/consent",
  "/api/v1/auth/api-key/rotate",
  "/api/v1/auth/password/change"
]);
const EVENT_ID_RE = /^[A-Za-z0-9._:-]{1,64}$/;
const ANALYTICS_CLIENT_TS_WINDOW_SEC = 7 * 86400;
const B2B_AUDIT_RETENTION_SEC = 180 * 86400;
const L3_REPLAY_WINDOW_SEC = 300;
const MAX_L3_SEEN_NONCES = 10000;
const L3_SEEN_NONCES = new Map();
const initializedIdempotencyDBs = new WeakSet();
const initializedAuthDBs = new WeakSet();

const clampAnalyticsTimestamp = (raw, now) => {
  if (raw === undefined || raw === null || raw === "") return now;
  const n = typeof raw === "number" ? raw : Number(raw);
  if (!Number.isFinite(n)) return now;
  const v = Math.trunc(n);
  const lo = now - ANALYTICS_CLIENT_TS_WINDOW_SEC;
  if (v < lo) return lo;
  if (v > now) return now;
  return v;
};

const normalizeEventId = (raw) => {
  if (raw === undefined || raw === null || raw === "") return { ok: true, value: null };
  if (typeof raw !== "string" || !EVENT_ID_RE.test(raw)) return { ok: false, value: null };
  return { ok: true, value: raw };
};

async function ensureIdempotencyTable(env) {
  if (env?.DB && typeof env.DB === "object" && initializedIdempotencyDBs.has(env.DB)) return;
  try {
    await env.DB.prepare(
      "CREATE TABLE IF NOT EXISTS idempotency_keys (user_id TEXT NOT NULL, idem_key TEXT NOT NULL, endpoint TEXT NOT NULL, request_hash TEXT NOT NULL, status INTEGER NOT NULL, body TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (user_id, idem_key))"
    ).run();
    await env.DB.prepare("CREATE INDEX IF NOT EXISTS idx_idempotency_keys_created ON idempotency_keys(created_at)").run();
    if (env?.DB && typeof env.DB === "object") initializedIdempotencyDBs.add(env.DB);
  } catch {
    // Migration 0006 covers production; test stubs may not implement DDL.
  }
}

async function purgeExpiredIdempotencyKeys(env, now) {
  try {
    await env.DB.prepare("DELETE FROM idempotency_keys WHERE created_at < ?")
      .bind(now - IDEMPOTENCY_TTL_SEC)
      .run();
  } catch {
    // Migration 0006 may not be applied yet (or a test stub lacks the table).
  }
}

async function purgeExpiredB2bAuditLogs(env, now) {
  try {
    await env.DB.prepare("DELETE FROM b2b_audit_logs WHERE created_at < ?")
      .bind(now - B2B_AUDIT_RETENTION_SEC)
      .run();
  } catch {
    // Keep cleanup best-effort so it cannot block other scheduled purges.
  }
}

function pruneL3Nonces(now) {
  for (const [k, exp] of L3_SEEN_NONCES) {
    if (exp < now) L3_SEEN_NONCES.delete(k);
  }
  while (L3_SEEN_NONCES.size >= MAX_L3_SEEN_NONCES) {
    const oldest = L3_SEEN_NONCES.keys().next().value;
    if (oldest === undefined) break;
    L3_SEEN_NONCES.delete(oldest);
  }
}

function isL3NonceFresh(nonce, ts) {
  const now = nowSec();
  if (!Number.isFinite(ts) || Math.abs(now - ts) > L3_REPLAY_WINDOW_SEC) return false;
  if (L3_SEEN_NONCES.size > 0) {
    const exp = L3_SEEN_NONCES.get(nonce);
    if (exp !== undefined && exp >= now) return false;
  }
  return true;
}

function recordL3Nonce(nonce) {
  const now = nowSec();
  pruneL3Nonces(now);
  if (L3_SEEN_NONCES.has(nonce)) return false;
  L3_SEEN_NONCES.set(nonce, now + L3_REPLAY_WINDOW_SEC);
  return true;
}

async function readRequestBodyLimited(request, maxBytes) {
  const clHeader = request.headers.get("Content-Length");
  if (clHeader !== null) {
    const declaredLen = Number(clHeader);
    if (!Number.isFinite(declaredLen) || declaredLen > maxBytes) {
      throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
    }
  }
  if (!request.body) return "";
  const t = await request.clone().text();
  if (enc.encode(t).length > maxBytes) {
    throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
  }
  return t;
}

async function consumeBodyTextLimited(request, maxBytes) {
  const clHeader = request.headers.get("Content-Length");
  if (clHeader !== null) {
    const declaredLen = Number(clHeader);
    if (!Number.isFinite(declaredLen) || declaredLen > maxBytes) {
      throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
    }
  }
  const t = await request.text();
  if (enc.encode(t).length > maxBytes) {
    throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
  }
  return t;
}

// P1-10: optional L3 HMAC transport signature parity with the Python reference server.
// Format: hex(HMAC-SHA256(signingKey, rawBody || "|" || ts || "|" || nonce)).
// Signing key is X-API-Key (or Bearer lx_live_ token) or env LINGXI_L3_SIGNING_SECRET.
async function verifyL3RequestIfPresent(request, method, env) {
  if (method !== "POST") return null;
  const tsHdr = request.headers.get("X-Lingxi-Timestamp");
  const nonceHdr = request.headers.get("X-Lingxi-Nonce");
  const sigHdr = request.headers.get("X-Lingxi-Signature");
  if (!tsHdr && !nonceHdr && !sigHdr) return null;
  const reject = () => eres(401, "INVALID_SIGNATURE_OR_REPLAY", "L3 签名校验失败或命中 5 分钟防重放拦截");
  if (!tsHdr || !nonceHdr || !sigHdr) return reject();
  const tsTrim = tsHdr.trim();
  if (!/^[+-]?\d+$/.test(tsTrim)) return reject();
  const ts = parseInt(tsTrim, 10);
  if (!Number.isSafeInteger(ts)) return reject();
  let signingSecret = (request.headers.get("X-API-Key") || "").trim();
  if (!signingSecret) {
    const ah = request.headers.get("Authorization") || "";
    if (ah.startsWith("Bearer ")) {
      const token = ah.slice(7).trim();
      if (token.startsWith("lx_live_")) signingSecret = token;
    }
  }
  if (!signingSecret) signingSecret = String(env?.LINGXI_L3_SIGNING_SECRET || env?.L3_SIGNING_SECRET || "").trim();
  if (!signingSecret) return reject();
  if (!isL3NonceFresh(nonceHdr, ts)) return reject();
  const maxBytes = new URL(request.url).pathname.startsWith("/api/v1/auth/") ? MAX_AUTH_BODY_BYTES : MAX_BODY_BYTES;
  const rawBody = await readRequestBodyLimited(request, maxBytes);
  const expected = await hmacSha256Hex(`${rawBody}|${ts}|${nonceHdr}`, signingSecret);
  if (!ctEqualSecret(expected, sigHdr.trim())) return reject();
  if (!recordL3Nonce(nonceHdr)) return reject();
  return null;
}

function applyCorsPolicy(request, env, response) {
  const raw = String(env?.CORS_ORIGIN || "").trim();
  if (!raw) return response;
  const allow = raw.split(",").map((s) => s.trim()).filter(Boolean);
  const origin = (request.headers.get("Origin") || "").trim();
  const headers = new Headers(response.headers);
  headers.delete("Access-Control-Allow-Origin");
  if (origin && allow.includes(origin)) {
    headers.set("Access-Control-Allow-Origin", origin);
    headers.set("Vary", "Origin");
  }
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers
  });
}
const randB64u = (n) => {
  const a = new Uint8Array(n);
  crypto.getRandomValues(a);
  return b64uEnc(a);
};
// D1 run() returns { meta: { changes }, success }；部分测试桩返回 { meta: { changes: 1 } } 或 { changes: 1 }。
const rowChanges = (res) => {
  const n = res?.meta?.changes ?? res?.changes ?? 0;
  return Number.isFinite(Number(n)) ? Number(n) : 0;
};
// 嵌入 <script> 的 JSON 常量：转义 "<" 防止 </script> 提前闭合脚本标签。
const scriptJson = (v) => JSON.stringify(v).replace(/</g, "\\u003c");
const PASSKEY_STATE_RE = /^[A-Za-z0-9_-]{32,64}$/;
const PASSKEY_CODE_CHALLENGE_RE = /^[A-Za-z0-9_-]{43}$/;
const AUTH_DEVICE_ID_RE = /^[A-Za-z0-9._-]{1,64}$/;
const AUTH_CODE_RE = /^[A-Za-z0-9_-]{43}$/;
const CODE_VERIFIER_RE = /^[A-Za-z0-9._~-]{43,128}$/;
const HARDWARE_ID_RE = /^[0-9a-f]{32}$/;

function derToP1363(der) {
  if (der.length === 64) return der;
  let offset = 0;
  if (der[offset++] !== 0x30) throw new Error("Invalid DER sequence");
  let seqLen = der[offset++];
  if (seqLen & 0x80) offset += (seqLen & 0x7f);
  if (der[offset++] !== 0x02) throw new Error("Invalid DER R");
  const rLen = der[offset++];
  const rBytes = der.slice(offset, offset + rLen);
  offset += rLen;
  if (der[offset++] !== 0x02) throw new Error("Invalid DER S");
  const sLen = der[offset++];
  const sBytes = der.slice(offset, offset + sLen);
  const out = new Uint8Array(64);
  const rTrim = rBytes.length > 32 ? rBytes.slice(rBytes.length - 32) : rBytes;
  const sTrim = sBytes.length > 32 ? sBytes.slice(sBytes.length - 32) : sBytes;
  out.set(rTrim, 32 - rTrim.length);
  out.set(sTrim, 64 - sTrim.length);
  return out;
}

async function ensureAuthTables(env) {
  if (env?.DB && typeof env.DB === "object" && initializedAuthDBs.has(env.DB)) return;
  const bestEffort = async (sql) => {
    try {
      await env.DB.prepare(sql).run();
    } catch {
      // 已存在/已添加的列或表在 D1 上会抛错；迁移已覆盖生产库，这里仅是测试/旧库兜底。
    }
  };
  await bestEffort(
    "CREATE TABLE IF NOT EXISTS passkey_credentials (cred_id TEXT PRIMARY KEY, user_id TEXT NOT NULL, public_key_spki_b64 TEXT NOT NULL, label TEXT DEFAULT '', sign_count INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)"
  );
  await bestEffort(
    "CREATE TABLE IF NOT EXISTS passkey_challenges (id TEXT PRIMARY KEY, challenge TEXT NOT NULL, expires_at INTEGER NOT NULL, mode TEXT NOT NULL DEFAULT 'login', state TEXT NOT NULL DEFAULT '', code_challenge TEXT NOT NULL DEFAULT '', device_id TEXT NOT NULL DEFAULT '')"
  );
  await bestEffort("ALTER TABLE passkey_credentials ADD COLUMN sign_count INTEGER NOT NULL DEFAULT 0");
  await bestEffort("ALTER TABLE passkey_challenges ADD COLUMN mode TEXT NOT NULL DEFAULT 'login'");
  await bestEffort("ALTER TABLE passkey_challenges ADD COLUMN state TEXT NOT NULL DEFAULT ''");
  await bestEffort("ALTER TABLE passkey_challenges ADD COLUMN code_challenge TEXT NOT NULL DEFAULT ''");
  await bestEffort("ALTER TABLE passkey_challenges ADD COLUMN device_id TEXT NOT NULL DEFAULT ''");
  await bestEffort(
    "CREATE TABLE IF NOT EXISTS auth_codes (code_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, state TEXT NOT NULL, code_challenge TEXT NOT NULL, device_id TEXT NOT NULL, mode TEXT NOT NULL, expires_at INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)"
  );
  await bestEffort("CREATE INDEX IF NOT EXISTS idx_auth_codes_expires ON auth_codes(expires_at)");
  await bestEffort(
    "CREATE TABLE IF NOT EXISTS device_challenges (id TEXT PRIMARY KEY, hardware_id TEXT NOT NULL, nonce TEXT NOT NULL UNIQUE, expires_at INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)"
  );
  await bestEffort("CREATE INDEX IF NOT EXISTS idx_device_challenges_expires ON device_challenges(expires_at)");
  if (env?.DB && typeof env.DB === "object") initializedAuthDBs.add(env.DB);
}

async function ensurePasskeyTables(env) {
  await ensureAuthTables(env);
}

async function createAuthCode(env, userId, state, codeChallenge, deviceId, mode, now = nowSec()) {
  const code = randB64u(32);
  const codeHash = await sha256(code);
  // 先清理过期码，再写入新码（避免清理语句误删刚签发的 120 秒 TTL 授权码）。
  await env.DB.prepare("DELETE FROM auth_codes WHERE expires_at < ?").bind(now).run();
  await env.DB.prepare(
    "INSERT INTO auth_codes (code_hash, user_id, state, code_challenge, device_id, mode, expires_at, used, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)"
  ).bind(codeHash, userId, state, codeChallenge, deviceId, mode, now + AUTH_CODE_TTL_SEC, now).run();
  return code;
}

function passkeyExpectedOrigins(url, rpId) {
  const expectedOrigins = new Set([url.origin, `https://${url.hostname}`, `https://${rpId}`]);
  if (url.hostname === "localhost" || url.hostname === "127.0.0.1") {
    expectedOrigins.add(`http://${url.host}`);
    expectedOrigins.add(`http://${url.hostname}`);
  }
  return expectedOrigins;
}

function renderApplePasskeyHTML(rpId, defaultDevId, nonce, state = "", codeChallenge = "", configOk = true) {
  const disabledAttr = configOk ? "" : " disabled";
  const initialMsg = configOk ? "首次登录请点上方黑色按钮，老用户点蓝色按钮" : "链接参数无效或已过期，请返回灵犀 App 重新发起登录";
  return `<!DOCTYPE html><html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"><title>通过 Apple 通行密钥登录灵犀</title>
<style>
:root{color-scheme:light dark;--bg:#F2F2F7;--card:#FFFFFF;--ink:#000;--mut:#6E6E73;--blue:#007AFF;--btn:#000;--btnt:#FFF;--bd:#E5E5EA}
@media(prefers-color-scheme:dark){:root{--bg:#000;--card:#1C1C1E;--ink:#FFF;--mut:#98989D;--blue:#0A84FF;--btn:#FFF;--btnt:#000;--bd:#38383A}}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;background:var(--bg);color:var(--ink);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","PingFang SC",sans-serif}
.card{width:100%;max-width:400px;background:var(--card);border:1px solid var(--bd);border-radius:22px;padding:26px 22px;box-shadow:0 12px 32px rgba(0,0,0,.12)}
.logo{font-size:38px;text-align:center;margin-bottom:8px}h1{margin:0 0 8px;font-size:22px;text-align:center}
p{margin:0 0 18px;font-size:13.5px;color:var(--mut);text-align:center;line-height:1.5}
.in{width:100%;padding:12px 14px;border-radius:12px;border:1px solid var(--bd);background:var(--bg);color:var(--ink);font-size:15px;margin-bottom:12px}
.btn{width:100%;padding:14px;border:none;border-radius:13px;font-size:16px;font-weight:600;cursor:pointer;margin-bottom:10px;display:flex;align-items:center;justify-content:center;gap:8px}
.btn:disabled{opacity:.45;cursor:not-allowed}
.btn-apple{background:var(--btn);color:var(--btnt)}.btn-sub{background:var(--blue);color:#FFF}
.msg{margin-top:8px;font-size:13px;text-align:center;min-height:20px;color:var(--mut)}.err{color:#FF453A}.ok{color:#30D158}
</style></head><body><div class="card">
<div class="logo"></div>
<h1>Apple iCloud 通行密钥登录</h1>
<p>凭证通过 iOS 系统面容 ID 加密保存于您的 Apple ID iCloud 钥匙串，跨 iPhone / iPad / Mac 自动同步，并直连灵犀 Cloudflare 云端词库。</p>
<input id="nick" class="in" placeholder="昵称（首次创建时可选填，如：我的 iPhone）" maxlength="24"/>
<button class="btn btn-apple" data-action="doRegister"${disabledAttr}> 首次使用：用 Apple ID 创建通行密钥并登录</button>
<button class="btn btn-sub" data-action="doLogin"${disabledAttr}>🔑 已有通行密钥：刷面容 ID 直接登录</button>
<div id="st" class="msg${configOk ? "" : " err"}">${initialMsg}</div>
</div><script nonce="${nonce}">
const RP_ID = ${scriptJson(rpId)};
const DEV_ID = ${scriptJson(defaultDevId)};
const STATE = ${scriptJson(state)};
const CODE_CHALLENGE = ${scriptJson(codeChallenge)};
const CONFIG_OK = ${configOk ? "true" : "false"};
const st = (m, cls='') => { const e=document.getElementById('st'); e.textContent=m; e.className='msg '+cls; };
const b64uToBuf = s => Uint8Array.from(atob(s.replace(/-/g,'+').replace(/_/g,'/')+'==='.slice((s.length+3)%4)), c=>c.charCodeAt(0));
const bufToB64u = b => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\\+/g,'-').replace(/\\//g,'_').replace(/=+$/,'');
const authCallbackURL = out => 'lingxi://auth-callback?code=' + encodeURIComponent(out.authCode) + '&state=' + encodeURIComponent(out.state);

async function doRegister() {
  if (!CONFIG_OK) { st('链接参数无效或已过期，请返回灵犀 App 重新发起登录', 'err'); return; }
  try {
    st('正在拉起系统面容 ID 与 iCloud 钥匙串…');
    const nick = (document.getElementById('nick').value || '').trim() || 'Apple 用户';
    const chRes = await fetch('/api/v1/auth/passkey/challenge', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({ mode:'register', state:STATE, codeChallenge:CODE_CHALLENGE, deviceID:DEV_ID }) });
    const ch = await chRes.json();
    if (!chRes.ok) throw new Error(ch?.error?.message || '获取挑战失败');
    const cred = await navigator.credentials.create({
      publicKey: {
        rp: { name: '灵犀输入法 (Lingxi Cloud)', id: RP_ID },
        user: { id: b64uToBuf(ch.userHandle), name: nick + ' (Apple iCloud)', displayName: nick },
        challenge: b64uToBuf(ch.challenge),
        pubKeyCredParams: [{ type:'public-key', alg:-7 }],
        authenticatorSelection: { authenticatorAttachment:'platform', residentKey:'required', userVerification:'required' },
        timeout: 60000, attestation: 'none'
      }
    });
    const spki = cred.response.getPublicKey ? cred.response.getPublicKey() : null;
    if (!spki) throw new Error('当前浏览器不支持导出通行密钥公钥');
    const regRes = await fetch('/api/v1/auth/passkey/register', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        challengeID: ch.challengeID,
        credentialID: cred.id,
        publicKeySPKI: bufToB64u(spki),
        username: nick,
        deviceID: DEV_ID,
        state: STATE,
        clientDataJSON: bufToB64u(cred.response.clientDataJSON),
        authenticatorData: bufToB64u(cred.response.getAuthenticatorData())
      })
    });
    const out = await regRes.json();
    if (!regRes.ok) throw new Error(out?.error?.message || '注册失败');
    st('✓ 通行密钥已绑定 iCloud，正在返回灵犀 App…', 'ok');
    location.href = authCallbackURL(out);
  } catch (e) { st('提示：' + (e.message || e), 'err'); }
}

async function doLogin() {
  if (!CONFIG_OK) { st('链接参数无效或已过期，请返回灵犀 App 重新发起登录', 'err'); return; }
  try {
    st('正在拉起系统面容 ID 验证通行密钥…');
    const chRes = await fetch('/api/v1/auth/passkey/challenge', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({ mode:'login', state:STATE, codeChallenge:CODE_CHALLENGE, deviceID:DEV_ID }) });
    const ch = await chRes.json();
    if (!chRes.ok) throw new Error(ch?.error?.message || '获取挑战失败');
    const assertion = await navigator.credentials.get({
      publicKey: { rpId: RP_ID, challenge: b64uToBuf(ch.challenge), userVerification:'required', timeout: 60000 }
    });
    const verRes = await fetch('/api/v1/auth/passkey/verify', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        challengeID: ch.challengeID,
        credentialID: assertion.id,
        clientDataJSON: bufToB64u(assertion.response.clientDataJSON),
        authenticatorData: bufToB64u(assertion.response.authenticatorData),
        signature: bufToB64u(assertion.response.signature),
        deviceID: DEV_ID,
        state: STATE
      })
    });
    const out = await verRes.json();
    if (!verRes.ok) throw new Error(out?.error?.message || '验签失败');
    st('✓ 面容 ID 验证通过，正在返回灵犀 App…', 'ok');
    location.href = authCallbackURL(out);
  } catch (e) { st('提示：' + (e.message || e), 'err'); }
}
document.querySelector('[data-action="doRegister"]').addEventListener('click', doRegister);
document.querySelector('[data-action="doLogin"]').addEventListener('click', doLogin);
</script></body></html>`;
}

async function hashPw(pw, salt = randHex(16)) {
  const k = await crypto.subtle.importKey("raw", enc.encode(pw), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt: fromHex(salt), iterations: PBKDF2_ITERATIONS, hash: "SHA-256" },
    k,
    256
  );
  return `pbkdf2_sha256$${PBKDF2_ITERATIONS}$${salt}$${toHex(new Uint8Array(bits))}`;
}

async function verifyPw(pw, stored) {
  if (!stored || !stored.startsWith("pbkdf2_sha256$")) return false;
  const parts = stored.split("$");
  if (parts.length !== 4) return false;
  const k = await crypto.subtle.importKey("raw", enc.encode(pw), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt: fromHex(parts[2]), iterations: parseInt(parts[1], 10), hash: "SHA-256" },
    k,
    256
  );
  return ctEqualSecret(toHex(new Uint8Array(bits)), parts[3]);
}

async function hmacSign(data, secret) {
  const k = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return b64uEnc(new Uint8Array(await crypto.subtle.sign("HMAC", k, enc.encode(data))));
}

async function signToken(uid, dev, sid, secret) {
  const iat = nowSec();
  const exp = iat + ACCESS_TTL_SEC;
  const body = b64uEnc(enc.encode(JSON.stringify({ sub: uid, dev, sid, iat, exp })));
  return { token: `lxt.${body}.${await hmacSign(body, secret)}`, exp };
}

async function verifyToken(token, secret) {
  if (!token || !token.startsWith("lxt.")) return null;
  const p = token.split(".");
  if (p.length !== 3) return null;
  if (!ctEqualSecret(p[2], await hmacSign(p[1], secret))) return null;
  try {
    const o = JSON.parse(dec.decode(b64uDec(p[1])));
    return o.sub && (!o.exp || o.exp >= nowSec()) ? o : null;
  } catch {
    return null;
  }
}

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-API-Key, X-Admin-Token, X-Service-Key, X-Lingxi-Timestamp, X-Lingxi-Nonce, X-Lingxi-Signature, X-Relay-Channel-Secret, Idempotency-Key"
};
const MAX_BODY_BYTES = 4 * 1024 * 1024;
const MAX_AUTH_BODY_BYTES = 256 * 1024;
const MAX_SYNC_PUSH_CHANGES = 200;
const MAX_SYNC_NAMESPACE_CHARS = 64;
const MAX_SYNC_KEY_CHARS = 256;
const MAX_SYNC_DEVICE_ID_CHARS = 128;
const MAX_SYNC_CIPHERTEXT_CHARS = 2 * 1024 * 1024;
const MAX_SYNC_LAMPORT_TS = Number.MAX_SAFE_INTEGER;
const MAX_SYNC_SCHEMA_VERSION = 2147483647;
const MAX_TYPING_EVENTS_BATCH = 100;
const MAX_API_USAGE_BATCH = 100;
const MAX_LEXICON_HABITS_WORDS = 200;
const MAX_LEXICON_HABITS_WORD_CHARS = 64;
const MAX_LEXICON_HABITS_DOMAIN_KEYS = 50;
const ANALYTICS_RATE_WINDOW_SEC = 3600;
const B2B_RATE_WINDOW_SEC = 60;
const RATE_LIMIT_MAX_WINDOW_SEC = 3600;
const HTML_SECURITY_HEADERS_BASE = {
  "X-Frame-Options": "DENY",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer"
};

// 每次渲染 HTML 生成一次性 nonce；script-src 用 nonce 授权，移除 unsafe-inline。
const newCspNonce = () => randHex(16);
const htmlSecurityHeaders = (nonce) => ({
  ...HTML_SECURITY_HEADERS_BASE,
  "Content-Security-Policy": `default-src 'self'; script-src 'self' 'nonce-${nonce}'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'`
});
const jres = (d, s = 200, extraHeaders = null) =>
  new Response(JSON.stringify(d), {
    status: s,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...CORS, ...(extraHeaders || {}) }
  });
const eres = (s, c, m, extraFields = null, extraHeaders = null) =>
  jres({ error: { code: c, message: m, ...(extraFields || {}) } }, s, extraHeaders);

function maskEmail(email) {
  const s = String(email || "").trim();
  const at = s.indexOf("@");
  if (at <= 1) return s ? "***" : "";
  return `${s.slice(0, Math.min(2, at))}***${s.slice(at)}`;
}

// 将 consent_records 明细聚合成计数，避免在 overview 里回传 userID/scope/时间戳等明细。
function buildConsentSummary(rows) {
  const byScope = new Map();
  let granted = 0;
  let revoked = 0;
  for (const r of rows) {
    const scope = String(r.scope || "unknown");
    if (!byScope.has(scope)) byScope.set(scope, { scope, granted: 0, revoked: 0 });
    const entry = byScope.get(scope);
    if (Number(r.granted) === 1) { entry.granted += 1; granted += 1; } else { entry.revoked += 1; revoked += 1; }
  }
  return {
    total: rows.length,
    granted,
    revoked,
    byScope: [...byScope.values()].sort((a, b) => b.granted + b.revoked - (a.granted + a.revoked))
  };
}

function checkAdminAccess(request, env) {
  const expected = String(env.ADMIN_TOKEN || "").trim();
  if (!expected) return { configured: false, authorized: false };
  const hdrToken = (request.headers.get("X-Admin-Token") || "").trim();
  const auth = request.headers.get("Authorization") || "";
  const bearer = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  const provided = hdrToken || bearer;
  return { configured: true, authorized: Boolean(provided && ctEqualSecret(provided, expected)) };
}

// 管理路由的统一准入：先过 Cloudflare Access（若配置），再校验 ADMIN_TOKEN。
// 导出以便 Node 集成测试直接覆盖「合法 ADMIN_TOKEN 仍被 Access 拒绝」等场景。
export async function requireAdmin(request, env, actionLabel) {
  let access;
  try {
    access = await verifyAccessAssertion(request, env);
  } catch (err) {
    // Access 配置残缺/公钥不可用等 misconfiguration：fail-closed 503，不降级为放行。
    if (err && err.status && err.code) return eres(err.status, err.code, err.message);
    throw err;
  }
  if (access.enforced && !access.ok) {
    return eres(403, "ACCESS_DENIED", `${actionLabel}需要通过 Cloudflare Access 校验（Cf-Access-Jwt-Assertion）`);
  }
  const admin = checkAdminAccess(request, env);
  if (!admin.configured) {
    return eres(503, "ADMIN_NOT_CONFIGURED", `${actionLabel}需要服务端先配置 ADMIN_TOKEN 环境变量（已启用 fail-closed 安全保护）`);
  }
  if (!admin.authorized) {
    return eres(401, "ADMIN_AUTH_REQUIRED", `${actionLabel}需要提供有效的管理员 X-Admin-Token`);
  }
  return null;
}

function requireAnalyticsConsent(auth) {
  if (Number(auth?.user?.analytics_opt_in || 0) !== 1) {
    return eres(403, "CONSENT_REQUIRED", "未开启打字分析授权（typing_analytics），服务端已拒绝接收；请先在设置中显式授权");
  }
  return null;
}

const relayRateBuckets = new Map();
const authRateBuckets = new Map();

function allowBucket(buckets, key, maxCalls, windowSec, maxBuckets) {
  const now = nowSec();
  let arr = buckets.get(key) || [];
  arr = arr.filter((ts) => now - ts < windowSec);
  if (arr.length >= maxCalls) {
    buckets.set(key, arr);
    return false;
  }
  arr.push(now);
  buckets.set(key, arr);
  if (buckets.size > maxBuckets) {
    for (const [k, v] of buckets.entries()) {
      if (!v.length || now - v[v.length - 1] >= windowSec) buckets.delete(k);
    }
  }
  return true;
}

function checkRelayRateLimit(ip, kind, maxCalls = 45, windowSec = 60) {
  return allowBucket(relayRateBuckets, `${kind}:ip:${ip || "unknown"}`, maxCalls, windowSec, 500);
}

function checkRelayChannelRateLimit(channelId, kind, maxCalls = 60, windowSec = 60) {
  return allowBucket(relayRateBuckets, `${kind}:ch:${channelId}`, maxCalls, windowSec, 500);
}

const RELAY_CIPHER_PREFIX = "LXRL2:";
const RELAY_CHANNEL_DOMAIN = "lingxi-relay-channel.v2|";
const RELAY_SECRET_RE = /^[A-Za-z0-9_-]{43}$/;
const RELAY_ITEM_ID_RE = /^[0-9a-f]{32}$/;
const RELAY_MAX_CIPHERTEXT_BYTES = 12 + 16 + 8192;
const RELAY_MAX_WIRE_CHARS = 16384;
const RELAY_MAX_TTL_SEC = 900;

function parseRelaySecret(raw) {
  const s = String(raw || "").trim();
  if (!RELAY_SECRET_RE.test(s)) return null;
  let bytes;
  try {
    bytes = b64uDec(s);
  } catch {
    return null;
  }
  if (!bytes || bytes.length !== 32) return null;
  if (b64uEnc(bytes) !== s) return null;
  return { secret: s, bytes };
}

async function relayChannelId(secretBytes) {
  const domain = enc.encode(RELAY_CHANNEL_DOMAIN);
  const buf = new Uint8Array(domain.length + secretBytes.length);
  buf.set(domain, 0);
  buf.set(secretBytes, domain.length);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", buf));
  return b64uEnc(digest);
}

async function requireRelayAuth(request) {
  const hdr = (request.headers.get("X-Relay-Channel-Secret") || "").trim();
  const auth = request.headers.get("Authorization") || "";
  const bearer = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  const parsed = parseRelaySecret(hdr || bearer);
  if (!parsed) return null;
  return { secret: parsed.secret, channelId: await relayChannelId(parsed.bytes) };
}

function isValidRelayCiphertext(value) {
  if (typeof value !== "string" || !value.startsWith(RELAY_CIPHER_PREFIX)) return false;
  if (value.length > RELAY_MAX_WIRE_CHARS) return false;
  const b64 = value.slice(RELAY_CIPHER_PREFIX.length);
  if (!b64 || b64.length % 4 !== 0) return false;
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(b64)) return false;
  let rawLen;
  try {
    const bin = atob(b64);
    if (btoa(bin) !== b64) return false;
    rawLen = bin.length;
  } catch {
    return false;
  }
  return rawLen >= 12 + 16 + 1 && rawLen <= RELAY_MAX_CIPHERTEXT_BYTES;
}

function isValidRelaySender(value) {
  if (typeof value !== "string") return false;
  if (!value || value.length > 64 || value.includes("|")) return false;
  return !/[\u0000-\u001f\u007f]/.test(value);
}

async function purgeExpiredRelayRows(env, now) {
  await env.DB.prepare("DELETE FROM clipboard_relays_v2 WHERE expires_at <= ?").bind(now).run();
}

function checkAuthRateLimit(ip, action, maxCalls = 20, windowSec = 60) {
  return allowBucket(authRateBuckets, `auth:${action}:${ip || "unknown"}`, maxCalls, windowSec, 1000);
}

function rateLimitResponse(message = "认证或请求过于频繁，请稍后再试") {
  return eres(429, "RATE_LIMITED", message, null, { "Retry-After": "60" });
}

function dbRateLimitResponse(retryAfter, message = "请求过于频繁，请稍后再试") {
  const seconds = Number.isFinite(Number(retryAfter)) && Number(retryAfter) > 0 ? Math.ceil(Number(retryAfter)) : 60;
  return eres(429, "RATE_LIMITED", message, null, { "Retry-After": String(seconds) });
}

// P1-8: DB-backed fixed-window limiter shared across Worker isolates.
// One atomic UPSERT statement increments the window counter only while count < limit; when the
// conditional update is skipped RETURNING yields no row (D1 first() -> null) and the call is denied.
async function consumeRateLimit(env, bucket, limit, windowSec, now = nowSec()) {
  const maxCalls = Math.min(1000, Math.max(1, Math.trunc(Number(limit) || 0) || 1));
  const windowStart = Math.floor(now / windowSec) * windowSec;
  const res = await env.DB.prepare(
    "INSERT INTO rate_limit_windows (bucket, window_start, count) VALUES (?, ?, 1) ON CONFLICT(bucket, window_start) DO UPDATE SET count = rate_limit_windows.count + 1 WHERE rate_limit_windows.count < ? RETURNING count"
  ).bind(bucket, windowStart, maxCalls).all();
  const row = (res?.results || [])[0] || null;
  const count = Number(row?.count ?? 0);
  if (count > 0 && count <= maxCalls) return { allowed: true, retryAfter: 0 };
  return { allowed: false, retryAfter: Math.max(1, windowStart + windowSec - now) };
}

async function purgeExpiredRateLimitWindows(env, now) {
  try {
    await env.DB.prepare("DELETE FROM rate_limit_windows WHERE window_start < ?")
      .bind(now - 2 * RATE_LIMIT_MAX_WINDOW_SEC)
      .run();
  } catch {
    // Migration 0004 may not be applied yet (or a test stub lacks the table); relay cleanup must still run.
  }
}

function clampRateLimit(value, fallback = 120) {
  if (value === undefined || value === null || value === "" || typeof value === "boolean") return fallback;
  const n = Number(value);
  if (!Number.isFinite(n)) return fallback;
  return Math.min(1000, Math.max(1, Math.trunc(n)));
}

function normalizeSyncChange(c, defaultDeviceId) {
  const rejected = [];
  const reject = (field, reason) => rejected.push({ field, reason });
  if (!c || typeof c !== "object" || Array.isArray(c)) {
    reject("change", "must be an object");
    return { rejected };
  }
  const ns = typeof c.namespace === "string" ? c.namespace.trim() : "";
  if (!ns) reject("namespace", "must be a non-empty string");
  else if (ns.length > MAX_SYNC_NAMESPACE_CHARS) reject("namespace", `must be at most ${MAX_SYNC_NAMESPACE_CHARS} characters`);

  const key = typeof c.key === "string" ? c.key.trim() : "";
  if (!key) reject("key", "must be a non-empty string");
  else if (key.length > MAX_SYNC_KEY_CHARS) reject("key", `must be at most ${MAX_SYNC_KEY_CHARS} characters`);

  const ct = c.ciphertext;
  if (typeof ct !== "string") reject("ciphertext", "must be a string");
  else if (ct.length > MAX_SYNC_CIPHERTEXT_CHARS) reject("ciphertext", `must be at most ${MAX_SYNC_CIPHERTEXT_CHARS} characters`);

  const lt = c.lamportTS;
  if (typeof lt !== "number" || !Number.isInteger(lt) || lt < 0 || lt > MAX_SYNC_LAMPORT_TS) {
    reject("lamportTS", "must be a non-negative integer");
  }

  const svRaw = c.schemaVersion === undefined || c.schemaVersion === null ? 1 : c.schemaVersion;
  if (typeof svRaw !== "number" || !Number.isInteger(svRaw) || svRaw < 1 || svRaw > MAX_SYNC_SCHEMA_VERSION) {
    reject("schemaVersion", "must be a positive integer");
  }

  let dev = c.deviceID;
  if (dev === undefined || dev === null || dev === "") dev = defaultDeviceId;
  if (typeof dev !== "string") reject("deviceID", "must be a string");
  else {
    dev = dev.trim();
    if (!dev) dev = defaultDeviceId;
    else if (dev.length > MAX_SYNC_DEVICE_ID_CHARS) reject("deviceID", `must be at most ${MAX_SYNC_DEVICE_ID_CHARS} characters`);
  }

  const nonce = typeof c.nonce === "string" ? c.nonce.slice(0, 256) : "";

  if (rejected.length) return { rejected };
  return {
    rejected,
    value: {
      namespace: ns,
      key,
      ciphertext: ct,
      nonce,
      lamportTS: lt,
      deviceID: dev,
      tombstone: c.tombstone ? 1 : 0,
      schemaVersion: svRaw
    }
  };
}

const SYNC_UPSERT_SQL =
  "INSERT INTO sync_records (user_id,namespace,record_key,ciphertext_b64,nonce,lamport_ts,device_id,tombstone,schema_version,server_seq,updated_at) " +
  "VALUES (?,?,?,?,?,?,?,?,?,(SELECT COALESCE(MAX(server_seq),0)+1 FROM sync_records WHERE user_id=?),?) " +
  "ON CONFLICT(user_id,namespace,record_key) DO UPDATE SET " +
  "ciphertext_b64=excluded.ciphertext_b64,nonce=excluded.nonce,lamport_ts=excluded.lamport_ts,device_id=excluded.device_id," +
  "tombstone=excluded.tombstone,schema_version=excluded.schema_version,server_seq=excluded.server_seq,updated_at=excluded.updated_at " +
  "WHERE excluded.lamport_ts > sync_records.lamport_ts OR (excluded.lamport_ts = sync_records.lamport_ts AND excluded.device_id >= sync_records.device_id)";

async function rjson(req, maxBytes = MAX_BODY_BYTES) {
  const clHeader = req.headers.get("Content-Length");
  if (clHeader !== null) {
    const declaredLen = Number(clHeader);
    if (!Number.isFinite(declaredLen) || declaredLen > maxBytes) {
      throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
    }
  }
  const t = await req.text();
  if (enc.encode(t).length > maxBytes) {
    throw { status: 413, code: "PAYLOAD_TOO_LARGE", message: "请求体超过大小限制" };
  }
  if (!t.trim()) return {};
  try {
    return JSON.parse(t);
  } catch {
    throw { status: 400, code: "INVALID_JSON", message: "请求体不是有效的 JSON" };
  }
}

const appleJwksCache = { keys: null, fetchedAt: 0 };

function requireJwtSecret(env) {
  const sec = String(env?.JWT_SECRET || "").trim();
  if (sec.length < 16) {
    throw { status: 503, code: "SERVER_SECRET_NOT_CONFIGURED", message: "服务端未配置安全的 JWT_SECRET（至少 16 位），已启用 fail-closed 保护" };
  }
  return sec;
}

function normalizeJwtToken(rawToken) {
  const trimmed = String(rawToken || "").trim();
  if (!trimmed) return null;
  if (trimmed.split(".").length === 3) return trimmed;
  try {
    const b64 = trimmed.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((trimmed.length + 3) % 4);
    const decoded = dec.decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))).trim();
    if (decoded.split(".").length === 3) return decoded;
  } catch {
    return null;
  }
  return null;
}

async function fetchAppleJwks(env, forceRefresh = false) {
  const inlineJson = String(env?.APPLE_JWKS_JSON || "").trim();
  if (inlineJson) {
    const parsed = JSON.parse(inlineJson);
    return Array.isArray(parsed?.keys) ? parsed.keys : [];
  }
  const now = nowSec();
  if (!forceRefresh && appleJwksCache.keys && now - appleJwksCache.fetchedAt < 3600) {
    return appleJwksCache.keys;
  }
  let resp;
  try {
    const fetchOpts = { headers: { Accept: "application/json" } };
    if (typeof AbortSignal !== "undefined" && typeof AbortSignal.timeout === "function") {
      fetchOpts.signal = AbortSignal.timeout(5000);
    }
    resp = await fetch("https://appleid.apple.com/auth/keys", fetchOpts);
  } catch {
    throw { status: 503, code: "APPLE_KEY_UNAVAILABLE", message: "无法连接 Apple 公钥服务，请稍后重试" };
  }
  if (!resp.ok) {
    throw { status: 503, code: "APPLE_KEY_UNAVAILABLE", message: "无法获取 Apple 公钥以校验身份令牌" };
  }
  const data = await resp.json();
  const keys = Array.isArray(data?.keys) ? data.keys : [];
  appleJwksCache.keys = keys;
  appleJwksCache.fetchedAt = now;
  return keys;
}

async function verifyAppleIdentityToken(env, rawToken, claimedUser = "", rawNonce = "") {
  const allowedAudRaw = String(env?.APPLE_CLIENT_ID || env?.LINGXI_APPLE_CLIENT_ID || "").trim();
  if (!allowedAudRaw) {
    throw {
      status: 503,
      code: "APPLE_CLIENT_ID_NOT_CONFIGURED",
      message: "服务端未配置 APPLE_CLIENT_ID，已拒绝 Apple 登录"
    };
  }
  const nonceRaw = typeof rawNonce === "string" ? rawNonce : "";
  const jwt = normalizeJwtToken(rawToken);
  if (!jwt) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "缺少或格式无效的 Apple identityToken" };
  }
  if (!nonceRaw) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken nonce 校验失败" };
  }
  const parts = jwt.split(".");
  let header, payload, sigBytes;
  try {
    header = JSON.parse(dec.decode(b64uDec(parts[0])));
    payload = JSON.parse(dec.decode(b64uDec(parts[1])));
    sigBytes = b64uDec(parts[2]);
  } catch {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 解析失败" };
  }
  if (!header || header.alg !== "RS256" || typeof header.kid !== "string" || !header.kid.trim()) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 算法或密钥标识无效" };
  }
  const now = nowSec();
  if (!payload || payload.iss !== "https://appleid.apple.com") {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 签发方无效" };
  }
  if (typeof payload.exp !== "number" || !Number.isFinite(payload.exp) || payload.exp < now - 30) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 已过期" };
  }
  if (payload.iat !== undefined && (typeof payload.iat !== "number" || !Number.isFinite(payload.iat) || payload.iat > now + 300)) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 签发时间无效" };
  }
  const sub = typeof payload.sub === "string" ? payload.sub.trim() : "";
  if (!sub) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 缺少用户主体 sub" };
  }
  const claimed = String(claimedUser || "").trim();
  if (claimed && !ctEqualSecret(claimed, sub)) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple 用户标识与签名令牌主体不匹配" };
  }
  const allowedAuds = allowedAudRaw.split(",").map((s) => s.trim()).filter(Boolean);
  const aud = typeof payload.aud === "string" ? payload.aud.trim() : "";
  if (!aud || !allowedAuds.includes(aud)) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken 受众 (aud) 不匹配" };
  }
  const expectedNonceHash = await sha256(nonceRaw);
  const claimedNonce = typeof payload.nonce === "string" ? payload.nonce.trim().toLowerCase() : "";
  if (!claimedNonce || !ctEqualSecret(expectedNonceHash, claimedNonce)) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken nonce 校验失败" };
  }
  let keys = await fetchAppleJwks(env, false);
  let jwk = keys.find((k) => k && k.kid === header.kid && k.kty === "RSA");
  if (!jwk && !String(env?.APPLE_JWKS_JSON || "").trim() && now - appleJwksCache.fetchedAt >= 60) {
    keys = await fetchAppleJwks(env, true);
    jwk = keys.find((k) => k && k.kid === header.kid && k.kty === "RSA");
  }
  if (!jwk) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "未匹配到对应的 Apple 公钥" };
  }
  let verified = false;
  try {
    const pubKey = await crypto.subtle.importKey(
      "jwk",
      jwk,
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"]
    );
    verified = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      pubKey,
      sigBytes,
      enc.encode(`${parts[0]}.${parts[1]}`)
    );
  } catch {
    verified = false;
  }
  if (!verified) {
    throw { status: 401, code: "INVALID_APPLE_TOKEN", message: "Apple identityToken RSA-SHA256 验签失败" };
  }
  return payload;
}

async function resolveAuth(req, env) {
  const ah = req.headers.get("Authorization") || "";
  if (ah.startsWith("Bearer ")) {
    const bearerToken = ah.slice(7).trim();
    if (bearerToken.startsWith("lx_live_")) {
      const u = await env.DB.prepare("SELECT * FROM users WHERE api_key_hash = ?").bind(await sha256(bearerToken)).first();
      if (u) return { user: u, deviceId: "api-key-client", sessionID: null, authMethod: "api-key" };
    }
    const sec = requireJwtSecret(env);
    const p = await verifyToken(bearerToken, sec);
    const sid = p && typeof p.sid === "string" ? p.sid.trim() : "";
    if (p && p.sub && sid) {
      const sess = await env.DB.prepare(
        "SELECT * FROM auth_sessions WHERE token_id = ? AND user_id = ? AND expires_at > ?"
      ).bind(sid, p.sub, nowSec()).first();
      if (sess && (!p.dev || String(sess.device_id) === String(p.dev))) {
        const u = await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(p.sub).first();
        if (u) return { user: u, deviceId: p.dev || sess.device_id || "ios-default", sessionID: sid, authMethod: "bearer" };
      }
    }
  }
  const ak = (req.headers.get("X-API-Key") || "").trim();
  if (ak) {
    const u = await env.DB.prepare("SELECT * FROM users WHERE api_key_hash = ?").bind(await sha256(ak)).first();
    if (u) return { user: u, deviceId: "api-key-client", sessionID: null, authMethod: "api-key" };
  }
  return null;
}

async function issueSession(env, user, devId, rawKey = null) {
  const now = nowSec();
  const sec = requireJwtSecret(env);
  const tokenId = crypto.randomUUID();
  const { token: accessToken, exp } = await signToken(user.id, devId, tokenId, sec);
  const refreshToken = `lxr_${randHex(24)}`;
  const devName = devId === "web-console" ? "Web 控制台" : "iPhone";
  const platform = devId === "web-console" ? "Web" : "iOS";

  await env.DB.prepare(
    "INSERT INTO auth_sessions (token_id, user_id, device_id, device_name, refresh_token_hash, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)"
  ).bind(tokenId, user.id, devId, devName, await sha256(refreshToken), now + REFRESH_TTL_SEC, now).run();

  await env.DB.prepare(
    "INSERT INTO devices (id, user_id, name, platform, app_ver, last_seen) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(user_id, id) DO UPDATE SET last_seen=excluded.last_seen, app_ver=excluded.app_ver, name=excluded.name"
  ).bind(devId, user.id, devName, platform, VERSION, now).run();

  const out = {
    userID: user.id,
    email: user.email || "",
    username: user.username || "灵犀用户",
    accessToken,
    refreshToken,
    accessExpiry: exp,
    apiKeyPrefix: user.api_key_prefix || "",
    e2eeSalt: user.e2ee_salt
  };
  if (rawKey) out.apiKey = rawKey;
  return out;
}

async function recomputeProfile(env, uid, domainAffinityOverride = null) {
  const now = nowSec();
  const evs = (await env.DB.prepare("SELECT * FROM typing_habit_events WHERE user_id = ? ORDER BY started_at DESC LIMIT 500").bind(uid).all()).results || [];
  const ais = (await env.DB.prepare("SELECT * FROM ai_api_usage_logs WHERE user_id = ? ORDER BY created_at DESC LIMIT 300").bind(uid).all()).results || [];
  let da = { primaryDomain: "综合通用", domainScores: {}, analyzedWordCount: 0, avgLexiconWordLength: 0, preferredTone: "自然流畅", topTerms: [] };
  if (domainAffinityOverride && typeof domainAffinityOverride === "object") {
    da = { ...da, ...domainAffinityOverride };
  } else {
    const ex = await env.DB.prepare("SELECT domain_affinity_json FROM user_typing_profiles WHERE user_id = ?").bind(uid).first();
    if (ex && ex.domain_affinity_json) {
      try { da = { ...da, ...JSON.parse(ex.domain_affinity_json) }; } catch {}
    }
  }

  let tc = 0, tw = 0, td = 0, tdel = 0, tul = 0, tgl = 0, ttp = 0, peak = 0;
  const sb = {}, lc = {}, hr = {}, cm = {};
  for (const e of evs) {
    const dur = Math.max(1, e.duration_seconds || 1);
    const ch = e.committed_chars || 0;
    const wd = e.committed_words || 0;
    tc += ch; tw += wd; td += dur;
    tdel += e.delete_count || 0;
    tul += e.undo_learn_count || 0;
    tgl += e.glide_words || 0;
    ttp += e.typo_corrected_count || 0;
    const cpm = (ch * 60) / dur;
    if (cpm > peak && cpm <= 600) peak = cpm;
    sb[e.scheme_id || "quanpin"] = (sb[e.scheme_id || "quanpin"] || 0) + ch;
    lc[e.layout_id || "qwerty26"] = (lc[e.layout_id || "qwerty26"] || 0) + ch;
    hr[String(e.active_hour ?? 12)] = (hr[String(e.active_hour ?? 12)] || 0) + ch;
    if (e.confusion_json) {
      try {
        for (const [k, v] of Object.entries(JSON.parse(e.confusion_json))) {
          cm[k] = (cm[k] || 0) + Number(v || 0);
        }
      } catch {}
    }
  }

  const aiMap = {};
  for (const l of ais) {
    const f = l.feature || "polish";
    if (!aiMap[f]) aiMap[f] = { calls: 0, inputChars: 0, outputChars: 0, lat: 0 };
    aiMap[f].calls++;
    aiMap[f].inputChars += l.input_chars || 0;
    aiMap[f].outputChars += l.output_chars || 0;
    aiMap[f].lat += l.latency_ms || 0;
  }
  const aiSum = {};
  for (const [k, v] of Object.entries(aiMap)) {
    aiSum[k] = { calls: v.calls, inputChars: v.inputChars, outputChars: v.outputChars, avgLatencyMs: Math.round(v.lat / Math.max(1, v.calls)) };
  }

  const avgCPM = td > 0 ? Number(((tc * 60) / td).toFixed(1)) : 0;
  const avgWL = tw > 0 ? Number((tc / tw).toFixed(2)) : 0;
  const br = tc > 0 ? Number((tdel / tc).toFixed(3)) : 0;
  const ur = tw > 0 ? Number((tul / tw).toFixed(3)) : 0;
  const gr = tw > 0 ? Number((tgl / tw).toFixed(3)) : 0;
  const tr = tw > 0 ? Number((ttp / tw).toFixed(3)) : 0;
  const ps = Object.entries(sb).sort((a, b) => b[1] - a[1])[0]?.[0] || "quanpin";
  const pl = Object.entries(lc).sort((a, b) => b[1] - a[1])[0]?.[0] || "qwerty26";

  const tags = [];
  if (avgCPM >= 65) tags.push("高速输入达人");
  else if (tc > 0) tags.push("稳健流畅输入");
  if (gr >= 0.25) tags.push("滑行输入爱好者");
  if (da.primaryDomain && da.primaryDomain !== "综合通用") tags.push(da.primaryDomain);
  if (!tags.length) tags.push("灵犀云端同步用户");

  const recs = [];
  if ((cm.zh_z || 0) >= 2) recs.push({ id: "fuzzy_zh_z", title: "开启平翘舌模糊音 (zh↔z)", reason: "检测到高频平翘舌混淆", settingKey: "fuzzy.zhZ" });
  if ((cm.an_ang || 0) >= 2) recs.push({ id: "fuzzy_an_ang", title: "开启前后鼻音模糊音 (an↔ang)", reason: "检测到高频前后鼻音混淆", settingKey: "fuzzy.anAng" });
  if ((cm.in_ing || 0) >= 2) recs.push({ id: "fuzzy_in_ing", title: "开启前后鼻音模糊音 (in↔ing)", reason: "检测到高频 in/ing 混淆", settingKey: "fuzzy.inIng" });
  if (br >= 0.14) recs.push({ id: "typo_boost", title: "保持智能纠错与动态热区开启", reason: "有助于进一步降低退格率", settingKey: "typoCorrectionEnabled" });

  const prof = {
    userID: uid, totalChars: tc, totalWords: tw, totalDurationSeconds: td, totalSessions: evs.length,
    avgCPM, peakCPM: Number(peak.toFixed(1)), avgWordLength: avgWL, backspaceRate: br, undoLearnRate: ur,
    glideRatio: gr, typoCorrectionRate: tr, primaryScheme: ps, primaryLayout: pl,
    schemeBreakdown: sb, hourlyRhythm: hr, aiFeatureBreakdown: aiSum, confusionMatrix: cm,
    domainAffinity: da, habitTags: tags, tuningRecommendations: recs, updatedAt: now
  };

  await env.DB.prepare(
    `INSERT INTO user_typing_profiles (
       user_id,total_chars,total_words,total_duration_seconds,total_sessions,avg_cpm,peak_cpm,avg_word_length,
       backspace_rate,undo_learn_rate,glide_ratio,typo_correction_rate,primary_scheme,primary_layout,
       scheme_breakdown_json,hourly_rhythm_json,ai_feature_breakdown_json,confusion_matrix_json,
       domain_affinity_json,habit_tags_json,tuning_recommendations_json,updated_at
     ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
     ON CONFLICT(user_id) DO UPDATE SET
       total_chars=excluded.total_chars,total_words=excluded.total_words,total_duration_seconds=excluded.total_duration_seconds,
       total_sessions=excluded.total_sessions,avg_cpm=excluded.avg_cpm,peak_cpm=excluded.peak_cpm,avg_word_length=excluded.avg_word_length,
       backspace_rate=excluded.backspace_rate,undo_learn_rate=excluded.undo_learn_rate,glide_ratio=excluded.glide_ratio,
       typo_correction_rate=excluded.typo_correction_rate,primary_scheme=excluded.primary_scheme,primary_layout=excluded.primary_layout,
       scheme_breakdown_json=excluded.scheme_breakdown_json,hourly_rhythm_json=excluded.hourly_rhythm_json,
       ai_feature_breakdown_json=excluded.ai_feature_breakdown_json,confusion_matrix_json=excluded.confusion_matrix_json,
       domain_affinity_json=excluded.domain_affinity_json,habit_tags_json=excluded.habit_tags_json,
       tuning_recommendations_json=excluded.tuning_recommendations_json,updated_at=excluded.updated_at`
  ).bind(
    uid, tc, tw, td, evs.length, avgCPM, prof.peakCPM, avgWL, br, ur, gr, tr, ps, pl,
    JSON.stringify(sb), JSON.stringify(hr), JSON.stringify(aiSum), JSON.stringify(cm),
    JSON.stringify(da), JSON.stringify(tags), JSON.stringify(recs), now
  ).run();
  return prof;
}

async function getStats(env) {
  const [u, o, s, h, a, b, d] = await Promise.all([
    env.DB.prepare("SELECT COUNT(*) AS c FROM users").first(),
    env.DB.prepare("SELECT COUNT(*) AS c FROM users WHERE analytics_opt_in=1").first(),
    env.DB.prepare("SELECT COUNT(*) AS c FROM sync_records WHERE tombstone=0").first(),
    env.DB.prepare("SELECT COUNT(*) AS c FROM typing_habit_events").first(),
    env.DB.prepare("SELECT COUNT(*) AS c, COALESCE(AVG(latency_ms),0) AS lat FROM ai_api_usage_logs").first(),
    env.DB.prepare("SELECT COUNT(*) AS c, COALESCE(SUM(billable_units),0) AS u FROM api_clients").first(),
    env.DB.prepare("SELECT COUNT(*) AS c FROM devices").first()
  ]);
  return {
    status: "ok",
    service: "lingxi-cloud-backend-cf",
    version: VERSION,
    users: u?.c || 0,
    optedInUsers: o?.c || 0,
    syncRecords: s?.c || 0,
    activeDevices: d?.c || 0,
    habitEvents: h?.c || 0,
    aiApiLogs: a?.c || 0,
    avgAiLatencyMs: Math.round(a?.lat || 0),
    b2bClients: b?.c || 0,
    b2bBillableUnits: b?.u || 0,
    timestamp: nowSec()
  };
}

async function listPacks(env) {
  const custom = (await env.DB.prepare("SELECT * FROM community_lexicons ORDER BY created_at DESC LIMIT 50").all()).results || [];
  const all = [
    ...BUILTIN_PACKS.map((p) => ({ ...p, isCustom: false })),
    ...custom.map((p) => ({ ...p, isCustom: true }))
  ];
  return all.map((p) => ({
    id: p.id,
    name: p.name,
    category: p.category,
    author: p.author,
    version: p.version,
    description: p.description || "",
    tsv: p.tsv,
    isCustom: p.isCustom,
    wordCount: (p.tsv || "").split(/\r?\n/).filter((l) => l.trim() && !l.startsWith("#")).length
  }));
}

function resolveRequestId(request) {
  const incoming = (request.headers.get("X-Request-Id") || "").trim();
  if (/^[A-Za-z0-9._-]{1,64}$/.test(incoming)) {
    return incoming;
  }
  return crypto.randomUUID();
}

function withSecurityHeaders(response, requestId) {
  const headers = new Headers(response.headers);
  headers.set("X-Request-Id", requestId);
  headers.set("X-Content-Type-Options", "nosniff");
  headers.set("Referrer-Policy", "no-referrer");
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers
  });
}

export default {
  async fetch(request, env) {
    const requestId = resolveRequestId(request);
    const resp = await handleRequest(request, env, requestId);
    return applyCorsPolicy(request, env, withSecurityHeaders(resp, requestId));
  },
  // 定时清理过期的 relay 密文行、过期限流窗口、过期幂等键与超过 180 天的 B2B 审计日志
  // （即使长期没有新的 POST/GET 也会物理删除）
  async scheduled(event, env, ctx) {
    const now = nowSec();
    const run = (async () => {
      await purgeExpiredRelayRows(env, now);
      await purgeExpiredRateLimitWindows(env, now);
      await purgeExpiredIdempotencyKeys(env, now);
      await purgeExpiredB2bAuditLogs(env, now);
      for (const sql of [
        "DELETE FROM auth_sessions WHERE expires_at <= ?",
        "DELETE FROM passkey_challenges WHERE expires_at <= ?",
        "DELETE FROM auth_codes WHERE expires_at <= ?",
        "DELETE FROM device_challenges WHERE expires_at <= ?"
      ]) {
        try {
          await env.DB.prepare(sql).bind(now).run();
        } catch {
          // Best-effort cleanup across optional auth tables.
        }
      }
    })();
    if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(run);
    else await run;
  }
};

async function handleRequest(request, env, requestId) {
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
    const url = new URL(request.url);
    const path = url.pathname;
    const m = request.method;
    const ip = request.headers.get("CF-Connecting-IP") || "0.0.0.0";

    try {
      // P1-10: optional L3 HMAC transport signature (only read body when L3 headers are present).
      const l3Err = await verifyL3RequestIfPresent(request, m, env);
      if (l3Err) return l3Err;

      // P1-5: idempotency for authenticated mutating POST routes. When Idempotency-Key is absent
      // the request is handled exactly as before (no body buffering, no table access).
      if (m === "POST" && IDEMPOTENT_POST_ROUTES.has(path)) {
        const idemRaw = request.headers.get("Idempotency-Key");
        if (idemRaw !== null) {
          const idemKey = idemRaw.trim();
          if (!IDEMPOTENCY_KEY_RE.test(idemKey)) {
            return eres(400, "BAD_REQUEST", "Idempotency-Key 必须为 16-64 位字母/数字/下划线/连字符");
          }
          const auth = await resolveAuth(request, env);
          if (!auth) return eres(401, "UNAUTHORIZED", "请先登录");
          const maxBytes = path.startsWith("/api/v1/auth/") ? MAX_AUTH_BODY_BYTES : MAX_BODY_BYTES;
          const rawBody = await consumeBodyTextLimited(request, maxBytes);
          const requestHash = await sha256(rawBody);
          await ensureIdempotencyTable(env);
          await purgeExpiredIdempotencyKeys(env, nowSec());
          const existing = await env.DB.prepare(
            "SELECT endpoint, request_hash, status, body FROM idempotency_keys WHERE user_id = ? AND idem_key = ?"
          ).bind(auth.user.id, idemKey).first();
          if (existing) {
            if (existing.endpoint !== path || existing.request_hash !== requestHash) {
              return eres(409, "IDEMPOTENCY_CONFLICT", "Idempotency-Key 已用于不同的请求内容或接口");
            }
            return new Response(existing.body, {
              status: Number(existing.status) || 200,
              headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...CORS }
            });
          }
          const replayHeaders = new Headers(request.headers);
          replayHeaders.delete("content-length");
          const replayReq = new Request(request.url, {
            method: request.method,
            headers: replayHeaders,
            body: rawBody
          });
          const inner = await dispatchRequest(replayReq, env, requestId);
          const respText = await inner.clone().text();
          // Only persist successful (2xx) responses: 4xx/429 must not poison the key for 24h.
          if (inner.status >= 200 && inner.status < 300) {
            try {
              await env.DB.prepare(
                "INSERT OR IGNORE INTO idempotency_keys (user_id, idem_key, endpoint, request_hash, status, body, created_at) VALUES (?,?,?,?,?,?,?)"
              ).bind(auth.user.id, idemKey, path, requestHash, inner.status, respText, nowSec()).run();
            } catch {
              // Best-effort: response must still be returned even if the test stub cannot persist.
            }
          }
          return inner;
        }
      }

      return await dispatchRequest(request, env, requestId);
    } catch (err) {
      if (err && err.status && err.code) return eres(err.status, err.code, err.message);
      return eres(500, "INTERNAL_ERROR", "服务端内部错误，请稍后重试", { requestId });
    }
}

async function dispatchRequest(request, env, requestId) {
    const url = new URL(request.url);
    const path = url.pathname;
    const m = request.method;
    const ip = request.headers.get("CF-Connecting-IP") || "0.0.0.0";
    try {
      // 1. Dashboard & Health
      if (m === "GET" && (path === "/" || path === "/dashboard")) {
        const nonce = newCspNonce();
        return new Response(renderDashboardHTML(nonce), {
          status: 200,
          headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", ...CORS, ...htmlSecurityHeaders(nonce) }
        });
      }
      if (m === "GET" && (path === "/api/v1/health" || path === "/v1/health")) {
        return jres({ ok: true, status: "ok", service: "lingxi-cloud-backend-cf", version: VERSION, commit: String(env?.GIT_SHA || "unknown").slice(0, 12) });
      }

      if (m === "GET" && path === "/api/v1/dashboard/overview") {
        const denied = await requireAdmin(request, env, "访问管理看板");
        if (denied) return denied;
        const [stats, profRes, nsRes, devRes, b2bRes, conRes, audRes, packs] = await Promise.all([
          getStats(env),
          env.DB.prepare("SELECT u.id AS user_id,u.username,u.email,p.* FROM users u LEFT JOIN user_typing_profiles p ON p.user_id=u.id ORDER BY u.last_login_at DESC LIMIT 50").all(),
          env.DB.prepare("SELECT namespace, COUNT(*) AS count, MAX(lamport_ts) AS maxLamport, MAX(updated_at) AS lastUpdated FROM sync_records WHERE tombstone=0 GROUP BY namespace").all(),
          env.DB.prepare("SELECT d.id, d.name, d.platform, d.app_ver AS appVer, d.last_seen AS lastSeen, u.username FROM devices d JOIN users u ON u.id=d.user_id ORDER BY d.last_seen DESC LIMIT 30").all(),
          env.DB.prepare("SELECT id, org, key_prefix AS keyPrefix, scopes, call_count AS callCount, billable_units AS billableUnits FROM api_clients ORDER BY created_at DESC LIMIT 30").all(),
          env.DB.prepare("SELECT id, user_id AS userID, scope, granted, at, policy_version AS policyVersion FROM consent_records ORDER BY at DESC LIMIT 25").all(),
          env.DB.prepare("SELECT id, org, endpoint, scope_used AS scopeUsed, status_code AS statusCode, created_at AS createdAt FROM b2b_audit_logs ORDER BY created_at DESC LIMIT 25").all(),
          listPacks(env)
        ]);

        const hr = {}, sb = {}, cm = {}, ds = {}, ab = {}, profiles = [];
        const pj = (s, f) => { try { return s ? JSON.parse(s) : f; } catch { return f; } };
        for (const r of profRes.results || []) {
          for (const [k, v] of Object.entries(pj(r.hourly_rhythm_json, {}))) hr[k] = (hr[k] || 0) + Number(v || 0);
          for (const [k, v] of Object.entries(pj(r.scheme_breakdown_json, {}))) sb[k] = (sb[k] || 0) + Number(v || 0);
          for (const [k, v] of Object.entries(pj(r.confusion_matrix_json, {}))) cm[k] = (cm[k] || 0) + Number(v || 0);
          for (const [k, v] of Object.entries(pj(r.domain_affinity_json, {}).domainScores || {})) ds[k] = (ds[k] || 0) + Number(v || 0);
          for (const [k, v] of Object.entries(pj(r.ai_feature_breakdown_json, {}))) {
            const c = Number(v?.calls || 0);
            const lat = Number(v?.avgLatencyMs || 0);
            if (!ab[k]) ab[k] = { calls: 0, avgLatencyMs: 0, _latSum: 0 };
            ab[k].calls += c;
            ab[k]._latSum += lat * c;
            ab[k].avgLatencyMs = ab[k].calls > 0 ? Math.round(ab[k]._latSum / ab[k].calls) : 0;
          }
          profiles.push({
            userID: String(r.user_id || "").slice(0, 8) + "…",
            username: r.username || "灵犀用户",
            email: maskEmail(r.email),
            primaryScheme: r.primary_scheme || "quanpin",
            primaryLayout: r.primary_layout || "qwerty26",
            avgCPM: r.avg_cpm || 0,
            peakCPM: r.peak_cpm || 0,
            avgWordLength: r.avg_word_length || 0,
            backspaceRate: r.backspace_rate || 0,
            undoLearnRate: r.undo_learn_rate || 0,
            glideRatio: r.glide_ratio || 0,
            habitTags: pj(r.habit_tags_json, ["灵犀云端用户"]),
            tuningRecommendations: pj(r.tuning_recommendations_json, [])
          });
        }

        for (const item of Object.values(ab)) {
          delete item._latSum;
        }

        return jres({
          version: VERSION,
          lanURL: url.origin,
          dashboardURL: url.origin + "/dashboard",
          stats,
          syncNamespaces: nsRes.results || [],
          devices: devRes.results || [],
          aggregate: { hourlyRhythm: hr, schemeBreakdown: sb, confusionMatrix: cm, domainScores: ds, aiBreakdown: ab },
          profiles,
          communityPacks: packs,
          b2bClients: b2bRes.results || [],
          // 最小化：只返回授权计数聚合，不返回 consentLogs 明细（userID/scope/时间戳）。
          consentSummary: buildConsentSummary(conRes.results || []),
          b2bAuditLogs: audRes.results || []
        });
      }

      // 2. Personal Account Portal (Web + App Shared Profile)
      if (m === "GET" && path === "/api/v1/me") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录灵犀账号");
        const syncRes = await env.DB.prepare(
          "SELECT namespace, record_key AS key, lamport_ts AS lamportTS, device_id AS deviceID, LENGTH(ciphertext_b64) AS byteSize, updated_at AS updatedAt FROM sync_records WHERE user_id=? AND tombstone=0 ORDER BY updated_at DESC LIMIT 50"
        ).bind(a.user.id).all();
        const devRes = await env.DB.prepare(
          "SELECT id, name, platform, app_ver AS appVer, last_seen AS lastSeen FROM devices WHERE user_id=? ORDER BY last_seen DESC"
        ).bind(a.user.id).all();
        return jres({
          user: {
            userID: a.user.id,
            email: a.user.email || "",
            username: a.user.username || "灵犀用户",
            apiKeyPrefix: a.user.api_key_prefix || "",
            e2eeSalt: a.user.e2ee_salt || "",
            analyticsOptIn: Boolean(a.user.analytics_opt_in)
          },
          syncRecords: syncRes.results || [],
          devices: devRes.results || []
        });
      }

      if (m === "PATCH" && path === "/api/v1/me") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const b = await rjson(request);
        const uname = String(b.username || "").trim();
        if (!uname) return eres(400, "BAD_REQUEST", "昵称不能为空");
        await env.DB.prepare("UPDATE users SET username=?, updated_at=? WHERE id=?").bind(uname, nowSec(), a.user.id).run();
        return jres({ ok: true, username: uname });
      }

      // 3. Community Lexicon Packs (M4)
      if (m === "GET" && (path === "/api/v1/community/packs" || path === "/api/v1/community/lexicons")) {
        return jres({ packs: await listPacks(env) });
      }
      if (m === "POST" && path === "/api/v1/community/packs") {
        const denied = await requireAdmin(request, env, "发布社区词包");
        if (denied) return denied;
        const b = await rjson(request);
        if (!b.name?.trim() || !b.tsv?.trim()) return eres(400, "BAD_REQUEST", "词包名称与 TSV 不能为空");
        const id = "pack_" + randHex(6);
        await env.DB.prepare(
          "INSERT INTO community_lexicons (id,name,category,author,version,description,tsv,created_at) VALUES (?,?,?,?,'1.0.0',?,?,?)"
        ).bind(id, b.name.trim(), b.category || "社区共创", b.author || "Community", b.description || "", b.tsv.trim(), nowSec()).run();
        return jres({ ok: true, id }, 201);
      }
      if (m === "DELETE" && path.startsWith("/api/v1/community/packs/")) {
        const denied = await requireAdmin(request, env, "删除社区词包");
        if (denied) return denied;
        let packId;
        try {
          packId = decodeURIComponent(path.slice("/api/v1/community/packs/".length));
        } catch {
          return eres(400, "BAD_REQUEST", "无效的词包 ID 编码");
        }
        await env.DB.prepare("DELETE FROM community_lexicons WHERE id=?").bind(packId).run();
        return jres({ ok: true, deleted: packId });
      }

      // 4. Auth Endpoints (含真 Apple iCloud 通行密钥 WebAuthn Passkey + 原生 Face ID 硬件公钥签名登录)
      if (m === "POST" && (
        path === "/api/v1/auth/passkey/challenge" ||
        path === "/api/v1/auth/passkey/register" ||
        path === "/api/v1/auth/passkey/verify" ||
        path === "/api/v1/auth/passkey/exchange" ||
        path === "/api/v1/auth/apple-device/challenge" ||
        path === "/api/v1/auth/apple-device" ||
        path === "/api/v1/auth/register" ||
        path === "/api/v1/auth/login" ||
        path === "/api/v1/auth/apple" ||
        path === "/api/v1/auth/refresh" ||
        path === "/api/v1/auth/logout" ||
        path === "/api/v1/auth/logout-all" ||
        path === "/api/v1/auth/password/change"
      )) {
        if (!checkAuthRateLimit(ip, path)) {
          return rateLimitResponse("认证请求过于频繁，请稍后再试");
        }
      }

      if (m === "GET" && path === "/auth/apple-passkey") {
        const devId = (url.searchParams.get("deviceID") || "").trim();
        const state = (url.searchParams.get("state") || "").trim();
        const codeChallenge = (url.searchParams.get("code_challenge") || "").trim();
        const challengeMethod = (url.searchParams.get("code_challenge_method") || "").trim();
        const configOk = PASSKEY_STATE_RE.test(state) && PASSKEY_CODE_CHALLENGE_RE.test(codeChallenge) &&
          (!challengeMethod || challengeMethod === "S256") && AUTH_DEVICE_ID_RE.test(devId);
        const nonce = newCspNonce();
        return new Response(
          renderApplePasskeyHTML(url.hostname, devId, nonce, configOk ? state : "", configOk ? codeChallenge : "", configOk),
          {
            status: 200,
            headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", ...htmlSecurityHeaders(nonce) }
          }
        );
      }

      if (m === "POST" && path === "/api/v1/auth/passkey/challenge") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const mode = typeof b.mode === "string" ? b.mode : "";
        if (mode !== "register" && mode !== "login") return eres(400, "BAD_REQUEST", "mode 必须为 register 或 login");
        const state = typeof b.state === "string" ? b.state : "";
        if (!PASSKEY_STATE_RE.test(state)) return eres(400, "BAD_REQUEST", "state 参数无效");
        const codeChallenge = typeof b.codeChallenge === "string" ? b.codeChallenge : "";
        if (!PASSKEY_CODE_CHALLENGE_RE.test(codeChallenge)) return eres(400, "BAD_REQUEST", "codeChallenge 参数无效");
        const deviceId = typeof b.deviceID === "string" ? b.deviceID : "";
        if (!AUTH_DEVICE_ID_RE.test(deviceId)) return eres(400, "BAD_REQUEST", "deviceID 参数无效");
        const now = nowSec();
        await env.DB.prepare("DELETE FROM passkey_challenges WHERE expires_at < ?").bind(now).run();
        await env.DB.prepare("DELETE FROM auth_codes WHERE expires_at < ?").bind(now).run();
        const cid = crypto.randomUUID();
        const challenge = randB64u(32);
        const userHandle = randB64u(16);
        await env.DB.prepare(
          "INSERT INTO passkey_challenges (id, challenge, expires_at, mode, state, code_challenge, device_id) VALUES (?, ?, ?, ?, ?, ?, ?)"
        ).bind(cid, challenge, now + 300, mode, state, codeChallenge, deviceId).run();
        return jres({ challengeID: cid, challenge, userHandle, expiresIn: 300 });
      }

      if (m === "POST" && path === "/api/v1/auth/passkey/register") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const now = nowSec();
        const chRow = await env.DB.prepare("SELECT * FROM passkey_challenges WHERE id = ? AND expires_at >= ?").bind(String(b.challengeID || ""), now).first();
        if (!chRow || chRow.mode !== "register") return eres(400, "EXPIRED_CHALLENGE", "认证已过期，请重试");
        const stateIn = typeof b.state === "string" ? b.state : "";
        const devIn = typeof b.deviceID === "string" ? b.deviceID : "";
        if (!stateIn || !ctEqualSecret(stateIn, String(chRow.state || "")) || !devIn || devIn !== String(chRow.device_id || "")) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn state 或设备绑定校验失败");
        }
        const consumedCh = await env.DB.prepare("DELETE FROM passkey_challenges WHERE id = ?").bind(chRow.id).run();
        if (rowChanges(consumedCh) !== 1) return eres(400, "EXPIRED_CHALLENGE", "认证已过期，请重试");

        const credId = String(b.credentialID || "").trim();
        const pubSpki = String(b.publicKeySPKI || "").trim();
        if (!credId || !pubSpki) return eres(400, "BAD_REQUEST", "缺少通行密钥公钥凭证");

        let clientDataBytes, clientData, authData;
        try {
          clientDataBytes = b64uDec(String(b.clientDataJSON || ""));
          clientData = JSON.parse(dec.decode(clientDataBytes));
          authData = b64uDec(String(b.authenticatorData || ""));
        } catch {
          return eres(400, "BAD_REQUEST", "通行密钥注册数据格式无效");
        }
        if (!clientData || clientData.type !== "webauthn.create") {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn clientData.type 无效");
        }
        if (clientData.challenge !== chRow.challenge) return eres(401, "CHALLENGE_MISMATCH", "挑战校验失败");
        const rpId = String(env.WEBAUTHN_RP_ID || url.hostname || "localhost").trim().toLowerCase();
        if (!passkeyExpectedOrigins(url, rpId).has(clientData.origin)) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn origin 不匹配");
        }
        if (authData.length < 37) return eres(401, "INVALID_WEBAUTHN_ASSERTION", "authenticatorData 长度不足");
        const expectedRpIdHash = toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(rpId))));
        if (!ctEqualSecret(toHex(authData.slice(0, 32)), expectedRpIdHash)) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn rpIdHash 校验失败");
        }
        const flags = authData[32];
        if ((flags & 0x01) === 0) return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn 缺少用户存在 (UP) 标志");
        if ((flags & 0x04) === 0) return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn 缺少用户验证 (UV) 标志");
        const signCount = ((authData[33] << 24) | (authData[34] << 16) | (authData[35] << 8) | authData[36]) >>> 0;

        try {
          await crypto.subtle.importKey(
            "spki",
            b64uDec(pubSpki),
            { name: "ECDSA", namedCurve: "P-256" },
            false,
            ["verify"]
          );
        } catch {
          return eres(400, "BAD_REQUEST", "通行密钥 SPKI P-256 公钥格式无效");
        }
        const existingCred = await env.DB.prepare("SELECT cred_id FROM passkey_credentials WHERE cred_id = ?").bind(credId).first();
        if (existingCred) {
          return eres(409, "CREDENTIAL_EXISTS", "该通行密钥凭证已注册，不可覆盖");
        }

        const uid = crypto.randomUUID(), rawKey = `lx_live_${randHex(20)}`, salt = randHex(32);
        const uname = String(b.username || "Apple 用户").trim() || "Apple 用户";
        const pseudoEmail = `apple_${randHex(5)}@icloud.lingxi.ime`;
        await env.DB.prepare(
          "INSERT INTO users (id,email,username,password_hash,api_key_hash,api_key_prefix,e2ee_salt,analytics_opt_in,opt_in_at,created_at,updated_at,last_login_at) VALUES (?,?,?,?,?,?,?,0,0,?,?,?)"
        ).bind(uid, pseudoEmail, uname, await hashPw(randHex(16)), await sha256(rawKey), rawKey.slice(0, 14) + "...", salt, now, now, now).run();
        await env.DB.prepare(
          "INSERT INTO passkey_credentials (cred_id, user_id, public_key_spki_b64, label, sign_count, created_at) VALUES (?, ?, ?, ?, ?, ?)"
        ).bind(credId, uid, pubSpki, "Apple iCloud Passkey", signCount, now).run();

        const authCode = await createAuthCode(env, uid, String(chRow.state || ""), String(chRow.code_challenge || ""), String(chRow.device_id || ""), "register", now);
        return jres({ authCode, state: chRow.state, expiresIn: AUTH_CODE_TTL_SEC }, 201);
      }

      if (m === "POST" && path === "/api/v1/auth/passkey/verify") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const now = nowSec();
        const chRow = await env.DB.prepare("SELECT * FROM passkey_challenges WHERE id = ? AND expires_at >= ?").bind(String(b.challengeID || ""), now).first();
        if (!chRow || chRow.mode !== "login") return eres(400, "EXPIRED_CHALLENGE", "认证挑战已过期，请重新刷面容 ID");
        const stateIn = typeof b.state === "string" ? b.state : "";
        const devIn = typeof b.deviceID === "string" ? b.deviceID : "";
        if (!stateIn || !ctEqualSecret(stateIn, String(chRow.state || "")) || !devIn || devIn !== String(chRow.device_id || "")) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn state 或设备绑定校验失败");
        }
        const consumedCh = await env.DB.prepare("DELETE FROM passkey_challenges WHERE id = ?").bind(chRow.id).run();
        if (rowChanges(consumedCh) !== 1) return eres(400, "EXPIRED_CHALLENGE", "认证挑战已过期，请重新刷面容 ID");

        const credRow = await env.DB.prepare("SELECT * FROM passkey_credentials WHERE cred_id = ?").bind(String(b.credentialID || "")).first();
        if (!credRow) return eres(404, "PASSKEY_NOT_FOUND", "云端未找到该通行密钥，请先点下方「首次使用创建通行密钥」");

        let clientDataBytes, clientData, authData, sigRaw;
        try {
          clientDataBytes = b64uDec(String(b.clientDataJSON || ""));
          clientData = JSON.parse(dec.decode(clientDataBytes));
          authData = b64uDec(String(b.authenticatorData || ""));
          sigRaw = derToP1363(b64uDec(String(b.signature || "")));
        } catch {
          return eres(400, "BAD_REQUEST", "通行密钥断言数据格式无效");
        }
        if (clientData.challenge !== chRow.challenge) return eres(401, "CHALLENGE_MISMATCH", "挑战校验失败");
        if (clientData.type !== "webauthn.get") {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn clientData.type 无效");
        }
        const rpId = String(env.WEBAUTHN_RP_ID || url.hostname || "localhost").trim().toLowerCase();
        if (!passkeyExpectedOrigins(url, rpId).has(clientData.origin)) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn origin 不匹配");
        }
        if (authData.length < 37) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "authenticatorData 长度不足");
        }
        const expectedRpIdHash = toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(rpId))));
        const actualRpIdHash = toHex(authData.slice(0, 32));
        if (!ctEqualSecret(actualRpIdHash, expectedRpIdHash)) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn rpIdHash 校验失败");
        }
        const flags = authData[32];
        if ((flags & 0x01) === 0) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn 缺少用户存在 (UP) 标志");
        }
        if ((flags & 0x04) === 0) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "WebAuthn 缺少用户验证 (UV) 标志");
        }
        const newSignCount = ((authData[33] << 24) | (authData[34] << 16) | (authData[35] << 8) | authData[36]) >>> 0;
        const storedSignCount = Number(credRow.sign_count || 0);

        const clientHash = new Uint8Array(await crypto.subtle.digest("SHA-256", clientDataBytes));
        const signed = new Uint8Array(authData.length + clientHash.length);
        signed.set(authData, 0);
        signed.set(clientHash, authData.length);

        let pubKey;
        try {
          pubKey = await crypto.subtle.importKey(
            "spki",
            b64uDec(credRow.public_key_spki_b64),
            { name: "ECDSA", namedCurve: "P-256" },
            false,
            ["verify"]
          );
        } catch {
          return eres(401, "INVALID_SIGNATURE", "Apple 通行密钥验签失败");
        }
        const valid = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pubKey, sigRaw, signed);
        if (!valid) return eres(401, "INVALID_SIGNATURE", "Apple 通行密钥验签失败");

        if (storedSignCount > 0 && newSignCount <= storedSignCount) {
          return eres(401, "INVALID_WEBAUTHN_ASSERTION", "signCount 未递增，疑似克隆验证器");
        }
        if (newSignCount > storedSignCount) {
          await env.DB.prepare("UPDATE passkey_credentials SET sign_count = ? WHERE cred_id = ?").bind(newSignCount, credRow.cred_id).run();
        }

        const u = await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(credRow.user_id).first();
        if (!u) return eres(404, "USER_NOT_FOUND", "对应账号不存在");
        await env.DB.prepare("UPDATE users SET last_login_at = ? WHERE id = ?").bind(now, u.id).run();
        const authCode = await createAuthCode(env, u.id, String(chRow.state || ""), String(chRow.code_challenge || ""), String(chRow.device_id || ""), "login", now);
        return jres({ authCode, state: chRow.state, expiresIn: AUTH_CODE_TTL_SEC });
      }

      if (m === "POST" && path === "/api/v1/auth/passkey/exchange") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const authCodeInvalid = () => eres(401, "AUTH_CODE_INVALID", "授权码无效或已过期，请重新登录");
        const code = typeof b.code === "string" ? b.code : "";
        const state = typeof b.state === "string" ? b.state : "";
        const deviceId = typeof b.deviceID === "string" ? b.deviceID : "";
        const codeVerifier = typeof b.codeVerifier === "string" ? b.codeVerifier : "";
        if (!AUTH_CODE_RE.test(code) || !PASSKEY_STATE_RE.test(state) ||
          !AUTH_DEVICE_ID_RE.test(deviceId) || !CODE_VERIFIER_RE.test(codeVerifier)) {
          return authCodeInvalid();
        }
        const now = nowSec();
        await env.DB.prepare("DELETE FROM auth_codes WHERE expires_at < ?").bind(now).run();
        const codeHash = await sha256(code);
        const row = await env.DB.prepare("SELECT * FROM auth_codes WHERE code_hash = ?").bind(codeHash).first();
        if (!row || Number(row.used) !== 0 || Number(row.expires_at) <= now) return authCodeInvalid();
        const verifierChallenge = b64uEnc(new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(codeVerifier))));
        if (!ctEqualSecret(state, String(row.state || "")) ||
          !ctEqualSecret(deviceId, String(row.device_id || "")) ||
          !ctEqualSecret(verifierChallenge, String(row.code_challenge || ""))) {
          return authCodeInvalid();
        }
        const consumed = await env.DB.prepare("UPDATE auth_codes SET used = 1 WHERE code_hash = ? AND used = 0").bind(codeHash).run();
        if (rowChanges(consumed) !== 1) return authCodeInvalid();
        const u = await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(row.user_id).first();
        if (!u) return authCodeInvalid();
        await env.DB.prepare("UPDATE users SET last_login_at = ? WHERE id = ?").bind(now, u.id).run();
        const session = await issueSession(env, u, deviceId);
        return jres({
          ...session,
          issuer: "lingxi-cloud",
          audience: "lingxi-ios-app",
          nonce: state,
          accountStatus: "active"
        });
      }

      if (m === "POST" && path === "/api/v1/auth/apple-device/challenge") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const hwId = typeof b.hardwareID === "string" ? b.hardwareID.trim() : "";
        if (!HARDWARE_ID_RE.test(hwId)) return eres(400, "BAD_REQUEST", "hardwareID 无效");
        const now = nowSec();
        await env.DB.prepare("DELETE FROM device_challenges WHERE expires_at < ?").bind(now).run();
        const cid = crypto.randomUUID();
        const nonce = randB64u(32);
        await env.DB.prepare(
          "INSERT INTO device_challenges (id, hardware_id, nonce, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)"
        ).bind(cid, hwId, nonce, now + DEVICE_CHALLENGE_TTL_SEC, now).run();
        return jres({ challengeID: cid, nonce, expiresAt: now + DEVICE_CHALLENGE_TTL_SEC, serverTime: now });
      }

      if (m === "POST" && path === "/api/v1/auth/apple-device") {
        await ensureAuthTables(env);
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const invalidChallenge = () => eres(401, "INVALID_CHALLENGE", "硬件登录挑战无效或已过期，请重试");
        const hwId = typeof b.hardwareID === "string" ? b.hardwareID.trim() : "";
        const pubB64 = typeof b.publicKeyRawB64 === "string" ? b.publicKeyRawB64.trim() : "";
        const sigB64 = typeof b.signatureB64 === "string" ? b.signatureB64.trim() : "";
        const ts = Number(b.timestamp);
        const challengeId = typeof b.challengeID === "string" ? b.challengeID.trim() : "";
        const nonce = typeof b.nonce === "string" ? b.nonce.trim() : "";
        if (!hwId || !pubB64 || !sigB64 || !challengeId || !nonce || !Number.isFinite(ts)) {
          return eres(400, "BAD_REQUEST", "Apple Face ID 硬件凭证无效或缺失挑战参数");
        }
        const now = nowSec();
        if (Math.abs(now - ts) > DEVICE_TIMESTAMP_WINDOW_SEC) return invalidChallenge();
        const chRow = await env.DB.prepare("SELECT * FROM device_challenges WHERE id = ?").bind(challengeId).first();
        if (!chRow || String(chRow.hardware_id) !== hwId ||
          !ctEqualSecret(nonce, String(chRow.nonce || "")) ||
          Number(chRow.used) !== 0 || Number(chRow.expires_at) < now ||
          Math.abs(now - Number(chRow.created_at)) > DEVICE_TIMESTAMP_WINDOW_SEC) {
          return invalidChallenge();
        }
        const consumed = await env.DB.prepare("UPDATE device_challenges SET used = 1 WHERE id = ? AND used = 0").bind(challengeId).run();
        if (rowChanges(consumed) !== 1) return invalidChallenge();

        let pubBytes, sigBytes;
        try {
          pubBytes = b64uDec(pubB64);
          sigBytes = derToP1363(b64uDec(sigB64));
        } catch {
          return eres(400, "BAD_REQUEST", "Apple Face ID 硬件凭证格式无效");
        }
        const pubDigest = toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", pubBytes))).slice(0, 32);
        if (pubDigest !== hwId) {
          return eres(401, "INVALID_HARDWARE_ID", "硬件标识与公钥哈希不匹配");
        }
        const credKey = `apple_hw_${hwId}`;
        const existingCred = await env.DB.prepare("SELECT * FROM passkey_credentials WHERE cred_id = ?").bind(credKey).first();
        if (existingCred && existingCred.public_key_spki_b64 !== pubB64) {
          return eres(401, "KEY_MISMATCH", "硬件公钥与已绑定账号不一致");
        }
        const msgBytes = enc.encode(`lingxi-apple-device.v1|${hwId}|${nonce}|${ts}`);
        let ok = false;
        try {
          const keyFmt = pubBytes.length === 65 ? "raw" : "spki";
          const pubKey = await crypto.subtle.importKey(keyFmt, pubBytes, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
          ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pubKey, sigBytes, msgBytes);
        } catch {
          ok = false;
        }
        if (!ok) return eres(401, "INVALID_SIGNATURE", "Face ID 安全隔区硬件签名校验失败");

        let u = existingCred ? await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(existingCred.user_id).first() : null;
        let rawKey = null;
        if (!u) {
          const uid = crypto.randomUUID(), salt = randHex(32);
          rawKey = `lx_live_${randHex(20)}`;
          const uname = String(b.username || "Apple 用户").trim() || "Apple 用户";
          const email = String(b.email || "").trim().toLowerCase() || `apple_${hwId.slice(0, 16)}@icloud.lingxi.ime`;
          await env.DB.prepare(
            "INSERT INTO users (id,email,username,password_hash,api_key_hash,api_key_prefix,e2ee_salt,analytics_opt_in,opt_in_at,created_at,updated_at,last_login_at) VALUES (?,?,?,?,?,?,?,0,0,?,?,?)"
          ).bind(uid, email, uname, await hashPw(randHex(16)), await sha256(rawKey), rawKey.slice(0, 14) + "...", salt, now, now, now).run();
          await env.DB.prepare(
            "INSERT INTO passkey_credentials (cred_id, user_id, public_key_spki_b64, label, created_at) VALUES (?, ?, ?, ?, ?)"
          ).bind(credKey, uid, pubB64, "Apple Face ID Hardware Key", now).run();
          u = await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(uid).first();
        } else {
          await env.DB.prepare("UPDATE users SET last_login_at = ? WHERE id = ?").bind(now, u.id).run();
        }
        return jres(await issueSession(env, u, String(b.deviceID || "ios-faceid"), rawKey));
      }

      if (m === "POST" && path === "/api/v1/auth/register") {
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const email = (b.email || "").trim().toLowerCase();
        const pw = String(b.password || "");
        const dev = (b.deviceID || "ios-default").trim();
        const uname = (b.username || "").trim() || (email.includes("@") ? email.split("@")[0] : "灵犀用户");
        if (!email || !email.includes("@")) return eres(400, "INVALID_EMAIL", "请输入有效的邮箱地址");
        if (pw.length < 6) return eres(400, "WEAK_PASSWORD", "密码长度不能少于 6 位");
        if (await env.DB.prepare("SELECT id FROM users WHERE email = ?").bind(email).first()) {
          return eres(400, "EMAIL_EXISTS", "该邮箱已注册，请直接登录");
        }
        const now = nowSec(), uid = crypto.randomUUID(), rawKey = `lx_live_${randHex(20)}`, salt = randHex(32);
        await env.DB.prepare(
          "INSERT INTO users (id,email,username,password_hash,api_key_hash,api_key_prefix,e2ee_salt,created_at,updated_at,last_login_at) VALUES (?,?,?,?,?,?,?,?,?,?)"
        ).bind(uid, email, uname, await hashPw(pw), await sha256(rawKey), rawKey.slice(0, 14) + "...", salt, now, now, now).run();
        const u = await env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(uid).first();
        return jres(await issueSession(env, u, dev, rawKey), 201);
      }

      if (m === "POST" && path === "/api/v1/auth/login") {
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const acc = (b.account || b.email || "").trim().toLowerCase();
        const pw = String(b.password || "");
        const dev = (b.deviceID || "ios-default").trim();
        if (!acc || !pw) return eres(400, "BAD_REQUEST", "请输入邮箱和密码");
        let u = await env.DB.prepare("SELECT * FROM users WHERE lower(email)=? LIMIT 1").bind(acc).first();
        if (!u) {
          const matches = (await env.DB.prepare("SELECT * FROM users WHERE lower(username)=? LIMIT 2").bind(acc).all()).results || [];
          if (matches.length > 1) {
            return eres(409, "AMBIGUOUS_ACCOUNT", "存在多个同名昵称，请使用完整邮箱地址登录");
          }
          u = matches[0] || null;
        }
        if (!u || !(await verifyPw(pw, u.password_hash))) return eres(401, "INVALID_CREDENTIALS", "账号或密码不正确");
        await env.DB.prepare("UPDATE users SET last_login_at=? WHERE id=?").bind(nowSec(), u.id).run();
        return jres(await issueSession(env, u, dev));
      }

      if (m === "POST" && path === "/api/v1/auth/apple") {
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const claims = await verifyAppleIdentityToken(env, b.identityToken, b.user, b.nonce);
        const sub = String(claims.sub).trim(), dev = (b.deviceID || "ios-default").trim();
        let u = await env.DB.prepare("SELECT * FROM users WHERE apple_sub=?").bind(sub).first();
        let rawKey = null;
        const now = nowSec();
        if (!u) {
          const uid = crypto.randomUUID();
          rawKey = `lx_live_${randHex(20)}`;
          const subHash = (await sha256(sub)).slice(0, 16);
          await env.DB.prepare(
            "INSERT INTO users (id,email,username,apple_sub,api_key_hash,api_key_prefix,e2ee_salt,created_at,updated_at,last_login_at) VALUES (?,?,'灵犀用户',?,?,?,?,?,?,?)"
          ).bind(uid, `apple_${subHash}@privaterelay.lingxi.ime`, sub, await sha256(rawKey), rawKey.slice(0, 14) + "...", randHex(32), now, now, now).run();
          u = await env.DB.prepare("SELECT * FROM users WHERE id=?").bind(uid).first();
        } else {
          await env.DB.prepare("UPDATE users SET last_login_at=? WHERE id=?").bind(now, u.id).run();
        }
        return jres(await issueSession(env, u, dev, rawKey));
      }

      if (m === "POST" && path === "/api/v1/auth/refresh") {
        const b = await rjson(request, MAX_AUTH_BODY_BYTES), rt = String(b.refreshToken || "").trim();
        const now = nowSec();
        const s = rt ? await env.DB.prepare("SELECT * FROM auth_sessions WHERE refresh_token_hash=? AND expires_at>?").bind(await sha256(rt), now).first() : null;
        if (!s) return eres(401, "INVALID_REFRESH", "会话已过期，请重新登录");
        const u = await env.DB.prepare("SELECT * FROM users WHERE id=?").bind(s.user_id).first();
        const del = await env.DB.prepare("DELETE FROM auth_sessions WHERE token_id=?").bind(s.token_id).run();
        if (rowChanges(del) !== 1) return eres(401, "INVALID_REFRESH", "会话已失效或已被刷新，请重新登录");
        if (!u) return eres(401, "USER_NOT_FOUND", "账号不存在或已注销");
        return jres(await issueSession(env, u, s.device_id));
      }

      if (m === "POST" && path === "/api/v1/auth/logout") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        if (!a.sessionID) return eres(400, "BAD_REQUEST", "API Key 认证不包含可注销的会话，请改用账号令牌或 logout-all");
        const del = await env.DB.prepare("DELETE FROM auth_sessions WHERE token_id=? AND user_id=?").bind(a.sessionID, a.user.id).run();
        return jres({ ok: true, revokedSessions: rowChanges(del) });
      }

      if (m === "POST" && path === "/api/v1/auth/logout-all") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const del = await env.DB.prepare("DELETE FROM auth_sessions WHERE user_id=?").bind(a.user.id).run();
        return jres({ ok: true, revokedSessions: rowChanges(del) });
      }

      if (m === "POST" && path === "/api/v1/auth/api-key/rotate") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const rawKey = `lx_live_${randHex(20)}`, pre = rawKey.slice(0, 14) + "...";
        await env.DB.prepare("UPDATE users SET api_key_hash=?, api_key_prefix=?, updated_at=? WHERE id=?").bind(await sha256(rawKey), pre, nowSec(), a.user.id).run();
        return jres({ apiKey: rawKey, apiKeyPrefix: pre });
      }

      if (m === "POST" && path === "/api/v1/auth/password/change") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const b = await rjson(request, MAX_AUTH_BODY_BYTES);
        const curPw = typeof b.currentPassword === "string" ? b.currentPassword : "";
        if (!curPw || !(await verifyPw(curPw, a.user.password_hash))) {
          return eres(401, "STEP_UP_REQUIRED", "当前密码不正确，修改密码需要验证当前密码");
        }
        const np = typeof b.newPassword === "string" ? b.newPassword : "";
        if (np.length < 8) return eres(400, "WEAK_PASSWORD", "新密码至少 8 位");
        const now = nowSec();
        const ns = b.rotateE2EESalt ? randHex(32) : a.user.e2ee_salt;
        const rawKey = `lx_live_${randHex(20)}`, pre = rawKey.slice(0, 14) + "...";
        await env.DB.prepare("UPDATE users SET password_hash=?, e2ee_salt=?, api_key_hash=?, api_key_prefix=?, updated_at=? WHERE id=?")
          .bind(await hashPw(np), ns, await sha256(rawKey), pre, now, a.user.id).run();
        await env.DB.prepare("DELETE FROM auth_sessions WHERE user_id=?").bind(a.user.id).run();
        return jres({
          ok: true,
          e2eeSalt: ns,
          newE2eeSalt: ns,
          rotatedAt: String(now),
          sessionsRevoked: true,
          apiKey: rawKey,
          apiKeyPrefix: pre
        });
      }

      // 5. E2EE Sync
      if (m === "GET" && path === "/api/v1/sync/pull") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const ns = (url.searchParams.get("namespace") || "settings").trim();
        const since = parseInt(url.searchParams.get("since") || "0", 10) || 0;
        const lim = Math.min(200, Math.max(1, parseInt(url.searchParams.get("limit") || "100", 10) || 100));
        const rows = (await env.DB.prepare("SELECT namespace,record_key,ciphertext_b64,lamport_ts,device_id,tombstone,schema_version,server_seq FROM sync_records WHERE user_id=? AND namespace=? AND server_seq>? ORDER BY server_seq ASC LIMIT ?").bind(a.user.id, ns, since, lim + 1).all()).results || [];
        const hasMore = rows.length > lim, page = hasMore ? rows.slice(0, lim) : rows;
        return jres({
          changes: page.map((r) => ({ namespace: r.namespace, key: r.record_key, ciphertext: r.ciphertext_b64, lamportTS: r.lamport_ts, deviceID: r.device_id, tombstone: Boolean(r.tombstone), schemaVersion: r.schema_version })),
          nextCursor: page.length ? page[page.length - 1].server_seq : since,
          hasMore
        });
      }

      if (m === "POST" && path === "/api/v1/sync/push") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const b = await rjson(request), rawChanges = b.changes === undefined ? [] : b.changes, now = nowSec(), conflicts = [];
        if (!Array.isArray(rawChanges)) {
          return eres(400, "BAD_REQUEST", "changes 必须为数组");
        }
        if (rawChanges.length > MAX_SYNC_PUSH_CHANGES) {
          return eres(400, "BATCH_TOO_LARGE", `单次同步变更条数不能超过 ${MAX_SYNC_PUSH_CHANGES} 条`);
        }
        // Validate the whole batch before writing anything so invalid entries can never be counted as accepted.
        const normalized = [];
        const invalid = [];
        for (let i = 0; i < rawChanges.length; i++) {
          const check = normalizeSyncChange(rawChanges[i], a.deviceId);
          if (check.rejected.length) invalid.push({ index: i, fields: check.rejected });
          else normalized.push(check.value);
        }
        if (invalid.length) {
          return eres(400, "BAD_REQUEST", "同步变更条目无效", { rejected: invalid });
        }
        let accepted = 0;
        for (const c of normalized) {
          // Single atomic statement: server_seq is allocated inline and LWW is enforced in the
          // ON CONFLICT ... WHERE clause, so concurrent pushes cannot race or duplicate server_seq.
          const res = await env.DB.prepare(SYNC_UPSERT_SQL)
            .bind(a.user.id, c.namespace, c.key, c.ciphertext, c.nonce, c.lamportTS, c.deviceID, c.tombstone, c.schemaVersion, a.user.id, now)
            .run();
          if (rowChanges(res) === 1) {
            accepted += 1;
            continue;
          }
          const cur = await env.DB.prepare("SELECT * FROM sync_records WHERE user_id=? AND namespace=? AND record_key=?")
            .bind(a.user.id, c.namespace, c.key).first();
          if (cur) {
            conflicts.push({
              namespace: c.namespace,
              key: c.key,
              serverRecord: {
                namespace: cur.namespace,
                key: cur.record_key,
                ciphertext: cur.ciphertext_b64,
                lamportTS: Number(cur.lamport_ts),
                deviceID: cur.device_id,
                tombstone: Boolean(cur.tombstone),
                schemaVersion: Number(cur.schema_version)
              }
            });
          }
        }
        return jres({ accepted, conflicts });
      }

      // 6. Analytics & Self-Learning
      if (m === "POST" && path === "/api/v1/analytics/typing-events") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const consentErr = requireAnalyticsConsent(a);
        if (consentErr) return consentErr;
        const rl = await consumeRateLimit(env, `analytics:typing-events:${a.user.id}`, 120, ANALYTICS_RATE_WINDOW_SEC);
        if (!rl.allowed) return dbRateLimitResponse(rl.retryAfter, "上报频率超限 (120次/时)");
        const b = await rjson(request);
        const evs = Array.isArray(b.events) ? b.events : (Array.isArray(b.digests) ? b.digests : []);
        if (evs.length > MAX_TYPING_EVENTS_BATCH) {
          return eres(400, "BATCH_TOO_LARGE", `单次上报事件不能超过 ${MAX_TYPING_EVENTS_BATCH} 条`);
        }
        const now = nowSec();
        // Validate the whole batch before any insert so an invalid eventID never partially applies.
        const preparedEvents = [];
        for (const e of evs) {
          if (!e || typeof e !== "object") continue;
          const evId = normalizeEventId(e.eventID);
          if (!evId.ok) return eres(400, "BAD_REQUEST", "eventID 必须为 1-64 位字母/数字/._:- 字符串");
          preparedEvents.push({ e, evId: evId.value });
        }
        for (const { e, evId } of preparedEvents) {
          const startedAt = clampAnalyticsTimestamp(e.startedAt, now);
          await env.DB.prepare("INSERT OR IGNORE INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,delete_count,undo_learn_count,glide_words,typo_corrected_count,ai_invocations,translate_chars,scheme_id,layout_id,active_hour,confusion_json,created_at,event_id) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
            .bind(a.user.id, String(e.deviceID || a.deviceId), startedAt, Math.max(1, Number(e.durationSeconds || 1)), Number(e.committedChars || 0), Number(e.committedWords || 0), Number(e.deleteCount || 0), Number(e.undoLearnCount || 0), Number(e.glideWords || 0), Number(e.typoCorrectedCount || 0), Number(e.aiInvocations || 0), Number(e.translateChars || 0), String(e.schemeID || "quanpin"), String(e.layoutID || "qwerty26"), Number(e.activeHour ?? 12), JSON.stringify(e.confusionCounts || {}), now, evId).run();
        }
        return jres({ ok: true, ingested: evs.length, profile: await recomputeProfile(env, a.user.id) });
      }

      if (m === "POST" && path === "/api/v1/analytics/api-usage") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const consentErr = requireAnalyticsConsent(a);
        if (consentErr) return consentErr;
        const rl = await consumeRateLimit(env, `analytics:api-usage:${a.user.id}`, 120, ANALYTICS_RATE_WINDOW_SEC);
        if (!rl.allowed) return dbRateLimitResponse(rl.retryAfter, "上报频率超限 (120次/时)");
        const b = await rjson(request), logs = Array.isArray(b.logs) ? b.logs : [b], now = nowSec();
        if (logs.length > MAX_API_USAGE_BATCH) {
          return eres(400, "BATCH_TOO_LARGE", `单次 API 用量上报不能超过 ${MAX_API_USAGE_BATCH} 条`);
        }
        const preparedLogs = [];
        for (const l of logs) {
          if (!l || !l.feature) continue;
          const evId = normalizeEventId(l.eventID);
          if (!evId.ok) return eres(400, "BAD_REQUEST", "eventID 必须为 1-64 位字母/数字/._:- 字符串");
          preparedLogs.push({ l, evId: evId.value });
        }
        for (const { l, evId } of preparedLogs) {
          const createdAt = clampAnalyticsTimestamp(l.createdAt, now);
          await env.DB.prepare("INSERT OR IGNORE INTO ai_api_usage_logs (user_id,feature,provider,target_lang,formal_tone,input_chars,output_chars,latency_ms,created_at,event_id) VALUES (?,?,?,?,?,?,?,?,?,?)")
            .bind(a.user.id, String(l.feature), String(l.provider || "gemini"), String(l.targetLang || "英文"), l.formalTone ? 1 : 0, Number(l.inputChars || 0), Number(l.outputChars || 0), Number(l.latencyMs || 0), createdAt, evId).run();
        }
        return jres({ ok: true, profile: await recomputeProfile(env, a.user.id) });
      }

      if (m === "POST" && path === "/api/v1/analytics/lexicon-habits") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const consentErr = requireAnalyticsConsent(a);
        if (consentErr) return consentErr;
        const rl = await consumeRateLimit(env, `analytics:lexicon-habits:${a.user.id}`, 30, ANALYTICS_RATE_WINDOW_SEC);
        if (!rl.allowed) return dbRateLimitResponse(rl.retryAfter, "上报频率超限 (30次/时)");
        const b = await rjson(request);
        if (b.domainScores !== undefined && b.domainScores !== null) {
          const validScores = typeof b.domainScores === "object" && !Array.isArray(b.domainScores);
          if (!validScores) return eres(400, "BAD_REQUEST", "domainScores 必须为对象");
          const scoreKeys = Object.keys(b.domainScores);
          if (scoreKeys.length > MAX_LEXICON_HABITS_DOMAIN_KEYS) {
            return eres(400, "BATCH_TOO_LARGE", `domainScores 领域数量不能超过 ${MAX_LEXICON_HABITS_DOMAIN_KEYS} 个`);
          }
        }
        if (b.words !== undefined && b.words !== null) {
          if (!Array.isArray(b.words)) return eres(400, "BAD_REQUEST", "words 必须为数组");
          if (b.words.length > MAX_LEXICON_HABITS_WORDS) {
            return eres(400, "BATCH_TOO_LARGE", `words 词条数量不能超过 ${MAX_LEXICON_HABITS_WORDS} 个`);
          }
          for (const w of b.words) {
            if (typeof w !== "string") return eres(400, "BAD_REQUEST", "words 词条必须为字符串");
            if (w.trim().length > MAX_LEXICON_HABITS_WORD_CHARS) {
              return eres(400, "BAD_REQUEST", `单个词条长度不能超过 ${MAX_LEXICON_HABITS_WORD_CHARS} 个字符`);
            }
          }
        }
        let daObj;
        if (b.domainScores && typeof b.domainScores === "object" && (!Array.isArray(b.words) || b.words.length === 0)) {
          const scores = {};
          for (const [k, v] of Object.entries(b.domainScores)) {
            const n = Math.max(0, Number(v) || 0);
            if (n > 0) scores[String(k)] = n;
          }
          const primary = String(b.primaryDomain || Object.entries(scores).sort((x, y) => y[1] - x[1])[0]?.[0] || "综合通用");
          daObj = {
            primaryDomain: primary,
            domainScores: scores,
            analyzedWordCount: Math.max(0, Number(b.analyzedWordCount || 0)),
            avgLexiconWordLength: Number(Number(b.avgLexiconWordLength || 0).toFixed(2)),
            preferredTone: String(b.preferredTone || "自然流畅"),
            topTerms: []
          };
        } else if (Array.isArray(b.words)) {
          const domKeywords = {
            "科技与研发": ["代码", "接口", "部署", "服务器", "数据库", "算法", "模型", "前端", "后端", "架构", "测试", "编译", "函数", "并发", "灵犀"],
            "商务与职场": ["收到", "会议", "汇报", "方案", "进度", "合作", "排期", "辛苦", "确认", "合同", "客户", "需求", "复盘", "对齐"],
            "日常与社交": ["哈哈", "吃饭", "开心", "下班", "火锅", "奶茶", "周末", "晚安", "摸鱼", "快递", "朋友", "明天", "休息"],
            "学术与创作": ["研究", "分析", "论文", "文献", "逻辑", "结构", "实验", "论证", "摘要", "引用", "叙事", "章节"]
          };
          const cleaned = b.words.map((w) => String(w || "").trim()).filter(Boolean);
          const scores = {};
          for (const w of cleaned) {
            for (const [dom, kws] of Object.entries(domKeywords)) {
              if (kws.some((k) => w.includes(k))) scores[dom] = (scores[dom] || 0) + 1;
            }
          }
          const primary = Object.entries(scores).sort((x, y) => y[1] - x[1])[0]?.[0] || "综合通用";
          const avgLen = cleaned.length ? Number((cleaned.reduce((s, w) => s + w.length, 0) / cleaned.length).toFixed(2)) : 0;
          daObj = {
            primaryDomain: primary,
            domainScores: scores,
            analyzedWordCount: cleaned.length,
            avgLexiconWordLength: avgLen,
            preferredTone: String(b.preferredTone || "自然流畅"),
            topTerms: []
          };
        } else {
          daObj = { primaryDomain: "综合通用", domainScores: {}, analyzedWordCount: 0, avgLexiconWordLength: 0, preferredTone: String(b.preferredTone || "自然流畅"), topTerms: [] };
        }
        return jres({ ok: true, profile: await recomputeProfile(env, a.user.id, daObj) });
      }

      if (m === "GET" && path === "/api/v1/analytics/habits") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const prof = await recomputeProfile(env, a.user.id);
        return jres({ ...prof, profile: prof });
      }

      if (m === "DELETE" && path === "/api/v1/analytics/habits") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        await env.DB.prepare("DELETE FROM typing_habit_events WHERE user_id=?").bind(a.user.id).run();
        await env.DB.prepare("DELETE FROM ai_api_usage_logs WHERE user_id=?").bind(a.user.id).run();
        await env.DB.prepare("DELETE FROM user_typing_profiles WHERE user_id=?").bind(a.user.id).run();
        return jres({ ok: true, profile: await recomputeProfile(env, a.user.id) });
      }

      // 7. Cross-Device Clipboard Relay v2 (high-entropy channel secret + mandatory LXRL2 E2EE; never accepts plaintext)
      if (m === "POST" && path === "/api/v1/relay/clipboard") {
        if (!checkRelayRateLimit(ip, "post", 30, 60)) return eres(429, "RATE_LIMITED", "跨屏发送过于频繁，请稍后再试");
        const auth = await requireRelayAuth(request);
        if (!auth) return eres(401, "UNAUTHORIZED", "缺少或无效的跨屏通道密钥（请通过 X-Relay-Channel-Secret 请求头提供配对令牌中的高熵密钥）");
        if (!checkRelayChannelRateLimit(auth.channelId, "post", 60, 60)) return eres(429, "RATE_LIMITED", "跨屏发送过于频繁，请稍后再试");
        const b = await rjson(request, 64 * 1024);
        const itemId = typeof b.itemId === "string" ? b.itemId.trim() : "";
        const ciphertext = typeof b.ciphertext === "string" ? b.ciphertext : "";
        const sender = typeof b.senderDevice === "string" ? b.senderDevice.trim() : "";
        if (!RELAY_ITEM_ID_RE.test(itemId)) return eres(400, "BAD_REQUEST", "itemId 必须为 32 位小写十六进制随机串");
        if (!isValidRelayCiphertext(ciphertext)) return eres(400, "BAD_REQUEST", "跨屏接力已强制端到端加密：仅接受有效的 LXRL2 密文，拒绝明文与旧格式");
        if (!isValidRelaySender(sender)) return eres(400, "BAD_REQUEST", "senderDevice 无效");
        const now = nowSec();
        const expiresAt = Number(b.expiresAt);
        if (!Number.isInteger(expiresAt) || expiresAt <= now || expiresAt > now + RELAY_MAX_TTL_SEC) {
          return eres(400, "BAD_REQUEST", "expiresAt 无效（必须在未来且不超过 900 秒）");
        }
        await purgeExpiredRelayRows(env, now);
        await env.DB.prepare("INSERT OR IGNORE INTO clipboard_relays_v2 (channel_id,item_id,ciphertext,sender_device,created_at,expires_at) VALUES (?,?,?,?,?,?)")
          .bind(auth.channelId, itemId, ciphertext, sender, now, expiresAt).run();
        const row = await env.DB.prepare("SELECT id,item_id AS itemId,ciphertext,sender_device AS senderDevice,created_at AS createdAt,expires_at AS expiresAt FROM clipboard_relays_v2 WHERE channel_id=? AND item_id=?")
          .bind(auth.channelId, itemId).first();
        return jres({ ok: true, ...(row || { id: 0, itemId, ciphertext, senderDevice: sender, createdAt: now, expiresAt }) }, 201);
      }

      if (m === "GET" && path === "/api/v1/relay/clipboard") {
        if (!checkRelayRateLimit(ip, "get", 60, 60)) return eres(429, "RATE_LIMITED", "拉取过于频繁，请稍后再试");
        const auth = await requireRelayAuth(request);
        if (!auth) return eres(401, "UNAUTHORIZED", "缺少或无效的跨屏通道密钥（请通过 X-Relay-Channel-Secret 请求头提供配对令牌中的高熵密钥）");
        if (!checkRelayChannelRateLimit(auth.channelId, "get", 120, 60)) return eres(429, "RATE_LIMITED", "拉取过于频繁，请稍后再试");
        const now = nowSec();
        await purgeExpiredRelayRows(env, now);
        const sinceRaw = url.searchParams.get("since_id") || "";
        const sinceId = /^\d{1,12}$/.test(sinceRaw) ? Number(sinceRaw) : 0;
        const rows = (await env.DB.prepare("SELECT id,item_id AS itemId,ciphertext,sender_device AS senderDevice,created_at AS createdAt,expires_at AS expiresAt FROM clipboard_relays_v2 WHERE channel_id=? AND id>? AND expires_at>? ORDER BY id DESC LIMIT 15")
          .bind(auth.channelId, sinceId, now).all()).results || [];
        return jres({ items: rows });
      }

      if (m === "GET" && path === "/api/v1/relay/stream") {
        if (!checkRelayRateLimit(ip, "sse", 30, 60)) return eres(429, "RATE_LIMITED", "推流连接过于频繁，请稍后再试");
        const auth = await requireRelayAuth(request);
        if (!auth) return eres(401, "UNAUTHORIZED", "缺少或无效的跨屏通道密钥（请通过 X-Relay-Channel-Secret 请求头提供配对令牌中的高熵密钥）");
        if (!checkRelayChannelRateLimit(auth.channelId, "sse", 60, 60)) return eres(429, "RATE_LIMITED", "推流连接过于频繁，请稍后再试");
        const now = nowSec();
        await purgeExpiredRelayRows(env, now);
        const rows = (await env.DB.prepare("SELECT id,item_id AS itemId,ciphertext,sender_device AS senderDevice,created_at AS createdAt,expires_at AS expiresAt FROM clipboard_relays_v2 WHERE channel_id=? AND expires_at>? ORDER BY id DESC LIMIT 5")
          .bind(auth.channelId, now).all()).results || [];
        return new Response(`retry: 3000\ndata: ${JSON.stringify({ items: rows })}\n\n`, {
          status: 200,
          headers: { "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache", ...CORS }
        });
      }

      if (m === "GET" && path === "/api/v1/sustainability/status") {
        const pCnt = await env.DB.prepare("SELECT COUNT(*) AS c FROM community_lexicons").first();
        return jres({
          version: VERSION,
          openCoreLicense: "MIT Permanent Open-Core",
          e2eeProtocol: "LXE2 / LXE1 (PBKDF2 + ChaCha20-Poly1305 / AES-256-GCM)",
          syncTransports: ["local_noop", "lan_p2p", "e2ee_cloud"],
          tiers: ["free", "self_hosted", "pro", "enterprise"],
          communityPacks: BUILTIN_PACKS.length + Number(pCnt?.c || 0),
        });
      }

      // 8. Compliance, Sync Summary & B2B
      if (m === "GET" && path === "/api/v1/sync/summary") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const rows = (await env.DB.prepare("SELECT namespace, COUNT(*) AS count, MAX(lamport_ts) AS maxLamport, MAX(updated_at) AS lastUpdated FROM sync_records WHERE user_id=? AND tombstone=0 GROUP BY namespace").bind(a.user.id).all()).results || [];
        return jres({ userID: a.user.id, vaultSummary: rows });
      }

      if (m === "GET" && path === "/api/v1/compliance/export") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const [recs, devs, consents, prof, usage] = await Promise.all([
          env.DB.prepare("SELECT namespace, record_key AS key, ciphertext_b64 AS ciphertextB64, lamport_ts AS lamportTS, device_id AS deviceID, tombstone, schema_version AS schemaVersion, updated_at AS updatedAt FROM sync_records WHERE user_id=?").bind(a.user.id).all(),
          env.DB.prepare("SELECT id, name, platform, app_ver AS appVer, last_seen AS lastSeen FROM devices WHERE user_id=?").bind(a.user.id).all(),
          env.DB.prepare("SELECT id, scope, granted, at, ip, policy_version AS policyVersion FROM consent_records WHERE user_id=? ORDER BY at DESC").bind(a.user.id).all(),
          recomputeProfile(env, a.user.id),
          env.DB.prepare("SELECT id, feature, provider, target_lang AS targetLang, formal_tone AS formalTone, input_chars AS inputChars, output_chars AS outputChars, latency_ms AS latencyMs, created_at AS createdAt FROM ai_api_usage_logs WHERE user_id=? ORDER BY created_at DESC LIMIT 1000").bind(a.user.id).all()
        ]);
        const syncRecords = (recs.results || []).map((r) => ({
          namespace: r.namespace,
          key: r.key,
          record_key: r.key,
          ciphertext: r.ciphertextB64 || "",
          ciphertextB64: r.ciphertextB64 || "",
          lamportTS: r.lamportTS,
          deviceID: r.deviceID,
          tombstone: Boolean(r.tombstone),
          schemaVersion: r.schemaVersion || 1,
          updatedAt: r.updatedAt
        }));
        const account = { userID: a.user.id, email: a.user.email || "", username: a.user.username || "" };
        return jres({
          format: "LINGXI-GDPR-PORTABLE-EXPORT",
          exportedAt: nowSec(),
          // 与 Python 自托管端 `export_portable_user_data` 对齐的核心字段，
          // 保证「导出我的全部数据」在两个后端下结构一致（App 与契约测试只依赖这些键）。
          account,
          syncVaultCiphertext: syncRecords,
          typingHabitAggregate: prof,
          // Worker 端额外提供的设备列表、原始同步记录元数据与 AI 用量日志（Python 端同名字段子集）
          user: account,
          devices: devs.results || [],
          syncRecordMetadata: syncRecords,
          consentAuditTrail: consents.results || [],
          aiUsageLogs: usage.results || [],
          typingProfile: prof,
          habitProfile: prof
        });
      }

      if (m === "POST" && path === "/api/v1/compliance/consent") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const b = await rjson(request), sc = String(b.scope || "typing_analytics"), gr = b.granted ? 1 : 0, now = nowSec();
        await env.DB.prepare("INSERT INTO consent_records (id,user_id,scope,granted,at,ip,policy_version) VALUES (?,?,?,?,?,?,?)").bind(crypto.randomUUID(), a.user.id, sc, gr, now, ip, String(b.policyVersion || "2026.11-v1")).run();
        if (sc === "typing_analytics") await env.DB.prepare("UPDATE users SET analytics_opt_in=?, opt_in_at=? WHERE id=?").bind(gr, gr ? now : 0, a.user.id).run();
        return jres({ ok: true, scope: sc, granted: Boolean(gr) });
      }

      if (m === "DELETE" && path === "/api/v1/compliance/account") {
        const a = await resolveAuth(request, env);
        if (!a) return eres(401, "UNAUTHORIZED", "请先登录");
        const u = a.user.id;
        await ensurePasskeyTables(env);
        await ensureIdempotencyTable(env);
        // P1-9: atomic batch delete across all user-owned tables; double delete -> 401 (user gone).
        const stmts = [];
        for (const t of ["auth_sessions", "auth_codes", "passkey_credentials", "sync_records", "sync_state", "typing_habit_events", "ai_api_usage_logs", "user_typing_profiles", "consent_records", "devices", "idempotency_keys"]) {
          stmts.push(env.DB.prepare("DELETE FROM " + t + " WHERE user_id=?").bind(u));
        }
        for (const bucket of ["analytics:typing-events", "analytics:api-usage", "analytics:lexicon-habits"]) {
          stmts.push(env.DB.prepare("DELETE FROM rate_limit_windows WHERE bucket=?").bind(`${bucket}:${u}`));
        }
        stmts.push(env.DB.prepare("DELETE FROM users WHERE id=?").bind(u));
        if (typeof env.DB.batch === "function") {
          await env.DB.batch(stmts);
        } else {
          for (const s of stmts) await s.run();
        }
        return jres({ ok: true, deletedUserID: u });
      }

      if (m === "POST" && path === "/api/v1/b2b/clients") {
        const denied = await requireAdmin(request, env, "签发 B 端企业密钥");
        if (denied) return denied;
        const b = await rjson(request), org = String(b.org || "灵犀企业客户").trim(), scopes = String(b.scopes || "profile:read,aggregate:read");
        const rateLimit = clampRateLimit(b.rateLimit, 120);
        const sk = `lxb_live_${randHex(18)}`, pre = sk.slice(0, 14) + "...", id = crypto.randomUUID();
        await env.DB.prepare("INSERT INTO api_clients (id,org,key_hash,key_prefix,scopes,rate_limit,created_at) VALUES (?,?,?,?,?,?,?)").bind(id, org, await sha256(sk), pre, scopes, rateLimit, nowSec()).run();
        return jres({ id, org, serviceKey: sk, keyPrefix: pre, scopes, rateLimit }, 201);
      }

      if (m === "POST" && path === "/api/v1/b2b/simulate-query") {
        const denied = await requireAdmin(request, env, "执行 B 端模拟查询");
        if (denied) return denied;
        const b = await rjson(request), cid = String(b.clientID || "");
        const cli = await env.DB.prepare("SELECT * FROM api_clients WHERE id=?").bind(cid).first();
        if (!cli) return eres(404, "NOT_FOUND", "企业客户不存在");
        await env.DB.prepare("UPDATE api_clients SET call_count=call_count+1, billable_units=billable_units+1 WHERE id=?").bind(cid).run();
        await env.DB.prepare("INSERT INTO b2b_audit_logs (client_id,org,endpoint,target_user_id,scope_used,ip,status_code,created_at) VALUES (?,?,'/api/v1/b2b/aggregate','aggregate','aggregate:read',?,200,?)").bind(cid, cli.org, ip, nowSec()).run();
        return jres({ ok: true });
      }

      // 对齐 Python 自托管端 `GET /api/v1/b2b/aggregate-profiles`:仅聚合已显式授权(analytics_opt_in=1)用户的画像
      if (m === "GET" && path === "/api/v1/b2b/aggregate-profiles") {
        const requiredScope = "aggregate:read";
        const serviceKey = request.headers.get("X-Service-Key") || "";
        if (!serviceKey) return eres(401, "UNAUTHORIZED", "缺少 X-Service-Key");
        const cli = await env.DB.prepare("SELECT * FROM api_clients WHERE key_hash=?").bind(await sha256(serviceKey.trim())).first();
        if (!cli) return eres(401, "UNAUTHORIZED", "无效的 B 端企业 Service Key");

        const scopes = String(cli.scopes || "").split(",").map((s) => s.trim());
        const now = nowSec();
        if (!scopes.includes(requiredScope)) {
          await env.DB.prepare(
            "INSERT INTO b2b_audit_logs (client_id,org,endpoint,target_user_id,scope_used,ip,status_code,created_at) VALUES (?,?,'/api/v1/b2b/aggregate-profiles','aggregate',?,?,403,?)"
          ).bind(cli.id, cli.org, requiredScope, ip, now).run();
          return eres(403, "SCOPE_MISSING", `企业密钥缺少所需 Scope: ${requiredScope}`);
        }

        // P1-8: per-client DB-backed rate limit honoring api_clients.rate_limit (calls per 60s).
        const clientLimit = clampRateLimit(cli.rate_limit, 120);
        const rl = await consumeRateLimit(env, `b2b:aggregate:${cli.id}`, clientLimit, B2B_RATE_WINDOW_SEC, now);
        if (!rl.allowed) {
          await env.DB.prepare(
            "INSERT INTO b2b_audit_logs (client_id,org,endpoint,target_user_id,scope_used,ip,status_code,created_at) VALUES (?,?,'/api/v1/b2b/aggregate-profiles','aggregate',?,?,429,?)"
          ).bind(cli.id, cli.org, requiredScope, ip, now).run();
          return dbRateLimitResponse(rl.retryAfter, "B 端接口调用过于频繁，请稍后再试");
        }

        // P1-10: retention pruning moved to scheduled()/startup cleanup so aggregate is read-only wrt audit rows.
        await env.DB.prepare("UPDATE api_clients SET call_count=call_count+1, billable_units=billable_units+1 WHERE id=?").bind(cli.id).run();
        await env.DB.prepare(
          "INSERT INTO b2b_audit_logs (client_id,org,endpoint,target_user_id,scope_used,ip,status_code,created_at) VALUES (?,?,'/api/v1/b2b/aggregate-profiles','opted_in_cohort',?,?,200,?)"
        ).bind(cli.id, cli.org, requiredScope, ip, now).run();

        const profRes = await env.DB.prepare(
          "SELECT p.avg_cpm FROM user_typing_profiles p JOIN users u ON u.id = p.user_id WHERE u.analytics_opt_in = 1"
        ).all();
        const profiles = profRes.results || [];
        const optedCount = profiles.length;
        const avgCPM = optedCount > 0 ? Math.round((profiles.reduce((s, r) => s + (Number(r.avg_cpm) || 0), 0) / optedCount) * 10) / 10 : 0;
        return jres({
          org: cli.org,
          optedInCohortSize: optedCount,
          cohortAvgCPM: avgCPM,
          billableUnitsCharged: 1,
          auditLogged: true
        });
      }

      if (m === "POST" && path === "/api/v1/dashboard/seed-demo") {
        const denied = await requireAdmin(request, env, "注入演示数据");
        if (denied) return denied;
        const now = nowSec();
        // P1-10: random per-call password returned once (never a fixed demo credential).
        const demoPassword = `lx-demo-${randB64u(18)}`;
        let d = await env.DB.prepare("SELECT * FROM users WHERE email='demo@lingxi.ime'").first();
        if (!d) {
          const uid = crypto.randomUUID(), rk = `lx_live_${randHex(16)}`;
          await env.DB.prepare("INSERT INTO users (id,email,username,password_hash,api_key_hash,api_key_prefix,e2ee_salt,analytics_opt_in,opt_in_at,created_at,updated_at,last_login_at) VALUES (?,'demo@lingxi.ime','灵犀体验官',?,?,?,?,1,?,?,?,?)")
            .bind(uid, await hashPw(demoPassword), await sha256(rk), rk.slice(0, 14) + "...", randHex(32), now, now, now, now).run();
          d = await env.DB.prepare("SELECT * FROM users WHERE id=?").bind(uid).first();
        } else {
          await env.DB.prepare("UPDATE users SET password_hash=?, updated_at=? WHERE id=?").bind(await hashPw(demoPassword), now, d.id).run();
        }
        await env.DB.prepare("INSERT INTO devices (id,user_id,name,platform,app_ver,last_seen) VALUES ('iphone-16-pro',?,'iPhone 16 Pro','iOS',?,?) ON CONFLICT(user_id,id) DO UPDATE SET last_seen=excluded.last_seen").bind(d.id, VERSION, now).run();
        const nsSeed = [["lexicon", "user_lexicon", 12], ["settings", "lingxi_settings.json", 8], ["theme", "lingxi_theme.json", 5], ["phrases", "custom_words.json", 4]];
        for (let i = 0; i < nsSeed.length; i++) {
          const [ns, k, lt] = nsSeed[i];
          await env.DB.prepare("INSERT INTO sync_records (user_id,namespace,record_key,ciphertext_b64,lamport_ts,device_id,tombstone,schema_version,server_seq,updated_at) VALUES (?,?,?,'TFhFMV9ERU1PX0NJUEhFUg==',?,'iphone-16-pro',0,1,?,?) ON CONFLICT(user_id,namespace,record_key) DO UPDATE SET lamport_ts=excluded.lamport_ts,updated_at=excluded.updated_at")
            .bind(d.id, ns, k, lt, i + 1, now).run();
        }
        const hours = [9, 11, 14, 16, 20, 22];
        for (const h of hours) {
          await env.DB.prepare("INSERT INTO typing_habit_events (user_id,device_id,started_at,duration_seconds,committed_chars,committed_words,delete_count,glide_words,scheme_id,layout_id,active_hour,confusion_json,created_at) VALUES (?,'iphone-16-pro',?,42,68,26,3,7,'quanpin','qwerty26',?,?,?)")
            .bind(d.id, now - h * 60, h, JSON.stringify({ zh_z: 2, an_ang: 3, in_ing: 2, n_l: 1 }), now).run();
        }
        await env.DB.prepare("INSERT INTO ai_api_usage_logs (user_id,feature,provider,target_lang,formal_tone,input_chars,output_chars,latency_ms,created_at) VALUES (?,'polish','gemini','英文',0,42,64,420,?)").bind(d.id, now).run();
        await env.DB.prepare("INSERT INTO ai_api_usage_logs (user_id,feature,provider,target_lang,formal_tone,input_chars,output_chars,latency_ms,created_at) VALUES (?,'live_translate','gemini','英文',1,28,51,380,?)").bind(d.id, now).run();
        await env.DB.prepare("INSERT INTO consent_records (id,user_id,scope,granted,at,ip,policy_version) VALUES (?,?,'typing_analytics',1,?,?,?)").bind(crypto.randomUUID(), d.id, now, ip, "2026.11-v1").run();
        await recomputeProfile(env, d.id);
        await env.DB.prepare("UPDATE user_typing_profiles SET domain_affinity_json=? WHERE user_id=?").bind(JSON.stringify({ primaryDomain: "科技与研发", domainScores: { "科技与研发": 42, "商务与职场": 26, "日常与社交": 18, "学术与创作": 9 }, analyzedWordCount: 95, avgLexiconWordLength: 2.8, preferredTone: "清晰干练", topTerms: ["大模型", "Cloudflare", "SwiftUI", "端到端加密"] }), d.id).run();
        await recomputeProfile(env, d.id);
        return jres({ ok: true, seeded: true, userID: d.id, demoPassword });
      }

      return eres(404, "NOT_FOUND", `未找到接口: ${m} ${path}`);
    } catch (err) {
      if (err && err.status && err.code) return eres(err.status, err.code, err.message);
      return eres(500, "INTERNAL_ERROR", "服务端内部错误，请稍后重试", { requestId });
    }
  }
