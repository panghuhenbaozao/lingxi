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

手工部署：

```bash
cd CloudflareWorker

# 首次需要：npm i -D wrangler && npx wrangler login
# 如使用 pnpm/yarn，命令等价，确保 wrangler 版本支持 D1 migrations。

# 1) 应用 D1 迁移（仓库内 migrations/0001_initial_schema.sql、0002_relay_e2ee.sql、0003_auth_hardening.sql，幂等）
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
- **迁移 0003 为增量变更**（新建 `auth_codes`/`device_challenges` + `ALTER TABLE ... ADD COLUMN`），回滚 Worker 代码时无需回滚 schema；仍建议回滚前按 §5 导出/记录 Time Travel 书签。
- **Sign in with Apple** 必须配置 `APPLE_CLIENT_ID`（或 `LINGXI_APPLE_CLIENT_ID` 自托管），否则 Apple 登录 fail-closed 503；部署流水线会直接失败。

`probe_backend.py` 的通过条件：

- `/api/v1/health` 返回 200，字段只允许 `ok/status/service/version/commit`，不含 users/syncRecords/habitEvents 等计数；
- `/api/v1/dashboard/overview` 返回 503（未配置 ADMIN_TOKEN）或 401/403（已配置但未带令牌），**不能是 200**；
- 经 `lingxi-ime.pages.dev` 的响应必须带 `X-Lingxi-Pages-Proxy` 头（证明不是独立旧 Pages 部署）；
- 两个生产域名的版本一致；给出 `--expect-version` / `--expect-commit` 时严格匹配。

## 3. `lingxi-ime.pages.dev` 入口说明

- 仓库内唯一 Pages 源码是 `CloudflareWorker/pages/_worker.js`，它把 path/query/method/body/headers 转发到固定上游 `https://lingxi-cloud.1455952.workers.dev`。
- 该代理使用 `URL` 对象锚定上游 origin，**禁止**用 `new URL(path, UPSTREAM)` 拼装（`//host` 路径会被当作协议相对 URL，形成开放代理）；`Tests/test_pages_proxy.mjs` 覆盖该回归。
- Pages 项目 `lingxi-ime` 的 production 分支是 `main`；部署到其他分支只生成 preview URL，不会切换生产。
- Pages 不需要单独配置 `JWT_SECRET`/`ADMIN_TOKEN`：请求由 Worker 处理并校验。若历史 Pages 曾独立签发会话，切换到代理后旧会话可能需要重新登录一次。
- 若以后不再需要 Pages 入口，可把 App 默认地址切到 `workers.dev` 并移除 Pages 部署；在此之前必须保持两入口同步。

## 4. 部署后冒烟（只读，不写数据）

```bash
python Tools/probe_backend.py --expect-version 5.3.0 --expect-commit "$(git rev-parse --short=12 HEAD)"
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

## 5. 回滚

- Worker：Cloudflare Dashboard → Workers → lingxi-cloud → Deployments → 选择上一版回滚。
- Pages：Cloudflare Dashboard → Workers & Pages → lingxi-ime → Deployments → 选择上一版重新部署；**注意回滚 Pages 会让默认入口回到旧代码**，除非明确要恢复旧行为，否则应保持代理指向已修复 Worker。
- D1：迁移目前有 `0001`、`0002`、`0003`（0002 删除旧明文 relay 表，0003 为认证加固增量表/列）；回滚前先导出：
  `npx wrangler d1 export lingxi-cloud-db --remote --output backup.sql`。
- 不要在未备份时执行破坏性 SQL。

## 6. 令牌与密钥卫生

- `ADMIN_TOKEN` 与 `JWT_SECRET` 只通过 `wrangler secret put` 设置；不要写进 `wrangler.jsonc`、README 或提交历史。
- `JWT_SECRET` 至少 16 位（建议 32+ 字节随机十六进制/Base64）；切勿与 `ADMIN_TOKEN` 复用。
- 若曾把令牌或密钥贴到聊天/日志，立即轮换。
- `LINGXI_JWT_SECRET`（自托管）与 `ADMIN_TOKEN` 不应复用。
- Worker 控制台管理员令牌只保留在当前页面内存，刷新后需要重新输入；旧版 `lx_admin_token` 应在启动时删除，不读取或复用。
- Cloudflare Access 使用 `ACCESS_TEAM_DOMAIN` 与 `ACCESS_AUD` 配对配置。两者都未配置时不启用此附加层；部分配置或畸形团队域名必须拒绝，不能静默降级为只校验管理员令牌。启用后必须同时通过 Access JWT 和 `ADMIN_TOKEN`。
- 本地回归命令：`node --test Tests/*.mjs`（仓库根目录）。它不需要真实服务密钥，不代替 staging/production 的实际鉴权验收。
