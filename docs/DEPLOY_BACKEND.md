# 后端部署与线上核验（Cloudflare Worker + D1）

> 生产唯一后端是 Cloudflare Worker + D1（见 `docs/LINGXI_3.0_DEVELOPMENT_REPORT.md` §4.9）。CI 只构建 iOS，不部署后端；**源代码修好不等于线上修好**。

## 1. 2026-12-05 线上核验（部署前）

```
https://lingxi-ime.pages.dev          health 5.1.4，admin overview HTTP 200（未鉴权）
https://lingxi-cloud.1455952.workers.dev  health 5.1.4，admin overview HTTP 200（未鉴权）
```

源码 `CloudflareWorker/src/worker.js` 已是 `VERSION = "5.2.0"`，health 只返回
`{ok,status,service,version}`，管理接口 fail-closed（未配置 `ADMIN_TOKEN` 时 503）。
线上仍是 5.1.4 且管理看板匿名可读，**属于发布阻断项**。

## 2. 部署步骤

```bash
cd CloudflareWorker

# 首次需要：npm i -D wrangler && npx wrangler login
# 如使用 pnpm/yarn，命令等价，确保 wrangler 版本支持 D1 migrations。

# 1) 应用 D1 迁移（仓库内 migrations/0001_initial_schema.sql）
npx wrangler d1 migrations apply lingxi-cloud-db --remote

# 2) 设置服务端必需密钥（只在 Cloudflare 保存，不写入仓库）
#    - ADMIN_TOKEN：管理看板鉴权令牌（缺失时管理接口 503 fail-closed）
#    - JWT_SECRET：至少 16 位随机高熵字符串（5.2.0 已移除硬编码默认密钥，缺失或 <16 位时所有登录/鉴权接口返回 503 SERVER_SECRET_NOT_CONFIGURED）
npx wrangler secret put ADMIN_TOKEN
npx wrangler secret put JWT_SECRET

# 3) 部署 Worker
npx wrangler deploy

# 4) 只读核验
cd ..
python Tools/probe_backend.py
```

`probe_backend.py` 的通过条件：

- `/api/v1/health` 返回 200，且**不含** users/syncRecords/habitEvents 等计数；
- `/api/v1/dashboard/overview` 返回 503（未配置 ADMIN_TOKEN）或 401（已配置但未带令牌），**不能是 200**；
- 两个生产域名的版本一致。

## 3. `lingxi-ime.pages.dev` 的特殊说明

App 默认地址是 `https://lingxi-ime.pages.dev`（`Shared/Services/CloudBackendConfig.swift`），
备用地址是 `https://lingxi-cloud.1455952.workers.dev`。仓库内没有 Pages 项目的构建配置，
因此需要确认 Pages 域名是：

1. 直接反代/路由到同一个 Worker；或
2. 独立的 Pages 项目（Pages Functions / `_worker.js`），需要单独部署同一份 `worker.js`。

若无法确认，优先方案是**把 App 默认地址切到 workers.dev 并部署 Worker**，Pages 仅作备用；
或把 Pages 项目改为反代到 Worker。否则只部署 Worker 时，绝大多数用户仍会打到旧代码。

## 4. 部署后冒烟（只读，不写数据）

```bash
python Tools/probe_backend.py
curl -s https://lingxi-cloud.1455952.workers.dev/api/v1/health
curl -s -o /dev/null -w '%{http_code}\n' https://lingxi-cloud.1455952.workers.dev/api/v1/dashboard/overview
```

如需验证 relay（会产生一条 10 分钟过期的测试数据，可接受再用）：

```bash
curl -s -X POST https://lingxi-cloud.1455952.workers.dev/api/v1/relay/clipboard \
  -H 'Content-Type: application/json' \
  -d '{"pairCode":"123456","contentText":"deploy smoke 123456","senderDevice":"probe"}'
```

## 5. 回滚

- Worker：Cloudflare Dashboard → Workers → lingxi-cloud → Deployments → 选择上一版回滚。
- D1：迁移目前只有 `0001`，回滚前先导出：
  `npx wrangler d1 export lingxi-cloud-db --remote --output backup.sql`。
- 不要在未备份时执行破坏性 SQL。

## 6. 令牌与密钥卫生

- `ADMIN_TOKEN` 与 `JWT_SECRET` 只通过 `wrangler secret put` 设置；不要写进 `wrangler.jsonc`、README 或提交历史。
- `JWT_SECRET` 至少 16 位（建议 32+ 字节随机十六进制/Base64）；切勿与 `ADMIN_TOKEN` 复用。
- 若曾把令牌或密钥贴到聊天/日志，立即轮换。
- `LINGXI_JWT_SECRET`（自托管）与 `ADMIN_TOKEN` 不应复用。
