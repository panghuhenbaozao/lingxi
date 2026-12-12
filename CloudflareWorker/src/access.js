// Cloudflare Access (Cf-Access-Jwt-Assertion) verification for Lingxi admin/dashboard routes.
//
// Depth-defense layer on top of ADMIN_TOKEN: when ACCESS_TEAM_DOMAIN and ACCESS_AUD are configured,
// admin/dashboard routes must carry a valid Access JWT injected by Cloudflare Access. This protects
// the Worker whether the request arrives directly via workers.dev or through the Pages proxy (the proxy
// must forward Cf-Access-Jwt-Assertion, or Access must be attached to the Worker itself).
//
// When ACCESS_TEAM_DOMAIN/ACCESS_AUD are NOT configured, enforcement is disabled (enforced: false, ok: true)
// so this never blocks the App's normal sync/auth traffic — Access is only required on admin routes.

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

function normalizeTeamDomain(raw) {
  let s = String(raw || "").trim().replace(/^https?:\/\//i, "").replace(/\/+$/, "");
  if (s.toLowerCase().endsWith(".cloudflareaccess.com")) {
    s = s.slice(0, -".cloudflareaccess.com".length);
  }
  return s;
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

  const resp = await fetch(`https://${team}.cloudflareaccess.com/cdn-cgi/access/certs`, {
    headers: { Accept: "application/json" }
  });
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
// only an unreachable/invalid Access public key throws (fail-closed 503) so misconfiguration is loud.
export async function verifyAccessAssertion(request, env) {
  const team = normalizeTeamDomain(env?.ACCESS_TEAM_DOMAIN);
  const aud = String(env?.ACCESS_AUD || "").trim();
  if (!team || !aud) return { enforced: false, ok: true };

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
  if (typeof payload?.exp !== "number" || !Number.isFinite(payload.exp) || payload.exp < now) {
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
