# 后端部署与线上核验（Cloudflare Worker + D1）

> 生产后端由两个**同源入口**组成：
> - 主入口 `https://lingxi-cloud.1455952.workers.dev` —— Cloudflare Worker `lingxi-cloud`（唯一后端实现 `CloudflareWorker/src/worker.js`）。
> - 默认入口 `https://lingxi-ime.pages.dev` —— Cloudflare Pages 项目 `lingxi-ime` 的 `_worker.js` 反向代理（源码 `CloudflareWorker/pages/_worker.js`），把请求转发到上面的 Worker。
>
> iOS App 默认使用 `lingxi-ime.pages.dev`（中国大陆 Anycast 可达），`workers.dev` 为备用。**必须同时部署 Worker 和 Pages 代理，否则两条入口会漂移** —— 2026-12-19 P0-1 事故的根因就是只更新了 Worker、Pages 仍保留独立的旧 5.1.4 部署。
>
> `build-ipa.yml` 构建 iOS，`deploy-worker.yml` 独立负责后端测试与发布；**源代码修好不等于线上修好**。

## 1. 2026-12-19 事故与止血记录（历史）

事故：线上两个入口均运行 5.1.4，`/api/v1/health` 泄露 8 个私有计数，`/api/v1/dashboard/overview` 匿名返回 HTTP 200；源码中的 5.2.0 fail-closed 修复尚未部署，且 `lingxi-ime.pages.dev` 是独立 Pages 部署而非 Worker 代理。

已执行的止血：

- 导出生产 D1 到 `d1-backup-2026-12-19/predeploy.sql`，应用幂等迁移 `0001_initial_schema.sql`；
- 上传 Worker version `15ab73e8-73fe-46cc-854d-aa6f5f963650`（5.2.0，commit `f8e495a459c9`，保留 `JWT_SECRET`、新增高熵 `ADMIN_TOKEN`）并推广到 100%；
- 部署 `CloudflareWorker/pages/_worker.js` 代理到 `lingxi-ime.pages.dev`（Pages production deployment `ab266021`）；
- 删除旧独立 Pages 部署 `bfb0c0be`，确认旧部署 URL 返回 404；
- `Tools/probe_backend.py --expect-version 5.2.0 --expect-commit f8e495a459c9` 双入口 PASS。

**待办（需人工决策）**：暴露窗口期间 `dashboard/overview` 与 health 计数曾被匿名访问，建议检查 Cloudflare 访问日志/分析，并安排 `JWT_SECRET` 轮换窗口（会导致现有用户重新登录一次）。

## 2. 部署步骤

CI 推荐走 `.github/workflows/deploy-worker.yml`（staging 冒烟 → 生产人工批准 → 迁移 → versions upload → versions deploy → 部署 Pages 代理 → probe 验收 → 失败自动回滚）。

### 2.1 CI 触发与 PR 守卫（P2-2）

- `deploy-worker.yml` 在 `pull_request`（仅后端相关路径）时**只运行 `test` job**（Node 单元测试、本地 wrangler 契约/端到端、probe 本地验收）；`deploy-staging` / `deploy-production` 带 job 级 `if: github.event_name == 'workflow_dispatch' || (github.event_name == 'push' && github.ref == 'refs/heads/main')`，PR 上永不部署。`workflow_dispatch` 仍可手动部署。
- `.github/workflows/pr-checks.yml`（`PR Checks`）在任意 `pull_request` 上运行 Linux 可复现检查，不需要 Xcode/macOS：`node --test Tests/*.mjs`、`python -m unittest discover -s Tests -p "test_*.py"`、`python -X utf8 -B Tools/ci_guardrails.py`、`python Server/lingxi_server.py --self-test`，以及 `.github/workflows/*.yml` YAML 与仓库 JSON 语法校验。建议在 GitHub 分支保护中把 `PR checks (no Xcode)` 设为 required status check。
- `build-ipa.yml` 仍只在 `push`（main/master/feat）与 `workflow_dispatch` 上运行（macOS runner、无部署步骤，未加 `pull_request` 触发以免 PR 排队 macOS 构建）。

### 2.2 发布证据（P1-12）与 `Tools/check_release_evidence.py`

- `probe_backend.py --contract --report-json <path>`：在原有 health/overview/Pages 代理校验之外，追加**只读、不改状态**的认证加固契约探测（每个 base URL 每次尝试各 1 次请求，远低于限流阈值）：
  - `POST /api/v1/auth/apple-device` 空 body → 400/401；
  - `POST /api/v1/auth/passkey/challenge` 非法 mode/state → 400；
  - `POST /api/v1/auth/passkey/exchange` 伪造 code → 401；
  - `GET /api/v1/b2b/aggregate-profiles` 无 `X-Service-Key` → 401；
  - `GET /api/v1/sync/pull` 无鉴权 → 401。
  这些契约检查通过 `--contract` 显式开启（默认关闭，保持既有调用与退出语义不变）。JSON 报告包含 `commit`（`--expect-commit` 前 12 位）、`expect_version`、`passed`、`issues` 与逐项 `checks`（`base/method/path/status/expected/ok/detail`），**不包含任何 token / admin token / 密码**。
- `deploy-worker.yml` 的 staging/生产 probe 均带 `--contract` 与 `--report-json`，生产显式探测两个入口（`https://lingxi-ime.pages.dev` 与 `https://lingxi-cloud.1455952.workers.dev`），随后用 `check_release_evidence.py --no-ipa --no-xcresult` 校验 `--commit "$GITHUB_SHA"` 绑定；staging/生产探测报告与部署日志（`versions-upload`/`versions-deploy`/`pages-deploy`/`probe`/`rollback`）通过 `actions/upload-artifact@v4`（`if: always()`）上传为 `worker-staging-probe-report` / `worker-production-release-evidence`，test job 上传 `worker-local-probe-report`。日志仅来自 wrangler/probe 输出，密钥只经 `--secrets-file` 传入，不进入 artifact。
- `build-ipa.yml` 记录 `verify_ipa.py` 的 JSON 输出到 `release-evidence/verify_ipa.json`，写出 `release-evidence.json`（`commit`=`GITHUB_SHA`、`verify_ipa`、`ipa_filename`、`ipa_sha256`、`xcresult`），用 `check_release_evidence.py --no-probe` 校验，并把 `verify_ipa.json` / `release-evidence.json` / `release-evidence-check.json` 随 `Lingxi-build-diagnostics`（含 `test.log`/`release.log`/`LingxiTests.xcresult`，`if: always()`）与 `Lingxi-unsigned-ipa` artifact 上传。
- `Tools/check_release_evidence.py --dir <evidence-dir> --commit <sha>`（纯本地、无外部服务）：要求存在通过且绑定该 commit 的 probe 报告（`--contract`、双入口、health/admin_overview/Pages 代理/5 项契约检查全部 ok）、`verify_ipa` JSON（`status=ok`、bundle id 匹配、离线资源存在）、`.ipa.sha256`（若 IPA 存在则重算比对）、非空 `*.xcresult`，以及带 `commit` 的 `release-evidence.json`（或带 `commit` 的 `verify_ipa.json`）把 IPA/xcresult 证据绑定到同一 commit。可用 `--no-probe` / `--no-ipa` / `--no-xcresult` 按需裁剪，`--report-json` 输出结构化结果。

手工部署：

```bash
cd CloudflareWorker

# 首次需要：npm i -D wrangler && npx wrangler login
# 如使用 pnpm/yarn，命令等价，确保 wrangler 版本支持 D1 migrations。

# 1) 应用 D1 迁移（仓库内 migrations/0001_initial_schema.sql、0002_relay_e2ee.sql、0003_auth_hardening.sql、0004_sync_and_rate_limits.sql、0006_idempotency_and_event_ids.sql，幂等；0002 已改为仅新增 v2 表，不再在部署前删除旧表）
npx wrangler d1 migrations apply lingxi-cloud-db --remote

# 2) 设置服务端必需密钥/变量（只在 Cloudflare 保存，不写入仓库）
#    - ADMIN_TOKEN：管理看板鉴权令牌（缺失时管理接口 503 fail-closed）
#    - JWT_SECRET：至少 16 位随机高熵字符串（5.2.0 已移除硬编码默认密钥，缺失或 <16 位时所有登录/鉴权接口返回 503 SERVER_SECRET_NOT_CONFIGURED）
#    - APPLE_CLIENT_ID：Apple Sign in with Apple 受众（如 com.lingxi.ime，可逗号分隔多个）。5.3.0 起为必填：
#      缺失时部署流水线拒绝部署，运行时 `/api/v1/auth/apple` 返回 503 APPLE_CLIENT_ID_NOT_CONFIGURED（不再跳过 aud 校验）
npx wrangler secret put ADMIN_TOKEN
npx wrangler secret put JWT_SECRET
npx wrangler secret put APPLE_CLIENT_ID
# 若通过 GitHub Actions 发布：配置 Secrets `APPLE_CLIENT_ID_PROD` 与 staging Environment Variable `APPLE_CLIENT_ID`
# 可选：`CORS_ORIGIN`（逗号分隔的允许来源白名单）。未配置时保持原 `Access-Control-Allow-Origin: *`；
#      配置后仅对白名单 Origin 回显该来源并设置 `Vary: Origin`，其他 Origin 不再获得 CORS 许可。
# 可选：`LINGXI_L3_SIGNING_SECRET`（或 `L3_SIGNING_SECRET`）：未配置时 L3 签名以 `X-API-Key` 或 `Bearer lx_live_…` 为密钥；
#      配置后优先用于校验 `X-Lingxi-Timestamp/Nonce/Signature`（5 分钟窗 + nonce 防重放）。

# 3) 部署 Worker
npx wrangler versions upload --env="" --var "GIT_SHA:$(git rev-parse --short=12 HEAD)" \
  --secrets-file /path/to/secrets.json
npx wrangler versions deploy --env="" <version-id>@100% --yes
# 或简单场景：npx wrangler deploy

# 4) 部署 Pages 入口代理（必须，且每次 Worker 发布后都要同步）
npx wrangler pages deploy pages \
  --project-name lingxi-ime \
  --branch main \
  --commit-hash "$(git rev-parse HEAD)" \
  --commit-message "deploy Pages proxy $(git rev-parse --short=12 HEAD)"

# 5) 只读核验（两个入口 + commit）
cd ..
python Tools/probe_backend.py \
  --expect-version 5.3.0 \
  --expect-commit "$(git rev-parse --short=12 HEAD)"
# 可选：验证 ADMIN_TOKEN 已正确部署并轮换
python Tools/probe_backend.py --admin-token-file ~/.lingxi-secrets/admin-token.txt
```

### 5.3.0 认证加固的部署兼容性（务必阅读）

- **客户端需同步升级**：5.3.0 起通行密钥回调只携带 `code` + `state`，旧版 App 仍按 `payload` 解析会登录失败；Face ID 硬件密钥登录改为一次性挑战签名，旧版 App 直接提交 `hardwareID|timestamp` 会被 401 `INVALID_CHALLENGE` 拒绝。这是封堵回调伪造/重放的必要破坏性变更，请先发布 5.3.0 App 再切后端，或接受旧版客户端暂时无法使用这两种登录方式（邮箱/密码登录与已登录会话不受影响）。
- **访问令牌**：新令牌带 `sid`；旧版无 `sid` 的访问令牌会立即 401，但旧版 App 的自动刷新会调用 `/api/v1/auth/refresh` 换取带 `sid` 的新令牌，通常无需手动重新登录（刷新令牌已吊销/过期的用户需要重新登录）。
- **迁移 0003/0004 为增量变更**（认证加固表/列、lamport 索引与限流窗口），回滚 Worker 代码时无需回滚 schema；仍建议回滚前按 §5 导出/记录 Time Travel 书签。
- **破坏性迁移 0005 只在部署后执行**：旧明文 `clipboard_relays` 表的删除位于 `migrations_post_deploy/0005_drop_legacy_relay.sql`，由 `deploy-worker.yml` 在新 Worker 通过验收探测后执行；部署前不要手工运行它，否则滚动窗口/回滚期间旧 Worker 会查询已删除的表。
- **Sign in with Apple** 必须配置 `APPLE_CLIENT_ID`（或 `LINGXI_APPLE_CLIENT_ID` 自托管），否则 Apple 登录 fail-closed 503；部署流水线会直接失败。

### 5.3.0 幂等键、事件去重与 L3 传输签名（P1-5 / P1-10）

- **`Idempotency-Key`**：6 个已鉴权变更 POST 路由（`analytics/typing-events`、`analytics/api-usage`、`analytics/lexicon-habits`、`compliance/consent`、`auth/api-key/rotate`、`auth/password/change`）可选携带，格式 `^[A-Za-z0-9_-]{16,64}$`。同一用户 + 同 key + 同 endpoint + 同请求体 SHA-256 → 直接回放已存状态码/响应体且不重复执行副作用；同 key 不同 endpoint 或请求体 → `409 IDEMPOTENCY_CONFLICT`；格式非法 → `400 BAD_REQUEST`。只持久化 2xx 响应（4xx/429 不占用 key），24 小时后由 `scheduled()` 与请求路径机会式清理。存储表 `idempotency_keys` 由迁移 `0006_idempotency_and_event_ids.sql` 创建（`ensureIdempotencyTable` 仅作为测试桩兜底）。
- **事件去重**：`typing-events` 与 `api-usage` 接受可选 `eventID`（`^[A-Za-z0-9._:-]{1,64}$`）；数据库以 `UNIQUE(user_id, event_id) WHERE event_id IS NOT NULL` 部分唯一索引 + `INSERT OR IGNORE` 去重，客户端重试同一 pending 事件不会重复计数。整批先校验再写入，非法 `eventID` 返回 400 且不产生部分写入。客户端时间戳被钳制在 `[now-7d, now]`。
- **L3 传输签名（可选）**：仅当请求带有任一 `X-Lingxi-Timestamp` / `X-Lingxi-Nonce` / `X-Lingxi-Signature` 头时启用；三个头缺一、无签名密钥、超出 ±300s、nonce 重放或 HMAC 不匹配一律 `401 INVALID_SIGNATURE_OR_REPLAY`。签名格式 `hex(HMAC-SHA256(key, rawBody + "|" + ts + "|" + nonce))`；密钥优先 `X-API-Key` 或 `Bearer lx_live_…`，否则 `LINGXI_L3_SIGNING_SECRET`/`L3_SIGNING_SECRET`；不再回退 `JWT_SECRET`。Worker 端 nonce 缓存在 isolate 内存（多 isolate 下仍建议叠加 API Key 鉴权与限流），Python 参考端同语义。
- **演示数据**：`POST /api/v1/dashboard/seed-demo` 仅管理员令牌可调用；每次生成随机一次性密码并在响应 `demoPassword` 返回（不再使用固定 `lingxi2026`），重复调用会重置演示账号密码为新的随机值。

`probe_backend.py` 的通过条件：

- `/api/v1/health` 返回 200，字段只允许 `ok/status/service/version/commit`，不含 users/syncRecords/habitEvents 等计数；
- `/api/v1/dashboard/overview` 返回 503（未配置 ADMIN_TOKEN）或 401/403（已配置但未带令牌），**不能是 200**；
- 经 `lingxi-ime.pages.dev` 的响应必须带 `X-Lingxi-Pages-Proxy` 头（证明不是独立旧 Pages 部署）；
- 两个生产域名的版本一致；给出 `--expect-version` / `--expect-commit` 时严格匹配；
- 带 `--contract` 时，上述 5 项认证加固只读契约检查必须全部返回预期状态码（`--report-json` 报告可用于 `check_release_evidence.py` 核验）。

## 3. `lingxi-ime.pages.dev` 入口说明

- 仓库内唯一 Pages 源码是 `CloudflareWorker/pages/_worker.js`，它把 path/query/method/body/headers 转发到固定上游 `https://lingxi-cloud.1455952.workers.dev`。
- 该代理使用 `URL` 对象锚定上游 origin，**禁止**用 `new URL(path, UPSTREAM)` 拼装（`//host` 路径会被当作协议相对 URL，形成开放代理）；`Tests/test_pages_proxy.mjs` 覆盖该回归。
- Pages 项目 `lingxi-ime` 的 production 分支是 `main`；部署到其他分支只生成 preview URL，不会切换生产。
- Pages 不需要单独配置 `JWT_SECRET`/`ADMIN_TOKEN`：请求由 Worker 处理并校验。若历史 Pages 曾独立签发会话，切换到代理后旧会话可能需要重新登录一次。
- 若以后不再需要 Pages 入口，可把 App 默认地址切到 `workers.dev` 并移除 Pages 部署；在此之前必须保持两入口同步。

## 4. 部署后冒烟（只读，不写数据）

```bash
python Tools/probe_backend.py --contract \
  --expect-version 5.3.0 \
  --expect-commit "$(git rev-parse --short=12 HEAD)" \
  --report-json release-evidence-production/probe-report-production.json
python Tools/check_release_evidence.py \
  --dir release-evidence-production \
  --commit "$(git rev-parse HEAD)" \
  --no-ipa --no-xcresult
curl -s -H 'User-Agent: lingxi-probe/1.0' https://lingxi-ime.pages.dev/api/v1/health
curl -s -o /dev/null -w '%{http_code}\n' -H 'User-Agent: lingxi-probe/1.0' https://lingxi-ime.pages.dev/api/v1/dashboard/overview
curl -s -o /dev/null -w '%{http_code}\n' -H 'User-Agent: lingxi-probe/1.0' https://lingxi-cloud.1455952.workers.dev/api/v1/dashboard/overview
```

如需验证 relay（会产生一条 10 分钟过期的测试数据，可接受再用）：

```bash
curl -s -X POST https://lingxi-cloud.1455952.workers.dev/api/v1/relay/clipboard \
  -H 'Content-Type: application/json' \
  -d '{"pairCode":"123456","contentText":"deploy smoke 123456","senderDevice":"probe"}'
```

### 4.1 发布运维加固（P1-11）：迁移守卫与 D1 Time Travel 书签证据

- **预部署迁移破坏性语句守卫**：`deploy-worker.yml` 的 staging 与生产 job 在 `wrangler d1 migrations apply` 之前运行守卫步骤，扫描 `CloudflareWorker/migrations/*.sql`（忽略 SQL 注释与字符串字面量）中的 `DROP TABLE`、`DROP COLUMN`、`RENAME TO`、`DELETE FROM`、`ALTER TABLE ... DROP`；命中即令该 job 失败。破坏性变更（如 `migrations_post_deploy/0005_drop_legacy_relay.sql`）只能放在 `migrations_post_deploy/`，由部署后步骤在新 Worker 通过验收探测后执行。
- **D1 Time Travel 书签 artifact（仅元数据）**：迁移前执行 `npx wrangler d1 time-travel info <db> --json`，把书签 JSON 写入 `release-evidence-production/d1-time-travel-bookmark.json`（staging 为 `release-evidence-staging/d1-time-travel-bookmark.json`）并随对应 artifact 上传；若 `--json` 不受支持或输出不是非空 JSON，则回退为 `tee` 纯文本写入同一文件。生产为严格模式（命令失败或输出为空即中止部署）；staging 为 best-effort（失败仅告警，不写占位文件）。仍**禁止**在 runner 上导出/上传 D1 原始数据（不运行 `wrangler d1 export`），artifact 只含书签元数据。
- **`check_release_evidence.py --require-d1-bookmark`**：生产探测证据校验带该参数，要求书签文件存在、非空、为有效 JSON 或文本，且不含原始导出/用户数据（拒绝 `INSERT INTO`/`CREATE TABLE`/SQL dump 标记、`content_text`/`password_hash`/`email`/`user_id` 等用户数据键、`status=unavailable` 占位、以及超过 512 KiB 的文件）。未带该参数时若目录中存在 `d1-time-travel-bookmark.json` 或 `d1-recovery.json` 仍会做同样校验，但缺失不报错（保持 `build-ipa.yml` 等既有调用兼容）。
- **失败自动回滚**：`rollback.log` 与 GitHub step summary 会记录 `apply_migrations` / `post_deploy_migration` 的 outcome 以及书签文件内容；仅当预部署迁移已运行且部署后破坏性迁移（0005）已执行时，才在日志/summary 中输出人工 `wrangler d1 time-travel restore <db> --bookmark "<bookmark>"` 命令指引。CI **不会自动执行** Time Travel restore（整库回退会丢弃书签之后的新写入）。

## 5. 回滚

- Worker：Cloudflare Dashboard → Workers → lingxi-cloud → Deployments → 选择上一版回滚。
- Pages：Cloudflare Dashboard → Workers & Pages → lingxi-ime → Deployments → 选择上一版重新部署；**注意回滚 Pages 会让默认入口回到旧代码**，除非明确要恢复旧行为，否则应保持代理指向已修复 Worker。
- D1：迁移目前有 `0001`、`0002`、`0003`、`0004`（均为部署前增量迁移；旧明文 relay 表删除为部署后 `migrations_post_deploy/0005_drop_legacy_relay.sql`）；回滚前先导出：
  `npx wrangler d1 export lingxi-cloud-db --remote --output backup.sql`。
- D1 Time Travel（P1-11）：CI 在迁移前把书签元数据保存为 `release-evidence-production/d1-time-travel-bookmark.json`（staging 为 `release-evidence-staging/d1-time-travel-bookmark.json`），随 `worker-production-release-evidence` / `worker-staging-probe-report` artifact 保留 30 天；失败自动回滚时 `rollback.log` 与 step summary 会打印书签及 `npx wrangler d1 time-travel restore <db> --bookmark "<bookmark>"` 人工指引（仅当预部署迁移已运行且部署后破坏性迁移 0005 已执行时；CI 不自动执行）。手工查看当前书签：`npx wrangler d1 time-travel info lingxi-cloud-db`。前向增量迁移（0002–0004）通常只需回滚 Worker 代码，不需要 restore。
- 不要在未备份时执行破坏性 SQL。

## 6. 令牌与密钥卫生

- `ADMIN_TOKEN` 与 `JWT_SECRET` 只通过 `wrangler secret put` 设置；不要写进 `wrangler.jsonc`、README 或提交历史。
- `JWT_SECRET` 至少 16 位（建议 32+ 字节随机十六进制/Base64）；切勿与 `ADMIN_TOKEN` 复用。
- 若曾把令牌或密钥贴到聊天/日志，立即轮换。
- `LINGXI_JWT_SECRET`（自托管）与 `ADMIN_TOKEN` 不应复用。
- Worker 控制台管理员令牌只保留在当前页面内存，刷新后需要重新输入；旧版 `lx_admin_token` 应在启动时删除，不读取或复用。
- Cloudflare Access 使用 `ACCESS_TEAM_DOMAIN` 与 `ACCESS_AUD` 配对配置。两者都未配置时不启用此附加层；部分配置或畸形团队域名必须拒绝，不能静默降级为只校验管理员令牌。启用后必须同时通过 Access JWT 和 `ADMIN_TOKEN`。
- 本地回归命令：`node --test Tests/*.mjs`（仓库根目录）。它不需要真实服务密钥，不代替 staging/production 的实际鉴权验收。
