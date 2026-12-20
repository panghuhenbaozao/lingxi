// Cloudflare Pages entry proxy for lingxi-ime.pages.dev.
//
// Why this exists:
// - The iOS App uses https://lingxi-ime.pages.dev as its default cloud endpoint
//   (see Shared/Services/CloudBackendConfig.swift) because Pages Anycast is
//   reachable from mainland China where *.workers.dev is often DNS-polluted.
// - The single backend implementation is CloudflareWorker/src/worker.js.
//   This Pages Function forwards every request to that Worker so both public
//   entrypoints always run the same version and share JWT_SECRET / ADMIN_TOKEN.
//
// Security notes:
// - The upstream origin is a fixed constant; request pathname/search are copied
//   onto a URL object anchored at the upstream origin. Never build the target with
//   string concatenation like new URL(path, UPSTREAM), because a request path
//   starting with "//" would be treated as a protocol-relative host (open proxy).
// - Request bodies are forwarded as bytes; responses keep upstream headers and
//   stream the upstream body back unchanged.
// - The X-Lingxi-Pages-Proxy response header lets Tools/probe_backend.py detect
//   a stale independent Pages deployment that no longer forwards to the Worker.

const UPSTREAM_ORIGIN = "https://lingxi-cloud.1455952.workers.dev";
const PROXY_HEADER = "X-Lingxi-Pages-Proxy";
const PROXY_VERSION = "v1";
const MAX_PROXY_BODY_BYTES = 2 * 1024 * 1024;

async function readLimitedBody(request, maxBytes) {
  const cl = request.headers.get("content-length");
  if (cl !== null) {
    const declared = Number(cl);
    if (!Number.isFinite(declared) || declared < 0 || declared > maxBytes) {
      return null;
    }
  }
  if (!request.body || typeof request.body.getReader !== "function") {
    const buf = await request.arrayBuffer();
    return buf.byteLength <= maxBytes ? buf : null;
  }
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    if (!value) continue;
    total += value.byteLength;
    if (total > maxBytes) {
      try { await reader.cancel(); } catch {}
      return null;
    }
    chunks.push(value);
  }
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return merged.buffer;
}

function upstreamURL(requestURL) {
  const incoming = new URL(requestURL);
  const target = new URL(UPSTREAM_ORIGIN);
  target.pathname = incoming.pathname;
  target.search = incoming.search;
  return target;
}

function proxyError(status, code, message) {
  return new Response(JSON.stringify({ error: { code, message } }), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Access-Control-Allow-Origin": "*",
      [PROXY_HEADER]: PROXY_VERSION,
    },
  });
}

export default {
  async fetch(request) {
    const target = upstreamURL(request.url);
    const headers = new Headers(request.headers);
    headers.delete("host");

    const init = {
      method: request.method,
      headers,
      redirect: "manual",
    };
    if (request.method !== "GET" && request.method !== "HEAD") {
      const limitedBody = await readLimitedBody(request, MAX_PROXY_BODY_BYTES);
      if (limitedBody === null) {
        return proxyError(413, "PAYLOAD_TOO_LARGE", "请求体超过 2 MiB 大小限制");
      }
      init.body = limitedBody;
    }

    let upstream;
    try {
      upstream = await fetch(target.toString(), init);
    } catch {
      return proxyError(502, "UPSTREAM_UNAVAILABLE", "后端暂时不可用，请稍后重试");
    }

    const responseHeaders = new Headers(upstream.headers);
    responseHeaders.set(PROXY_HEADER, PROXY_VERSION);
    return new Response(upstream.body, {
      status: upstream.status,
      statusText: upstream.statusText,
      headers: responseHeaders,
    });
  },
};
