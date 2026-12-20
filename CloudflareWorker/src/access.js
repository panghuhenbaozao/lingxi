// Cloudflare Access (Cf-Access-Jwt-Assertion) verification for Lingxi admin/dashboard routes.
//
// Depth-defense layer on top of ADMIN_TOKEN: when ACCESS_TEAM_DOMAIN and ACCESS_AUD are configured,
// admin/dashboard routes must carry a valid Access JWT injected by Cloudflare Access. This protects
// the Worker whether the request arrives directly via workers.dev or through the Pages proxy (the proxy
// must forward Cf-Access-Jwt-Assertion, or Access must be attached to the Worker itself).
//
// Enforcement is disabled (enforced: false, ok: true) ONLY when ACCESS_TEAM_DOMAIN and ACCESS_AUD are
// both absent, so this never blocks the App's normal sync/auth traffic — Access is only required on
// admin routes. A partial (only one of the two set) or malformed configuration is a configuration error:
// it throws ACCESS_CONFIG_INVALID (fail-closed 503) instead of being silently ignored, which would
// otherwise leave admin routes unprotected while looking "configured".

const enc = new TextEncoder();
const dec = new TextDecoder();

const b64uDec = (s) => {
  const p = String(s).replace(/-/g, "+").replace(/_/g, "/") + "===".slice((String(s).length + 3) % 4);
  const bin = atob(p);
  const o = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) o[i] = bin.charCodeAt(i);
  return o;
};

const nowSec = () => Math.floor(Date.now() / 1000);

const accessJwksCache = { team: "", keys: null, fetchedAt: 0 };

// 归一化团队域名：去掉协议前缀、尾斜杠与 .cloudflareaccess.com 后缀，并统一小写。
function normalizeTeamDomain(raw) {
  let s = String(raw || "").trim().replace(/^https?:\/\//i, "").replace(/\/+$/, "").toLowerCase();
  if (s.endsWith(".cloudflareaccess.com")) {
    s = s.slice(0, -".cloudflareaccess.com".length);
  }
  return s;
}

// 归一化后的域名必须是合法的 DNS 主机名（用于拼装 issuer / JWKS URL）。
// 带路径、空格、空标签、超长等一律视为配置错误，交由调用方 fail-closed 处理。
function isValidTeamDomain(domain) {
  if (!domain || domain.length > 253) return false;
  if (domain.startsWith(".") || domain.endsWith(".") || domain.includes("..")) return false;
  return domain.split(".").every((label) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
}

function invalidAccessConfig() {
  return {
    status: 503,
    code: "ACCESS_CONFIG_INVALID",
    message: "Cloudflare Access 配置不完整或格式非法：ACCESS_TEAM_DOMAIN 与 ACCESS_AUD 必须同时配置且域名合法，已启用 fail-closed 保护"
  };
}

async function fetchAccessJwks(env, team, forceRefresh = false) {
  const inlineJson = String(env?.ACCESS_JWKS_JSON || "").trim();
  if (inlineJson) {
    let parsed;
    try {
      parsed = JSON.parse(inlineJson);
    } catch {
      throw { status: 503, code: "ACCESS_KEY_INVALID", message: "Cloudflare Access 公钥格式无效，已启用 fail-closed 保护" };
    }
    const keys = Array.isArray(parsed?.keys) ? parsed.keys : [];
    if (!keys.length) {
      throw { status: 503, code: "ACCESS_KEY_INVALID", message: "Cloudflare Access 公钥集合为空，已启用 fail-closed 保护" };
    }
    return keys;
  }

  const now = nowSec();
  if (!forceRefresh && accessJwksCache.team === team && accessJwksCache.keys && now - accessJwksCache.fetchedAt < 3600) {
    return accessJwksCache.keys;
  }

  let resp;
  try {
    const fetchOpts = { headers: { Accept: "application/json" } };
    if (typeof AbortSignal !== "undefined" && typeof AbortSignal.timeout === "function") {
      fetchOpts.signal = AbortSignal.timeout(5000);
    }
    resp = await fetch(`https://${team}.cloudflareaccess.com/cdn-cgi/access/certs`, fetchOpts);
  } catch {
    throw { status: 503, code: "ACCESS_KEY_UNAVAILABLE", message: "无法连接 Cloudflare Access 公钥服务，已启用 fail-closed 保护" };
  }
  if (!resp.ok) {
    throw { status: 503, code: "ACCESS_KEY_UNAVAILABLE", message: "无法获取 Cloudflare Access 公钥，已启用 fail-closed 保护" };
  }
  let data;
  try {
    data = await resp.json();
  } catch {
    throw { status: 503, code: "ACCESS_KEY_INVALID", message: "Cloudflare Access 公钥响应解析失败，已启用 fail-closed 保护" };
  }
  const keys = Array.isArray(data?.keys) ? data.keys : [];
  if (!keys.length) {
    throw { status: 503, code: "ACCESS_KEY_INVALID", message: "Cloudflare Access 公钥集合为空，已启用 fail-closed 保护" };
  }
  accessJwksCache.team = team;
  accessJwksCache.keys = keys;
  accessJwksCache.fetchedAt = now;
  return keys;
}

// Returns { enforced, ok }. Never throws for a malformed/missing assertion (fail-closed -> ok:false);
// throws only for misconfiguration that cannot be resolved per-request: an unreachable/invalid Access
// public key (503 ACCESS_KEY_*) or a partial/malformed ACCESS_TEAM_DOMAIN/ACCESS_AUD setup
// (503 ACCESS_CONFIG_INVALID), so a broken Access configuration is loud rather than silently open.
export async function verifyAccessAssertion(request, env) {
  const rawTeam = String(env?.ACCESS_TEAM_DOMAIN || "").trim();
  const team = normalizeTeamDomain(rawTeam);
  const aud = String(env?.ACCESS_AUD || "").trim();
  // 仅原始配置均为空可关闭；畸形域名归一化为空不能伪装成未配置。
  if (!rawTeam && !aud) return { enforced: false, ok: true };
  if (!isValidTeamDomain(team) || !aud || aud.length > 512 || /\s/.test(aud)) {
    throw invalidAccessConfig();
  }

  const assertion = (request.headers.get("Cf-Access-Jwt-Assertion") || "").trim();
  if (!assertion) return { enforced: true, ok: false };

  const parts = assertion.split(".");
  if (parts.length !== 3) return { enforced: true, ok: false };

  let header, payload, sigBytes;
  try {
    header = JSON.parse(dec.decode(b64uDec(parts[0])));
    payload = JSON.parse(dec.decode(b64uDec(parts[1])));
    sigBytes = b64uDec(parts[2]);
  } catch {
    return { enforced: true, ok: false };
  }

  if (header?.alg !== "RS256") return { enforced: true, ok: false };

  const now = nowSec();
  const expectedIss = `https://${team}.cloudflareaccess.com`;
  const audClaim = payload?.aud;
  const audOk = Array.isArray(audClaim) ? audClaim.includes(aud) : audClaim === aud;
  if (!audOk) return { enforced: true, ok: false };
  if (payload?.iss !== expectedIss) return { enforced: true, ok: false };
  // exp == now 视为已过期（Access 断言在签发瞬间即失效），必须严格大于当前时间。
  if (typeof payload?.exp !== "number" || !Number.isFinite(payload.exp) || payload.exp <= now) {
    return { enforced: true, ok: false };
  }
  if (payload?.nbf !== undefined && (typeof payload.nbf !== "number" || !Number.isFinite(payload.nbf) || payload.nbf > now + 60)) {
    return { enforced: true, ok: false };
  }

  let keys = await fetchAccessJwks(env, team, false);
  const selectKeys = (list) => {
    const rsaKeys = list.filter((k) => k && k.kty === "RSA");
    if (typeof header.kid === "string" && header.kid.trim()) {
      return rsaKeys.filter((k) => k.kid === header.kid);
    }
    return rsaKeys;
  };
  let candidates = selectKeys(keys);
  if (!candidates.length && !String(env?.ACCESS_JWKS_JSON || "").trim() && now - accessJwksCache.fetchedAt >= 60) {
    keys = await fetchAccessJwks(env, team, true);
    candidates = selectKeys(keys);
  }
  if (!candidates.length) return { enforced: true, ok: false };

  const signingInput = enc.encode(`${parts[0]}.${parts[1]}`);
  for (const jwk of candidates) {
    try {
      const key = await crypto.subtle.importKey(
        "jwk",
        jwk,
        { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
        false,
        ["verify"]
      );
      const sigOk = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, sigBytes, signingInput);
      if (sigOk) return { enforced: true, ok: true };
    } catch {
      // Try next candidate JWK on key import mismatch; fail closed if none verifies.
    }
  }

  return { enforced: true, ok: false };
}
