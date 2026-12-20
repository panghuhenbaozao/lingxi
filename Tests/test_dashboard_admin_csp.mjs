// 看板（dashboard.js）与 CSP nonce 的可执行行为测试。
//
// 覆盖：
//   1. 渲染出的 HTML 只含带 nonce 的内联脚本，且没有任何内联事件处理器（onclick/oninput/onkeydown…）；
//   2. 内联脚本可被 vm.Script 编译（不存在未匹配的多余括号）；
//   3. CSP script-src 使用 nonce、不含 unsafe-inline，且与页面所有 <script nonce> 完全一致
//      （覆盖看板与 Apple 通行密钥两个页面）；
//   4. 管理员令牌：成功 / 取消 / 错误令牌（有界单次重试后清空）、令牌只存标签页内存、
//      启动即移除遗留 lx_admin_token 且从不读取、存储异常不阻断控制台启动；
//   5. 事件绑定：data-action 委托、tab 切换、input/keydown 均走 addEventListener，
//      词包卡片按钮不再使用 onclick 属性。
//
// 运行（Worker 源目录的 package.json 已声明 ESM，使用 Node 20+）：
//   node --test Tests/test_dashboard_admin_csp.mjs
// CI 与本地使用同一条命令。

import test from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import { readFileSync } from "node:fs";
import { webcrypto } from "node:crypto";

const TEST_FILE = "Tests/test_dashboard_admin_csp.mjs";

// worker.js / dashboard.js / access.js 都是 Worker 侧 ESM，
// CloudflareWorker/src/package.json 声明 type=module，不依赖实验加载标志。
async function importEsm(relativePath, label) {
  try {
    return await import(relativePath);
  } catch (err) {
    const esmHint = [
      "ERR_UNKNOWN_FILE_EXTENSION",
      "ERR_MODULE_NOT_FOUND",
      "ERR_UNSUPPORTED_ESM_URL_SCHEME",
      "ERR_UNSUPPORTED_DIR_IMPORT"
    ];
    if (esmHint.includes(err?.code)) {
      throw new Error(
        `${label} 为 ESM，请确认 Worker 源目录的 type=module 与 Node 20+：\n` +
          `  node --test ${TEST_FILE}\n` +
          `（原始错误：${err.message}）`
      );
    }
    throw err;
  }
}

const importWorker = () => importEsm("../CloudflareWorker/src/worker.js", "Worker 源码");
const importDashboard = () => importEsm("../CloudflareWorker/src/dashboard.js", "看板源码");

// ---------------------------------------------------------------- 渲染与脚本提取

async function renderDashboard(nonce = "testnonce0123456789abcdef01234567") {
  const dashboard = await importDashboard();
  return dashboard.renderDashboardHTML(nonce);
}

function extractInlineScript(html) {
  const matches = [...html.matchAll(/<script([^>]*)>([\s\S]*?)<\/script>/g)];
  assert.equal(matches.length, 1, "页面应只包含一个内联 <script>");
  const attrs = matches[0][1];
  assert.match(attrs, /\snonce="[^"]+"/, "内联脚本必须带 nonce 属性");
  return matches[0][2];
}

// ---------------------------------------------------------------- 极简 DOM 桩

function matchesSelector(el, sel) {
  if (!sel) return false;
  const attrRe = /\[([\w:-]+)(?:="([^"]*)")?\]/g;
  const attrs = [];
  let m;
  while ((m = attrRe.exec(sel))) attrs.push([m[1], m[2]]);
  const rest = sel.replace(attrRe, "").trim();
  const classes = (rest.match(/\.[-\w]+/g) || []).map((c) => c.slice(1));
  const idMatch = rest.match(/#([-\w]+)/);
  const tag = rest.replace(/[.#][-\w]+/g, "").trim();
  const classOk = classes.every((c) => (el.attrs.class || "").split(/\s+/).includes(c));
  const idOk = !idMatch || el.attrs.id === idMatch[1];
  const tagOk = !tag || el.tagName === tag.toUpperCase();
  const attrOk = attrs.every(([k, v]) => k in el.attrs && (v === undefined || el.attrs[k] === v));
  return classOk && idOk && tagOk && attrOk;
}

class FakeClassList {
  constructor() { this.set = new Set(); }
  add(...names) { names.forEach((n) => this.set.add(n)); }
  remove(...names) { names.forEach((n) => this.set.delete(n)); }
  contains(name) { return this.set.has(name); }
  toggle(name, force) {
    const on = force === undefined ? !this.set.has(name) : Boolean(force);
    if (on) this.set.add(name); else this.set.delete(name);
    return on;
  }
}

class FakeElement {
  constructor(tag, attrs = {}) {
    this.tagName = String(tag).toUpperCase();
    this.attrs = { ...attrs };
    this.parentNode = null;
    this.children = [];
    this.listeners = new Map();
    this.classList = new FakeClassList();
    for (const c of String(attrs.class || "").split(/\s+/).filter(Boolean)) this.classList.add(c);
    this.style = {};
    this._text = "";
    this._html = "";
    this.value = "";
  }
  get dataset() {
    return Object.fromEntries(Object.entries(this.attrs)
      .filter(([key]) => key.startsWith("data-"))
      .map(([key, value]) => [key.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase()), value]));
  }
  get id() { return this.attrs.id || ""; }
  set id(v) { this.attrs.id = v; }
  get checked() { return "checked" in this.attrs; }
  set checked(v) { if (v) this.attrs.checked = ""; else delete this.attrs.checked; }
  get textContent() { return this._text; }
  set textContent(v) { this._text = String(v); }
  get innerHTML() { return this._html; }
  set innerHTML(v) { this._html = String(v); }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  addEventListener(type, fn) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(fn);
  }
  removeEventListener(type, fn) {
    const list = this.listeners.get(type) || [];
    const idx = list.indexOf(fn);
    if (idx >= 0) list.splice(idx, 1);
  }
  append(...nodes) { nodes.forEach((n) => this.appendChild(n)); }
  appendChild(node) { node.parentNode = this; this.children.push(node); return node; }
  closest(sel) {
    for (let node = this; node; node = node.parentNode) {
      if (matchesSelector(node, sel)) return node;
    }
    return null;
  }
  click() { this.dispatch("click", makeEvent(this)); }
  dispatch(type, event) {
    for (const fn of [...(this.listeners.get(type) || [])]) fn(event);
  }
  listenerCount(type) { return (this.listeners.get(type) || []).length; }
}

function makeEvent(target, extra = {}) {
  return {
    target,
    preventDefault() {},
    stopPropagation() {},
    isComposing: false,
    shiftKey: false,
    ctrlKey: false,
    metaKey: false,
    key: "",
    ...extra
  };
}

// 从渲染出的 HTML 中解析出带 id / class / data-action 的元素，作为 DOM 桩的数据源。
function parseElements(html) {
  const all = [];
  const byId = new Map();
  const tagRe = /<([a-zA-Z][a-zA-Z0-9-]*)((?:"[^"]*"|'[^']*'|[^>"'])*)>/g;
  let m;
  while ((m = tagRe.exec(html))) {
    const tag = m[1].toLowerCase();
    if (tag === "script" || tag === "style") continue;
    const attrs = {};
    for (const am of m[2].matchAll(/([\w:-]+)\s*=\s*"([^"]*)"/g)) attrs[am[1]] = am[2];
    // 布尔属性（如 checked）没有值，单独补一次。
    for (const am of m[2].matchAll(/\s([a-zA-Z_:][-\w:]*)(?=\s|\/|$)/g)) {
      if (!(am[1] in attrs)) attrs[am[1]] = "";
    }
    if (!attrs.id && !attrs.class && !("data-action" in attrs)) continue;
    const el = new FakeElement(tag, attrs);
    // 简单元素的初始纯文本来自真实 HTML，不把静态标签初始化误判为脚本失效。
    const remaining = html.slice(tagRe.lastIndex);
    const initialText = remaining.match(/^([^<]*)<\//);
    if (initialText) el.textContent = initialText[1];
    all.push(el);
    if (attrs.id && !byId.has(attrs.id)) byId.set(attrs.id, el);
  }
  return { all, byId };
}

function createDocument(html) {
  const { all, byId } = parseElements(html);
  const created = [];
  const docListeners = new Map();
  const document = {
    all,
    byId,
    created,
    documentElement: new FakeElement("html"),
    body: new FakeElement("body"),
    title: "",
    getElementById: (id) => byId.get(id) || null,
    querySelectorAll: (sel) => all.filter((el) => matchesSelector(el, sel)),
    querySelector: (sel) => all.find((el) => matchesSelector(el, sel)) || null,
    createElement: (tag) => {
      const el = new FakeElement(tag);
      created.push(el);
      return el;
    },
    createTextNode: (t) => ({ nodeType: 3, text: String(t) }),
    addEventListener(type, fn) {
      if (!docListeners.has(type)) docListeners.set(type, []);
      docListeners.get(type).push(fn);
    },
    listenerCount(type) { return (docListeners.get(type) || []).length; },
    dispatch(type, event) {
      for (const fn of [...(docListeners.get(type) || [])]) fn(event);
    }
  };
  return document;
}

// ---------------------------------------------------------------- 存储 / fetch / 沙箱

function createStorage({ throwOnAccess = false, seed = {} } = {}) {
  const map = new Map(Object.entries(seed));
  const getItemCalls = [];
  const removeItemCalls = [];
  const setItemCalls = [];
  return {
    map,
    getItemCalls,
    removeItemCalls,
    setItemCalls,
    getItem(k) {
      getItemCalls.push(k);
      if (throwOnAccess) throw new Error("storage 被禁用");
      return map.has(k) ? map.get(k) : null;
    },
    setItem(k, v) {
      setItemCalls.push([k, v]);
      if (throwOnAccess) throw new Error("storage 被禁用");
      map.set(k, String(v));
    },
    removeItem(k) {
      removeItemCalls.push(k);
      if (throwOnAccess) throw new Error("storage 被禁用");
      map.delete(k);
    },
    clear() { if (!throwOnAccess) map.clear(); },
    key(i) { return [...map.keys()][i] ?? null; },
    get length() { return map.size; }
  };
}

function stubResponse(status, body) {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
    text: async () => JSON.stringify(body)
  };
}

function createFetchStub(routes) {
  const calls = [];
  const impl = async (input, options = {}) => {
    const url = String(input);
    const method = String(options.method || "GET").toUpperCase();
    const headers = { ...(options.headers || {}) };
    const body = options.body;
    calls.push({ url, method, headers, body });
    const route = routes.find((r) => r.match(url, method));
    if (!route) {
      return stubResponse(404, { error: { code: "NOT_FOUND", message: `未匹配到测试桩路由: ${method} ${url}` } });
    }
    return route.respond({ url, method, headers, body, calls });
  };
  return { impl, calls };
}

const OVERVIEW = {
  version: "5.2.0",
  stats: {
    users: 3, optedInUsers: 2, syncRecords: 9, activeDevices: 2, habitEvents: 5,
    aiApiLogs: 4, avgAiLatencyMs: 120, b2bBillableUnits: 1
  },
  syncNamespaces: [{ namespace: "lexicon", count: 4, maxLamport: 9, lastUpdated: 1700000000 }],
  devices: [{ username: "demo", name: "iPhone 16 Pro", platform: "iOS", appVer: "5.2.0", lastSeen: 1700000000 }],
  aggregate: {
    hourlyRhythm: { 9: 10 },
    schemeBreakdown: { quanpin: 10 },
    aiBreakdown: { polish: { calls: 2, avgLatencyMs: 120 } },
    confusionMatrix: { zh_z: 3 },
    domainScores: { "科技与研发": 5 }
  },
  profiles: [{
    userID: "abcd1234-ef", username: "demo", email: "a***@example.com",
    primaryScheme: "quanpin", primaryLayout: "qwerty26", avgCPM: 60, peakCPM: 90,
    avgWordLength: 2, backspaceRate: 0.1, undoLearnRate: 0.05, glideRatio: 0.2,
    habitTags: ["稳健流畅输入"], tuningRecommendations: []
  }],
  communityPacks: [{
    id: "pack_1", name: "测试词包", category: "社区共创", version: "1.0.0",
    description: "d", tsv: "lx\t灵犀", wordCount: 1, isCustom: true
  }],
  b2bClients: [{ id: "c1", org: "企业A", keyPrefix: "lxb_live_1234...", scopes: "profile:read", callCount: 1, billableUnits: 2 }],
  consentSummary: { total: 1, granted: 1, revoked: 0, byScope: [{ scope: "typing_analytics", granted: 1, revoked: 0 }] },
  b2bAuditLogs: [{ org: "企业A", endpoint: "/api/v1/b2b/aggregate-profiles", scopeUsed: "aggregate:read", statusCode: 200, createdAt: 1700000000 }]
};

function overviewRoute(token) {
  return {
    match: (url, method) => method === "GET" && url.startsWith("/api/v1/dashboard/overview"),
    respond: (ctx) =>
      ctx.headers["X-Admin-Token"] === token
        ? stubResponse(200, OVERVIEW)
        : stubResponse(401, { error: { code: "ADMIN_AUTH_REQUIRED", message: "需要管理员令牌" } })
  };
}

const OPEN_ROUTE = {
  match: (url, method) => method === "GET" && url.startsWith("/api/v1/dashboard/overview"),
  respond: () => stubResponse(200, OVERVIEW)
};

function buildSandbox({ html, storage, fetchImpl, promptImpl }) {
  const document = createDocument(html);
  const promptCalls = [];
  const sandbox = {
    document,
    localStorage: storage,
    fetch: fetchImpl,
    location: { origin: "https://lingxi.example.workers.dev", hostname: "lingxi.example.workers.dev", host: "lingxi.example.workers.dev" },
    navigator: { clipboard: { writeText: async () => {} } },
    crypto: webcrypto,
    EventSource: class StubEventSource {
      constructor(url) { this.url = url; this.onmessage = null; }
      close() {}
    },
    // Node 的 URL 没有 createObjectURL/revokeObjectURL，这里补一个最小实现（不污染全局 URL）。
    URL: Object.assign(class extends globalThis.URL {}, {
      createObjectURL: () => "blob:fake",
      revokeObjectURL: () => {}
    }),
    Blob: globalThis.Blob,
    TextEncoder: globalThis.TextEncoder,
    TextDecoder: globalThis.TextDecoder,
    // 显式注入 Intl：vm 上下文的 Date#toLocaleString 依赖它，缺失会让渲染抛错。
    Intl: globalThis.Intl,
    btoa: globalThis.btoa,
    atob: globalThis.atob,
    setTimeout: () => 0,
    clearTimeout: () => {},
    console
  };
  sandbox.window = {
    prompt: (msg) => {
      promptCalls.push(msg);
      return promptImpl(msg);
    },
    crypto: webcrypto
  };
  return { sandbox, document, promptCalls };
}

async function runDashboard({ html, storage, routes, promptImpl = () => null }) {
  const { impl, calls } = createFetchStub(routes);
  const { sandbox, document, promptCalls } = buildSandbox({
    html, storage, fetchImpl: impl, promptImpl
  });
  const code = extractInlineScript(html);
  const script = new vm.Script(code, { filename: "dashboard-inline.js" });
  const context = vm.createContext(sandbox, { name: "dashboard" });
  script.runInContext(context);
  return { document, calls, promptCalls, storage, script, code };
}

async function waitFor(fn, { timeout = 2000, interval = 5, label = "条件" } = {}) {
  const start = Date.now();
  for (;;) {
    const value = await fn();
    if (value) return value;
    if (Date.now() - start > timeout) throw new Error(`waitFor 超时：${label}`);
    await new Promise((r) => setTimeout(r, interval));
  }
}

function findByAction(document, action) {
  const el = document.all.find((e) => e.attrs["data-action"] === action);
  assert.ok(el, `页面应存在 data-action="${action}" 的元素`);
  return el;
}

// ================================================================ 渲染与编译

test("看板 HTML：唯一内联脚本带 nonce，且不含任何内联事件处理器", async () => {
  const html = await renderDashboard();

  assert.match(html, /<script nonce="[^"]+">/, "内联脚本必须带 nonce");
  assert.equal((html.match(/<script/g) || []).length, 1, "看板页面只应有一个内联脚本");
  for (const handler of ["onclick", "oninput", "onkeydown", "onchange", "onerror", "onload", "onsubmit", "onmouseover"]) {
    assert.ok(!new RegExp(`${handler}\\s*=`).test(html), `渲染出的 HTML 不得包含内联事件处理器 ${handler}=`);
  }
  assert.ok(!html.includes("ADMIN_TOKEN ="), "内联脚本不得再引用未定义的全局 ADMIN_TOKEN");
});

test("看板内联脚本可被 vm.Script 编译（无未匹配的多余括号）", async () => {
  const html = await renderDashboard();
  const code = extractInlineScript(html);
  assert.doesNotThrow(() => new vm.Script(code, { filename: "dashboard-inline.js" }), "内联脚本必须能编译");
  assert.match(code, /const adminCtrl = createAdminTokenController\(window\.prompt\);/);
  assert.match(code, /adminCtrl\.buildHeaders\(/);
  assert.match(code, /adminCtrl\.handleAuthFailure\(/);
});

// ================================================================ 管理员令牌

test("管理员令牌：输入正确令牌 → 单次弹窗、重试成功，令牌随请求发送且 UI 正常渲染", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  const { document, calls, promptCalls } = await runDashboard({
    html,
    storage,
    routes: [overviewRoute("good-admin-token")],
    promptImpl: () => "good-admin-token"
  });

  await waitFor(() => calls.length >= 2, { label: "两次 overview 请求" });
  assert.equal(promptCalls.length, 1, "401 时只应弹窗一次");
  assert.equal(calls.length, 2, "首次 401 + 一次有界重试，共两次请求");
  assert.equal(calls[0].headers["X-Admin-Token"], undefined, "首次请求不应携带管理员令牌");
  assert.equal(calls[1].headers["X-Admin-Token"], "good-admin-token", "重试请求应携带输入的令牌");
  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染" });
  assert.equal(document.byId.get("srv-st").textContent, "Cloudflare D1 在线 v5.2.0");
});

test("管理员令牌：用户取消弹窗 → 不重试、不携带令牌、内存令牌保持清空", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  const { document, calls, promptCalls } = await runDashboard({
    html,
    storage,
    routes: [overviewRoute("good-admin-token")],
    promptImpl: () => null
  });

  await waitFor(() => calls.length >= 1, { label: "首次 overview 请求" });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(calls.length, 1, "取消弹窗后不得重试");
  assert.equal(promptCalls.length, 1);
  assert.equal(calls[0].headers["X-Admin-Token"], undefined);

  // 再次触发请求：仍不得携带任何管理员令牌（内存中已清空）。
  document.dispatch("click", makeEvent(findByAction(document, "refreshAll")));
  await waitFor(() => calls.length >= 2, { label: "第二次 overview 请求" });
  assert.equal(calls[1].headers["X-Admin-Token"], undefined, "取消后内存令牌必须为空");
  assert.equal(calls.length, 2, "取消后不得出现额外重试");
});

test("管理员令牌：错误令牌 → 有界单次重试后清空，不反复重试", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  // 第一次弹窗给出错误令牌；之后的弹窗一律取消，用于验证错误令牌已被清空。
  let promptCount = 0;
  const { document, calls, promptCalls } = await runDashboard({
    html,
    storage,
    routes: [overviewRoute("good-admin-token")],
    promptImpl: () => {
      promptCount += 1;
      return promptCount === 1 ? "wrong-admin-token" : null;
    }
  });

  await waitFor(() => calls.length >= 2, { label: "重试请求" });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(promptCalls.length, 1, "错误令牌也只弹窗一次");
  assert.equal(calls.length, 2, "重试一次后必须停止，不得递归重试");
  assert.equal(calls[1].headers["X-Admin-Token"], "wrong-admin-token");

  // 触发后续请求：错误令牌必须已被清空（本次弹窗取消，因此不会再有重试）。
  document.dispatch("click", makeEvent(findByAction(document, "refreshAll")));
  await waitFor(() => calls.length >= 3, { label: "第三次 overview 请求" });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(calls[2].headers["X-Admin-Token"], undefined, "重试失败后必须清空内存令牌");
  assert.equal(calls.length, 3, "清空后不得携带错误令牌再次重试");
});

test("管理员令牌：仅存标签页内存，启动即移除遗留 lx_admin_token 且从不读取", async () => {
  const html = await renderDashboard();
  const storage = createStorage({ seed: { lx_admin_token: "legacy-admin-secret" } });
  const { calls } = await runDashboard({
    html,
    storage,
    routes: [overviewRoute("good-admin-token")],
    promptImpl: () => null
  });

  assert.ok(storage.removeItemCalls.includes("lx_admin_token"), "启动时必须移除遗留 lx_admin_token");
  assert.ok(!storage.getItemCalls.includes("lx_admin_token"), "不得读取遗留 lx_admin_token");
  assert.ok(!storage.map.has("lx_admin_token"), "遗留 lx_admin_token 不得残留在存储中");
  assert.ok(![...storage.map.keys()].some((k) => k.includes("admin")), "存储中不得出现任何 admin 令牌键");

  const serialized = JSON.stringify(calls);
  assert.ok(!serialized.includes("legacy-admin-secret"), "遗留令牌不得被复用或发送");
});

test("存储异常（隐私模式）不阻断控制台启动，普通登录令牌仍可写入内存", async () => {
  const html = await renderDashboard();
  const storage = createStorage({ throwOnAccess: true });
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/auth/register"),
      respond: () => stubResponse(201, { accessToken: "lxt.web-token", userID: "u1" })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/me"),
      respond: (ctx) =>
        ctx.headers.Authorization === "Bearer lxt.web-token"
          ? stubResponse(200, { user: { username: "web用户", email: "w***@example.com", apiKeyPrefix: "lx_live_1234...", e2eeSalt: "salt" }, syncRecords: [], devices: [] })
          : stubResponse(401, { error: { code: "UNAUTHORIZED", message: "请先登录" } })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });

  // 启动即完成渲染，说明 localStorage 抛错没有阻断 UI。
  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染（存储异常下）" });
  assert.equal(document.byId.get("me-badge").textContent, "未登录");

  // 注册：存储写入失败被降级，但内存令牌与后续请求照常工作。
  document.dispatch("click", makeEvent(findByAction(document, "webRegister")));
  await waitFor(() => calls.some((c) => c.method === "POST" && c.url.startsWith("/api/v1/auth/register")), { label: "注册请求" });
  await waitFor(() => document.byId.get("me-badge").textContent.includes("已登录"), { label: "登录态渲染" });
  const meCall = calls.find((c) => c.url.startsWith("/api/v1/me"));
  assert.equal(meCall.headers.Authorization, "Bearer lxt.web-token", "内存令牌应正常用于鉴权");
  assert.equal(storage.map.size, 0, "存储不可用时不得写入任何内容");
});

test("正常登录：lx_cf_token 正常持久化，且不写入任何管理员令牌", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/auth/login"),
      respond: () => stubResponse(200, { accessToken: "lxt.web-token", userID: "u1" })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/me"),
      respond: () => stubResponse(200, { user: { username: "web用户" }, syncRecords: [], devices: [] })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });

  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染" });
  document.dispatch("click", makeEvent(findByAction(document, "webLogin")));
  await waitFor(() => storage.map.get("lx_cf_token") === "lxt.web-token", { label: "会话令牌落盘" });
  assert.equal(storage.map.get("lx_cf_token"), "lxt.web-token");
  assert.ok(![...storage.map.keys()].some((k) => k.includes("admin")), "不得写入管理员令牌键");
  const meCall = calls.find((c) => c.url.startsWith("/api/v1/me"));
  assert.equal(meCall.headers.Authorization, "Bearer lxt.web-token");
});

// ---------------------------------------------------------------- relay 测试工具（LXRL2 互通向量）

const RELAY_SECRET = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const RELAY_TOKEN = `LXR2.294817.${RELAY_SECRET}`;

function parseRelayToken(raw) {
  const parts = String(raw).trim().split(".");
  assert.equal(parts[0], "LXR2");
  const b64 = parts[2].replace(/-/g, "+").replace(/_/g, "/") + "==";
  return { pairCode: parts[1], secret: parts[2], secretBytes: new Uint8Array(Buffer.from(b64, "base64")) };
}

function bytesToB64u(bytes) {
  return Buffer.from(bytes).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function deriveRelayKey(secretBytes) {
  const enc = new TextEncoder();
  const baseKey = await webcrypto.subtle.importKey("raw", secretBytes, "HKDF", false, ["deriveKey"]);
  return webcrypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: enc.encode("lingxi-relay-kdf-salt.v2"), info: enc.encode("lingxi-relay-aes256gcm.v2") },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["decrypt"]
  );
}

async function relayChannelId(secretBytes) {
  const enc = new TextEncoder();
  const dom = enc.encode("lingxi-relay-channel.v2|");
  const buf = new Uint8Array(dom.length + secretBytes.length);
  buf.set(dom, 0);
  buf.set(secretBytes, dom.length);
  return bytesToB64u(new Uint8Array(await webcrypto.subtle.digest("SHA-256", buf)));
}

async function openRelayCiphertext(item, tokenInfo) {
  assert.ok(item.ciphertext.startsWith("LXRL2:"));
  const raw = new Uint8Array(Buffer.from(item.ciphertext.slice(6), "base64"));
  const iv = raw.slice(0, 12);
  const body = raw.slice(12);
  const channelId = await relayChannelId(tokenInfo.secretBytes);
  const key = await deriveRelayKey(tokenInfo.secretBytes);
  const aad = new TextEncoder().encode(`LXRL2-AAD|v2|ch=${channelId}|item=${item.itemId}|sender=${item.senderDevice}|exp=${item.expiresAt}`);
  const plain = await webcrypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: aad }, key, body);
  return new TextDecoder().decode(plain);
}

// ================================================================ 事件绑定

test("看板 relay：配对令牌校验、强制 LXRL2 加密、密钥只走请求头、流式 fetch 不再用 EventSource", async () => {
  const html = await renderDashboard();
  assert.ok(!html.includes("relay-e2ee"), "不得保留 E2EE 开关或明文回退");
  assert.ok(!html.includes("LXRL1"), "看板不应再出现旧 LXRL1 协议");
  assert.ok(!/EventSource\s*\(/.test(html), "看板不得使用无法设置请求头的 EventSource");
  assert.ok(html.includes('id="relay-token"'), "看板应提供配对令牌输入框");

  const storage = createStorage();
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/relay/clipboard"),
      respond: () => stubResponse(201, { ok: true, id: 1 })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/relay/clipboard"),
      respond: () => stubResponse(200, { items: [] })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/relay/stream"),
      respond: () => ({ ok: false, status: 401, json: async () => ({ error: { code: "UNAUTHORIZED" } }), text: async () => "{}" })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });
  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染" });
  const tokenEl = document.byId.get("relay-token");
  const txtEl = document.byId.get("relay-txt");

  // 6 位码不能单独作为桥接凭据
  tokenEl.value = "294817";
  document.dispatch("click", makeEvent(findByAction(document, "pushRelay")));
  txtEl.value = "普通文本";
  document.dispatch("click", makeEvent(findByAction(document, "pushRelay")));
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(calls.filter((c) => c.method === "POST" && c.url.startsWith("/api/v1/relay/clipboard")).length, 0, "仅 6 位码不得发起 relay 请求");

  // 合法令牌：加密发送、AAD 正确可自解、服务端只看到密文
  tokenEl.value = RELAY_TOKEN;
  txtEl.value = "看板测试消息";
  document.dispatch("click", makeEvent(findByAction(document, "pushRelay")));
  await waitFor(() => calls.some((c) => c.method === "POST" && c.url.startsWith("/api/v1/relay/clipboard")), { label: "relay POST" });
  const post = calls.find((c) => c.method === "POST" && c.url.startsWith("/api/v1/relay/clipboard"));
  assert.equal(post.headers["X-Relay-Channel-Secret"], RELAY_SECRET);
  assert.ok(!post.url.includes(RELAY_SECRET), "通道密钥不得出现在 URL");
  const body = JSON.parse(post.body);
  assert.ok(!post.body.includes("看板测试消息"), "发送请求体不得含明文");
  assert.equal(await openRelayCiphertext(body, parseRelayToken(RELAY_TOKEN)), "看板测试消息");

  // 连接实时通道：fetch + ReadableStream + 请求头鉴权
  document.dispatch("click", makeEvent(findByAction(document, "connectSSE")));
  await waitFor(() => calls.some((c) => c.url === "/api/v1/relay/stream"), { label: "relay stream 请求" });
  const streamCall = calls.find((c) => c.url === "/api/v1/relay/stream");
  assert.equal(streamCall.headers["X-Relay-Channel-Secret"], RELAY_SECRET, "实时流也必须用请求头携带密钥");
  assert.equal(streamCall.headers.Accept, "text/event-stream");
  assert.ok(!streamCall.url.includes("code="), "SSE URL 不得携带配对码或密钥");
});

test("relay SSE：使用真实换行分隔帧、自动重连，且自托管 HTML 无双重转义", async () => {
  const html = await renderDashboard();
  assert.ok(html.includes("buf.indexOf('\\n\\n')"), "Worker 渲染脚本应使用 JS 换行转义");
  assert.ok(!html.includes("buf.indexOf('\\\\n\\\\n')"), "Worker 渲染脚本不得出现字面反斜杠+n");
  assert.ok(html.includes("实时通道重连中"), "Worker 看板应包含流结束后的重连逻辑");
  const serverHtml = readFileSync(new URL("../Server/dashboard.html", import.meta.url), "utf8");
  assert.ok(serverHtml.includes("buf.indexOf('\\n\\n')"), "自托管 HTML 应使用真实 JS 换行转义（单反斜杠）");
  assert.ok(!serverHtml.includes("buf.indexOf('\\\\n\\\\n')"), "自托管 HTML 不得包含双反斜杠（字面反斜杠+n）");
  assert.ok(serverHtml.includes("实时通道重连中"), "自托管看板应包含流结束后的重连逻辑");

  const streamChunk = new TextEncoder().encode('data: {"items":[]}\n\n');
  const storage = createStorage();
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/relay/stream"),
      respond: () => ({
        ok: true,
        status: 200,
        body: {
          getReader() {
            let sent = false;
            return {
              async read() {
                if (!sent) { sent = true; return { done: false, value: streamChunk }; }
                return { done: true };
              }
            };
          }
        }
      })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/relay/clipboard"),
      respond: () => stubResponse(200, { items: [] })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });
  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染" });
  document.byId.get("relay-token").value = RELAY_TOKEN;
  document.dispatch("click", makeEvent(findByAction(document, "connectSSE")));
  await waitFor(
    () => calls.filter((c) => c.method === "GET" && c.url.startsWith("/api/v1/relay/clipboard")).length >= 2,
    { label: "SSE 帧触发 loadRelay 重新拉取" }
  );
  assert.ok(calls.some((c) => c.url === "/api/v1/relay/stream"), "应发起流式连接");
});

test("事件绑定：tab 切换、data-action 委托、input/keydown 均通过 addEventListener 生效", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/dashboard/seed-demo"),
      respond: () => stubResponse(200, { ok: true })
    },
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/relay/clipboard"),
      respond: () => stubResponse(201, { ok: true })
    },
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/relay/clipboard"),
      respond: () => stubResponse(200, { items: [] })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });

  await waitFor(() => document.byId.get("k-users").textContent === "3 / 2", { label: "KPI 渲染" });

  // 1) tab 切换走 tab-bar 上的 click 委托
  const tabBar = document.byId.get("tab-bar");
  assert.equal(tabBar.listenerCount("click"), 1, "tab-bar 应通过 addEventListener 绑定 click");
  const habitsTab = document.querySelectorAll(".tab").find((el) => el.attrs["data-tab"] === "habits");
  tabBar.dispatch("click", makeEvent(habitsTab));
  assert.ok(document.byId.get("pane-habits").classList.contains("active"), "点击 tab 应激活对应面板");
  assert.ok(!document.byId.get("pane-overview").classList.contains("active"), "原面板应取消激活");

  // 2) data-action 委托（document 级 click）
  assert.equal(document.listenerCount("click"), 1, "document 应通过 addEventListener 绑定 data-action 委托");
  document.dispatch("click", makeEvent(findByAction(document, "seedDemo")));
  await waitFor(() => calls.some((c) => c.method === "POST" && c.url === "/api/v1/dashboard/seed-demo"), { label: "seed-demo 请求" });

  // 3) input 事件（搜索框）
  const profQ = document.byId.get("prof-q");
  assert.equal(profQ.listenerCount("input"), 1, "搜索框应通过 addEventListener 绑定 input");
  profQ.value = "demo";
  profQ.dispatch("input", makeEvent(profQ));
  assert.match(document.byId.get("prof-tb").innerHTML, /demo/, "input 事件应触发画像重渲染");

  // 4) keydown 事件（反向键盘 Enter 发送，强制 LXRL2 E2EE）
  const rkb = document.byId.get("rkb-input");
  assert.equal(rkb.listenerCount("keydown"), 1, "反向键盘应通过 addEventListener 绑定 keydown");
  assert.equal(document.byId.get("relay-e2ee"), undefined, "已移除明文/E2EE 开关：dashboard 始终强制加密");
  document.byId.get("relay-token").value = RELAY_TOKEN;
  rkb.value = "反向键盘内容";
  rkb.dispatch("keydown", makeEvent(rkb, { key: "Enter" }));
  await waitFor(() => calls.some((c) => c.method === "POST" && c.url === "/api/v1/relay/clipboard"), { label: "反向键盘发送请求" });
  const pushCall = calls.find((c) => c.method === "POST" && c.url === "/api/v1/relay/clipboard");
  assert.equal(pushCall.headers["X-Relay-Channel-Secret"], RELAY_SECRET, "通道密钥必须走请求头");
  assert.ok(!pushCall.url.includes(RELAY_SECRET), "通道密钥不得进入 URL");
  const pushBody = JSON.parse(pushCall.body);
  assert.ok(pushBody.ciphertext.startsWith("LXRL2:"), "Enter 应以 LXRL2 密文发送");
  assert.ok(!pushCall.body.includes("LXKB1:"), "请求体不得出现明文反向键盘载荷");
  assert.ok(!pushCall.body.includes("反向键盘内容"), "请求体不得出现明文内容");
  assert.match(pushBody.itemId, /^[0-9a-f]{32}$/);
  assert.equal(pushBody.senderDevice, "反向键盘");

  // 浏览器必须能解开自己发出的 LXRL2 密文（验证 HKDF/AAD 布局与 Worker/Python 互通）
  const worker = await importWorker();
  const tokenInfo = parseRelayToken(RELAY_TOKEN);
  const opened = await openRelayCiphertext(pushBody, tokenInfo);
  assert.equal(opened, "LXKB1:反向键盘内容");

  // Shift+Enter 不应发送
  const sentCount = () => calls.filter((c) => c.method === "POST" && c.url === "/api/v1/relay/clipboard").length;
  const before = sentCount();
  rkb.dispatch("keydown", makeEvent(rkb, { key: "Enter", shiftKey: true }));
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(sentCount(), before, "Shift+Enter 不应发送新的接力消息；既有请求的后台刷新不计入发送次数");
});

test("词包卡片按钮使用 addEventListener，不再使用 onclick 属性", async () => {
  const html = await renderDashboard();
  const storage = createStorage();
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "DELETE" && url.startsWith("/api/v1/community/packs/"),
      respond: () => stubResponse(200, { ok: true })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });

  await waitFor(() => document.byId.get("pk-cnt").textContent === "1", { label: "词包渲染" });
  const viewBtn = document.created.find((el) => el.textContent.includes("预览 TSV 词条"));
  const delBtn = document.created.find((el) => el.textContent === "删除");
  assert.ok(viewBtn && delBtn, "词包卡片应创建预览与删除按钮");

  for (const btn of [viewBtn, delBtn]) {
    assert.equal(btn.onclick, undefined, "按钮不得再使用 onclick 属性赋值");
    assert.equal(btn.listenerCount("click"), 1, "按钮应通过 addEventListener 绑定 click");
  }

  const pre = document.created.find((el) => el.tagName === "PRE");
  assert.ok(pre, "词包卡片应创建 TSV 预览元素");
  viewBtn.dispatch("click", makeEvent(viewBtn));
  assert.equal(pre.style.display, "block", "点击预览应展开 TSV");
  viewBtn.dispatch("click", makeEvent(viewBtn));
  assert.equal(pre.style.display, "none", "再次点击应收起 TSV");

  delBtn.dispatch("click", makeEvent(delBtn));
  await waitFor(() => calls.some((c) => c.method === "DELETE"), { label: "删除词包请求" });
  const delCall = calls.find((c) => c.method === "DELETE");
  assert.equal(delCall.url, "/api/v1/community/packs/pack_1");
});

// ================================================================ CSP nonce

function extractCspNonce(csp) {
  const m = csp.match(/'nonce-([A-Za-z0-9+/=_-]+)'/);
  assert.ok(m, `CSP 中应包含 nonce：${csp}`);
  return m[1];
}

// 取出某个 CSP 指令的取值（style-src 允许 unsafe-inline，script-src 不允许，必须分开判断）。
function cspDirective(csp, name) {
  const m = csp.match(new RegExp(`(?:^|;)\\s*${name}\\s+([^;]+)`));
  return m ? m[1].trim() : "";
}

function scriptNonceAttrs(html) {
  return [...html.matchAll(/<script([^>]*)>/g)].map((m) => {
    const n = m[1].match(/nonce="([^"]+)"/);
    return n ? n[1] : null;
  });
}

async function fetchHtml(worker, path) {
  const request = new Request(`https://lingxi.example.workers.dev${path}`, { method: "GET" });
  const resp = await worker.default.fetch(request, {});
  assert.equal(resp.status, 200, `${path} 应返回 200`);
  const csp = resp.headers.get("Content-Security-Policy") || "";
  const body = await resp.text();
  return { csp, body, headers: resp.headers };
}

test("CSP：script-src 使用 nonce、无 unsafe-inline，且与页面所有 script nonce 完全一致（看板与通行密钥页）", async () => {
  const worker = await importWorker();

  for (const path of ["/", "/dashboard", "/auth/apple-passkey?deviceID=ios-passkey"]) {
    const { csp, body, headers } = await fetchHtml(worker, path);

    const scriptSrc = cspDirective(csp, "script-src");
    assert.match(scriptSrc, /'self'/, `${path} 的 script-src 应包含 'self'`);
    assert.match(scriptSrc, /'nonce-[^']+'/, `${path} 的 script-src 必须使用 nonce`);
    assert.ok(!scriptSrc.includes("'unsafe-inline'"), `${path} 的 script-src 不得包含 unsafe-inline`);
    assert.ok(!scriptSrc.includes("'unsafe-eval'"), `${path} 的 script-src 不得包含 unsafe-eval`);
    // 内联样式仍然可用（style-src 允许 unsafe-inline），这是预期行为。
    assert.match(cspDirective(csp, "style-src"), /'unsafe-inline'/);

    const nonce = extractCspNonce(csp);
    const nonces = scriptNonceAttrs(body);
    assert.ok(nonces.length >= 1, `${path} 应包含内联脚本`);
    for (const script of body.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)) {
      new vm.Script(script[1], { filename: `${path}-inline.js` });
    }
    for (const attr of nonces) {
      assert.equal(attr, nonce, `${path} 的每个 <script> 都必须使用与 CSP 完全一致的 nonce`);
    }
    assert.equal(nonces.filter((n) => !n).length, 0, `${path} 不得存在缺少 nonce 的脚本`);

    // 其余安全响应头保持生效。
    assert.equal(headers.get("X-Frame-Options"), "DENY");
    assert.equal(headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal(headers.get("Referrer-Policy"), "no-referrer");
    assert.match(csp, /frame-ancestors 'none'/);
    assert.match(csp, /base-uri 'self'/);

    // 页面结构本身不得出现内联事件处理器（nonce 不授权这类处理器）。
    for (const handler of ["onclick", "oninput", "onkeydown", "onerror", "onload"]) {
      assert.ok(!new RegExp(`${handler}\\s*=`).test(body), `${path} 不得包含内联事件处理器 ${handler}=`);
    }
  }
});

test("CSP：每次请求生成不同 nonce，避免 nonce 被复用/缓存", async () => {
  const worker = await importWorker();
  const first = await fetchHtml(worker, "/");
  const second = await fetchHtml(worker, "/");
  assert.notEqual(extractCspNonce(first.csp), extractCspNonce(second.csp), "nonce 必须按请求重新生成");
  assert.notEqual(first.body, second.body);
});

test("Web 控制台退出登录：先 POST /api/v1/auth/logout 吊销服务端会话，再清理本地令牌与 UI（后端失败不阻断退出）", async () => {
  const html = await renderDashboard();
  const storage = createStorage({ seed: { lx_cf_token: "lxt.web-session" } });
  const routes = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/me"),
      respond: () => stubResponse(200, { user: { username: "web用户" }, syncRecords: [], devices: [] })
    },
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/auth/logout"),
      respond: () => stubResponse(200, { ok: true, revokedSessions: 1 })
    }
  ];
  const { document, calls } = await runDashboard({ html, storage, routes, promptImpl: () => null });
  await waitFor(() => document.byId.get("me-badge").textContent.includes("已登录"), { label: "登录态渲染" });

  document.dispatch("click", makeEvent(findByAction(document, "webLogout")));
  await waitFor(() => calls.some((c) => c.method === "POST" && c.url.startsWith("/api/v1/auth/logout")), { label: "logout 请求" });
  const logoutCall = calls.find((c) => c.method === "POST" && c.url.startsWith("/api/v1/auth/logout"));
  assert.equal(logoutCall.headers.Authorization, "Bearer lxt.web-session", "logout 必须携带当前 Bearer 令牌");
  assert.equal(document.byId.get("me-badge").textContent, "未登录");
  assert.ok(!storage.map.has("lx_cf_token"), "本地令牌必须被清除");

  // 后端 logout 失败（离线/旧后端）时仍必须完成本地退出
  const storage2 = createStorage({ seed: { lx_cf_token: "lxt.web-session-2" } });
  const routes2 = [
    OPEN_ROUTE,
    {
      match: (url, method) => method === "GET" && url.startsWith("/api/v1/me"),
      respond: () => stubResponse(200, { user: { username: "web用户" }, syncRecords: [], devices: [] })
    },
    {
      match: (url, method) => method === "POST" && url.startsWith("/api/v1/auth/logout"),
      respond: () => stubResponse(500, { error: { code: "INTERNAL_ERROR", message: "boom" } })
    }
  ];
  const run2 = await runDashboard({ html, storage: storage2, routes: routes2, promptImpl: () => null });
  await waitFor(() => run2.document.byId.get("me-badge").textContent.includes("已登录"), { label: "第二次登录态渲染" });
  run2.document.dispatch("click", makeEvent(findByAction(run2.document, "webLogout")));
  await waitFor(() => run2.calls.some((c) => c.method === "POST" && c.url.startsWith("/api/v1/auth/logout")), { label: "logout 请求（失败路径）" });
  assert.equal(run2.document.byId.get("me-badge").textContent, "未登录");
  assert.ok(!storage2.map.has("lx_cf_token"), "后端失败时本地令牌仍必须清除");
});

test("自托管 Server/dashboard.html：零内联事件、nonce 占位符、escHTML 防 XSS 与 Worker HTML no-store", async () => {
  const serverHtml = readFileSync(new URL("../Server/dashboard.html", import.meta.url), "utf8");
  assert.match(serverHtml, /<script\s+nonce="__CSP_NONCE__">/);
  for (const handler of ["onclick", "oninput", "onkeydown", "onerror", "onload"]) {
    assert.ok(!new RegExp(`\\b${handler}\\s*=`).test(serverHtml), `Server/dashboard.html 不得包含内联 ${handler}=`);
  }
  assert.ok(serverHtml.includes("escHTML(item.label)"), "renderSchemeAndAI 必须转义 item.label");
  assert.ok(serverHtml.includes("escHTML(item.val)"), "renderSchemeAndAI 必须转义 item.val");
  const scriptMatches = [...serverHtml.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/g)];
  assert.equal(scriptMatches.length, 1);
  assert.doesNotThrow(() => new vm.Script(scriptMatches[0][1]), "Server/dashboard.html 内联脚本必须可被编译");

  const worker = await importWorker();
  const res = await worker.default.fetch(new Request("https://lingxi.example/dashboard"), {
    DB: { prepare: () => ({ bind() { return this; }, first: async () => null, all: async () => ({ results: [] }), run: async () => ({}) }) },
    JWT_SECRET: "test-jwt-secret-1234567890"
  });
  assert.equal(res.headers.get("cache-control"), "no-store");
});
