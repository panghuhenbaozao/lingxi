// Pages 入口反代（CloudflareWorker/pages/_worker.js）的行为测试。
//
// 覆盖：
//   1. 固定上游 origin，路径与 query 原样转发；
//   2. "//host" 路径不会把请求变成协议相对 URL（防止开放代理/SSRF）；
//   3. 方法、请求体、自定义请求头保留，Host 头不转发；
//   4. 上游响应状态/头/正文透传，并带 X-Lingxi-Pages-Proxy 标记；
//   5. 上游不可用时返回 502 JSON，而不是抛出未处理异常。
//
// 运行：
//   node --test Tests/test_pages_proxy.mjs

import test, { afterEach } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const PROXY_PATH = path.join(ROOT, "CloudflareWorker", "pages", "_worker.js");
const UPSTREAM = "https://lingxi-cloud.1455952.workers.dev";
const PROXY_HEADER = "X-Lingxi-Pages-Proxy";
const originalFetch = globalThis.fetch;

const source = await readFile(PROXY_PATH, "utf8");
const mod = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`);
const proxy = mod.default;

afterEach(() => {
  globalThis.fetch = originalFetch;
});

function mockFetch(handler) {
  let captured = null;
  globalThis.fetch = async (url, init) => {
    captured = { url: String(url), init };
    return handler(String(url), init);
  };
  return () => captured;
}

test("forwards path, query, headers and returns upstream response with proxy marker", async () => {
  const captured = mockFetch(async () => new Response("{\"ok\":true}", {
    status: 201,
    headers: { "Content-Type": "application/json", "X-Upstream": "yes" },
  }));

  const request = new Request("https://lingxi-ime.pages.dev/api/v1/health?x=1", {
    headers: { "X-Test": "abc" },
  });
  const response = await proxy.fetch(request);
  const call = captured();

  assert.equal(call.url, `${UPSTREAM}/api/v1/health?x=1`);
  assert.equal(call.init.method, "GET");
  assert.equal(call.init.headers.get("x-test"), "abc");
  assert.equal(call.init.headers.get("host"), null);
  assert.equal(response.status, 201);
  assert.equal(response.headers.get("x-upstream"), "yes");
  assert.equal(response.headers.get(PROXY_HEADER), "v1");
  assert.equal(await response.text(), "{\"ok\":true}");
});

test("does not allow //host path confusion to change upstream origin", async () => {
  const captured = mockFetch(async () => new Response("ok"));

  const response = await proxy.fetch(new Request("https://lingxi-ime.pages.dev//evil.example/steal?next=//x"));
  const call = captured();
  const target = new URL(call.url);

  assert.equal(response.status, 200);
  assert.equal(target.origin, UPSTREAM);
  assert.equal(target.pathname, "//evil.example/steal");
  assert.equal(target.search, "?next=//x");
});

test("forwards POST method and body bytes", async () => {
  const captured = mockFetch(async () => new Response("done", { status: 200 }));
  const body = JSON.stringify({ namespace: "settings", key: "theme", ciphertext: "abc" });

  const response = await proxy.fetch(new Request("https://lingxi-ime.pages.dev/api/v1/sync/push", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body,
  }));
  const call = captured();

  assert.equal(response.status, 200);
  assert.equal(call.url, `${UPSTREAM}/api/v1/sync/push`);
  assert.equal(call.init.method, "POST");
  assert.equal(call.init.headers.get("content-type"), "application/json");
  assert.equal(Buffer.from(call.init.body).toString("utf8"), body);
});

test("returns 502 JSON with proxy marker when upstream fetch throws", async () => {
  globalThis.fetch = async () => {
    throw new Error("upstream down");
  };

  const response = await proxy.fetch(new Request("https://lingxi-ime.pages.dev/api/v1/health"));
  const body = await response.json();

  assert.equal(response.status, 502);
  assert.equal(response.headers.get(PROXY_HEADER), "v1");
  assert.equal(body.error.code, "UPSTREAM_UNAVAILABLE");
});

test("rejects POST bodies larger than 2 MiB with 413 without calling upstream", async () => {
  let upstreamCalled = false;
  globalThis.fetch = async () => {
    upstreamCalled = true;
    return new Response("ok");
  };
  const oversized = new Uint8Array(2 * 1024 * 1024 + 16);
  const response = await proxy.fetch(new Request("https://lingxi-ime.pages.dev/api/v1/sync/push", {
    method: "POST",
    headers: { "Content-Type": "application/octet-stream" },
    body: oversized,
  }));
  const body = await response.json();
  assert.equal(response.status, 413);
  assert.equal(body.error.code, "PAYLOAD_TOO_LARGE");
  assert.equal(upstreamCalled, false, "must reject oversized body before forwarding upstream");
});
