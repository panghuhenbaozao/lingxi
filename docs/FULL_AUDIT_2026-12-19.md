# Lingxi 全量审计报告（2026-12-19）

> 审计方式：只读源码/文档审计 + 独立反证复核 + 本机只读验证命令。
> 审计未修改任何源码；工作区保持审计开始前的状态。

## 1. 审计范围与方法

9 条独立审计线，覆盖：

1. 安全与威胁模型
2. 隐私与数据生命周期
3. 输入体验与真实可用性
4. 架构边界与可维护性
5. 并发、生命周期与故障恢复
6. 键盘热路径性能与资源消耗
7. Cloudflare/Python 后端与运维
8. 测试、CI、发布与设备验收
9. 产品一致性、文档、无障碍与许可证

流程：

- 每条审计线只读检查实际源码、测试、CI 和文档，区分缺陷、风险与缺失证据；
- 每条发现由独立智能体逐条尝试反驳（confirmed / plausible / refuted / unverified）；
- 7 条审计线首次通过。安全与输入体验线因上下文过长/临时 503 失败，被拆成 7 个有读取上限的微审计任务重试，全部成功并完成反证复核；
- 最后做完整性批评，汇总为按严重度排序的优先级。

## 2. 本次独立执行的验证命令

| 检查 | 结果 |
|---|---|
| `python Tools/verify_swift_integrity.py` | PASS：271 个 Swift 文件、3 个 Xcode target、0 冲突、0 未解析成员 |
| `python Tools/ci_guardrails.py` | PASS：0 warning |
| `node --test Tests/*.mjs` | 42/42 通过 |
| `python -m unittest discover -s Tests -p "test_*.py"` | 148 项通过，3 项跳过 |
| `python Tools/engine_prototype.py` | 核心 92/92，WowType regress 66/66 |
| `python Tools/probe_backend.py`（只读 GET，2 次重试） | **FAIL：两个生产入口均暴露**，见 P0-1 |

> 以上为 2026-12-19 审计当时数据。2026-12-20 修复后复测：Swift 静态完整性 295 文件/3 target、guardrails 0 warning、Python 274 项（271 通过、3 跳过）、Node 75/75 通过；仍未运行 Xcode/XCTest/真机/wrangler 远端。

未执行：Xcode/xcodebuild/XCTest、模拟器/真机、签名 IPA 安装、Wrangler/Miniflare 并发集成、真机网络抓包与故障注入。

## 3. 执行摘要

产品基础工程能力不弱：隐私门控集中、本地持久化与同步有多层保护、候选引擎有异步管线与缓存、后端源码已有安全修复方向、测试体系覆盖面较广。

但当前不具备“无条件发布”或“世界第一安全”的条件。最优先的是：

1. **生产暴露已经实证**：两个生产入口运行旧版 `5.1.4`，`health` 泄露私有计数，`dashboard/overview` 匿名返回 HTTP 200；
2. **同步零知识承诺不成立**：Apple/Passkey 等路径缺乏客户端主密钥时，可由服务端可见材料推导 LXE1 密钥；
3. **relay 默认明文且读取仅凭 6 位码**；
4. **AI 隐私护盾只覆盖聊天 turns**：系统提示合并上下文、图像像素、原始音频、语音 fallback 均未同等保护；
5. **认证回调与会话吊销存在可利用窗口**：自定义 scheme 注入完整会话、access token 不随登出/改密失效、硬件签名可重放。

P0 共 7 项、P1 共 12 项、P2 共 5 项、P3 共 1 项。另有输入法相关的隐私绕过和 IDE 体验问题并入对应优先级。

## 4. P0 — 发布阻断项

### P0-1 生产安全版本与两个入口的实际状态（已处理，2026-12-19）

> **处理状态**：已止血、收尾并验证双入口 fail-closed（2026-12-19）。
> - 生产 Worker `lingxi-cloud` 已切到 version `15ab73e8-73fe-46cc-854d-aa6f5f963650`（5.2.0，commit `f8e495a459c9`），保留 `JWT_SECRET` 并新增高熵 `ADMIN_TOKEN`。
> - `lingxi-ime.pages.dev` 已由 Pages 项目 `lingxi-ime` 的 `_worker.js` 反向代理到该 Worker；代理源码已纳入仓库 `CloudflareWorker/pages/_worker.js`，修复了临时代理 `new URL(path, UPSTREAM)` 的 `//host` 路径混淆开放代理问题，并输出 `X-Lingxi-Pages-Proxy: v1` 供探测识别。
> - 旧 Pages 部署（含旧 5.1.4 `bfb0c0be` 与临时代理 `ab266021`/preview）已全部删除，只保留 production deployment `c95bc8ca`；旧部署 URL 返回 404。
> - D1 已先导出备份 `d1-backup-2026-12-19/predeploy.sql`，并应用幂等迁移 `0001`（补齐 `idx_sync_pull_seq` 与 `schema_migrations`）。
> - `Tools/probe_backend.py` 新增健康字段白名单、Pages 代理标记校验、`--admin-token-file`；`Tests/test_probe_backend.py` 与 `Tests/test_pages_proxy.mjs` 覆盖回归；`.github/workflows/deploy-worker.yml` 已把 Pages 代理部署与版本/commit/代理标记探测纳入生产流程。
> - 最终探测：`python Tools/probe_backend.py --expect-version 5.2.0 --expect-commit f8e495a459c9 --admin-token-file <secret>` 双入口 PASS；匿名/错误令牌 overview 401，合法管理员令牌 200。

- **状态**：由原审计的“证据缺口”升级为**当前已确认暴露**。
- **原始实测（2026-12-19 修复前）**：`Tools/probe_backend.py` 对 `https://lingxi-ime.pages.dev` 与 `https://lingxi-cloud.1455952.workers.dev` 均返回：
  - `health: HTTP 200 version=5.1.4 commit=-`
  - `admin overview: HTTP 200`
  - health 泄露：`activeDevices, aiApiLogs, b2bBillableUnits, b2bClients, habitEvents, optedInUsers, syncRecords, users`
- **修复后实测**：两个入口均返回 `version=5.2.0 commit=f8e495a459c9`，health 仅返回 `ok/status/service/version/commit`，匿名 overview 401。
- **源码依据**：`CloudflareWorker/src/worker.js:4-6,796-803`、`Tools/probe_backend.py:25-33,70-99`、`.github/workflows/deploy-worker.yml:185-221,294-314`、`docs/DEPLOY_BACKEND.md:3-14`。
- **风险**：匿名访问者可读取私有计数与管理概览。源码 5.2.0 的修复尚未部署，不能保护现网。
- **验收门槛**：
  - 立即止血（部署修复版或临时关闭/加 Access 保护管理接口与敏感字段）；
  - 外部受控环境分别探测两入口，保存 deployment/version ID、commit、状态码和响应头；
  - 两入口 health 只返回公开版本字段；匿名 dashboard/管理 API/代理路径稳定 401/403；合法管理员凭证访问成功；
  - 验证 Pages 未丢弃 `Authorization` / `X-Admin-Token` / Cloudflare Access 头。
- **残留事项**：暴露窗口期间 `dashboard/overview` 与 health 计数曾可匿名读取；旧 Pages 5.1.4 无 Pages secret、使用硬编码 JWT 兜底密钥，建议核查 Cloudflare 访问日志并安排 `JWT_SECRET` 轮换/用户重新登录窗口；`ADMIN_TOKEN` 已为本机随机生成，需转入密码管理器并考虑轮换。

### P0-2 Apple/Passkey 同步回退密钥可由服务端可见材料推导（已修复，2026-12-19）

> **处理状态**：已移除服务端可见材料密钥回退。新增 `SyncEnvelopeCodec.swift`：正常同步只接受 `LXE2` + 客户端持有的 256 位同步主密钥，缺主密钥时 `push`/`syncAllImportantDataAndHabits` 在出网前 fail closed；明文以 `LXE1`/`LXE2` 开头也会被完整加密；`LXE1` 仅经显式 `migrateLegacyLXE1Records(allowLegacyRead: true)` 只读解密并重封装为 `LXE2`。新增 `LXS1-...` 恢复密钥生成/导入/导出与账号页“同步主密钥”入口，文案明确服务端仍可见同步元数据。已知残余：密码账号仍会把原始密码提交服务端用于派生（UI 已披露并建议改用随机主密钥）；XCTest 需在 macOS 运行。

- **风险**：无独立客户端主密钥时，`sealPayloadStrictly` 静默回退到 LXE1，密钥由 `e2eSalt|userID`（或 API key）派生；salt 与 userID 均由服务端可见/生成，D1 读取者或运营方可重建密钥。密码登录路径也会将原始密码交给后端。
- **证据**：`Shared/Services/CloudBackendClient.swift:1015-1026,1037-1042`、`Shared/Services/SyncCrypto.swift:22-43`、`CloudflareWorker/src/worker.js:573-598`、`CloudflareWorker/migrations/0001_initial_schema.sql:18`。
- **验收门槛**：
  - 无独立客户端密钥时同步 fail closed，禁止 userID/salt/API 凭证回退；
  - 为密码、Apple、Passkey、硬件密钥分别建立高熵客户端密钥/经审查恢复密钥；
  - 端到端测试证明仅持 D1/SQLite 快照与协议代码不能解密内容；
  - 文案承诺限定为内容保密，不宣称元数据保密。

### P0-3 剪贴板 relay：默认明文、6 位码 bearer、低熵密钥边界（已修复，2026-12-19）

> **处理状态**：已升级 `LXRL2` 协议。32 字节随机通道密钥 + 配对令牌 `LXR2.<6位显示码>.<secret>`；`channelId = base64url(SHA256("lingxi-relay-channel.v2|" || secretRawBytes))`；HKDF-SHA256 + AES-256-GCM + AAD 绑定频道/消息/发送设备/过期；POST/GET/stream 全部要求 `X-Relay-Channel-Secret` 或 Bearer 高熵密钥；Worker/Python/Web 控制台/iOS 全部移除明文与 6 位码路径。新增迁移 `0002_relay_e2ee.sql` 创建 `clipboard_relays_v2` 并删除旧 `clipboard_relays`；过期行访问时物理清理 + Worker cron 每 5 分钟清扫。Node 52/52、Python 159 项、Worker 本地契约与 e2e 18/18 均通过。

- **风险**（多项确认）：
  - `relayEncryptEnabled` 默认 `false`，旧配置解码仍为 `false`；新用户推送普通私密文本即为明文写入 D1；
  - 即使开启 LXRL1，AES 密钥仅由 6 位配对码经 HKDF 派生（约 10^6 空间），且 `pair_code` 与密文同存 D1，可离线枚举解密；
  - POST/GET/SSE 完全未认证，仅凭 6 位码即可读取/注入任意频道；
  - 密文无 AAD 绑定 channel/item/sender/expiry；`seal()` 对以 `LXRL1:` 开头的明文直接透传；
  - dashboard 在加密失败时静默降级明文发送。
- **证据**：`Shared/Services/CrossDeviceSyncAndRelay.swift:137-179,194,265-319,375-386`、`CloudflareWorker/src/worker.js:1345-1375`、`CloudflareWorker/src/dashboard.js:574-609,650-693`、`CloudflareWorker/migrations/0001_initial_schema.sql:185-197`、`docs/PRIVACY.md:30-37`。
- **验收门槛**：
  - 默认仅接受高熵密钥建立后的 LXRL1 密文；D1 不保存 `content_text`，不把可派生 key 的 `pair_code` 与密文同存；
  - 加密失败 fail closed，不允许无二次确认降级；
  - relay 端点要求账户/设备鉴权或高熵 channel secret，POST 校验创建者、GET 校验成员；
  - 引入 AAD 绑定与过期清理测试（无后续 POST 也物理删除）；未授权与猜码场景一律拒绝。

### P0-4 AI 隐私护盾未覆盖完整 outbound payload，图像像素未脱敏（已修复，2026-12-19）

> **处理状态**：`AIPrivacyShield.RedactionSession` 与 `AIClient.prepareTextPayload` 现在先合并完整系统提示（人设/文风/知识卡/习惯/认知记忆/Obsidian/位置），再对 turns + system 统一脱敏并共享占位符映射；无痕模式不注入个人上下文；视觉像素/原始音频在护盾开启时默认 fail closed，需带接收方名称的逐次确认（App 工作台、截屏识图、键盘截图面板、键盘语音兜底均已加确认）；音频系统提示不再注入个人上下文；`OutboundPrivacyAuditTrail` 标记 `payloadScope`/`textRedacted`/`imageUnredacted`/`audioUnredacted`/`personalContextIncluded` 并记录实际（含 failover）endpoint；UI 文案改为准确的“文字脱敏”描述。

- **风险**（多项确认）：
  - 护盾只清理对话 turns；`mergeSystem` 随后追加的人设、RAG 知识卡、习惯画像、认知记忆、Obsidian 回忆、位置/时间上下文未清理；护盾开启时配置的私密词可随上下文卡外发；
  - vision 只清理 prompt，`imageData` 原样 base64 发给 provider；审计仍记录 `shieldEnabled: true`；
  - 音频转写 `transcribeAudioOnlyRouted` 直接上传原始 WAV，完全不经过护盾，且 `mergeSystem` 默认注入个人上下文；
  - 无痕模式允许 `.callAI`，但 `mergeSystem` 默认仍注入个人上下文；
  - 护盾默认关闭，而 UI/文档使用“敏感原文绝不离开设备”的无条件表述。
- **证据**：`Shared/AIClient.swift:143-169,527-554,589-607,736-830,883-940`、`Shared/AI/AIClient+ParsersAndPayloads.swift:310-374`、`Shared/AIPrivacyShield.swift:72-119`、`App/Views/AI/AIPrivacyAndBenchmarkViews.swift:39-54`、`docs/PRIVACY.md:59`。
- **验收门槛**：
  - 对每种 provider、普通文本、上下文卡、人设、习惯、记忆、Obsidian、vision、audio 做 request-capture 测试：护盾开启时完整序列化 payload 不含原始私密词；
  - 图像需本地 OCR/区域遮挡并验证像素，否则明确禁止/二次确认；
  - 音频路径禁用个人上下文，并明确标记不可脱敏；护盾关闭时 UI 明确告知原文可能外发；
  - 无痕模式下 AI 请求不得附加个人上下文。

### P0-5 云端语音 fallback 绕过护盾，自动触发深链未确认（已修复，2026-12-19）

> **处理状态**：云语音、Apple 语音、深链与位置四部分均已在源码层修复，待真机/Xcode 验证与生产发布。
> - 云端音频 fallback：护盾开启时 fail closed，键盘语音面板须用户点「确认发送原声」；音频系统提示不再附带个人上下文。
> - Apple 语音：新增 `Shared/SpeechRecognitionPrivacyPolicy.swift`；支持离线模型时强制 `requiresOnDeviceRecognition = true`；护盾开启且无离线模型时停用 SFSpeech（不把音频交给 Apple 在线识别）；护盾关闭且无离线模型时允许在线识别并在键盘面板、后台语音引擎、全屏同传显示披露文案。三处 `SFSpeechAudioBufferRecognitionRequest` 创建点全部接入（`Keyboard/UI/VoiceInputPanelView.swift`、`App/Services/BackgroundVoiceEngine.swift`、`App/Views/VoiceLiveTranslatorView.swift`）。
> - 深链：新增 `Shared/DeepLinkPolicy.swift` 严格校验 `voice-translate` / `screenshot-ai` / `voice-warmup` 的 scheme、host、path、重复/未知/空查询项、`mode`、`autostart`/`auto`、`deleteId` 形态并禁止 `auto=1` 与 `deleteId` 同时出现；`App/LingxiApp.swift` 不再直接执行副作用；`App/ViewModels/AppState.swift` 将 `autostart=1`、`auto=1`、`deleteId`、`voice-warmup` 排入 `pendingDeepLinkConfirmation`；`App/Views/ContentView.swift` 在根视图或已打开的 sheet 上弹出确认框，文案点名触发来源、动作、内容与 AI 服务商；`ScreenshotVisionView.handleOnAppear` 二次校验 `deleteId`；非法参数以 `globalErrorMessage` 拒绝。
> - 位置：`LingxiSettings.aiGeoContextEnabled` 默认改为 `false`，新增 `aiGeoContextDefaultOffMigrated` 一次性迁移标记，旧配置（含曾为 true）升级后首次解码强制关闭并打标，之后用户显式开启可持久化；`LocationLexiconView` 首次开启前弹出披露字段（城市/区县、附近地标词、时段）、接收方（`outboundProviderLabel`）与触发时机（调用 AI 时）的确认框；位置页、设置页 footer、`GeoLocationContext`/`LiveLocationLexiconService` 注释、`project.yml` 定位用途说明均删除“100% 留存本机绝不上云”，如实披露 CoreLocation/CLGeocoder/MapKit 由 Apple 系统服务处理、结果仅存本机、AI 地理上下文默认关闭且不含精确经纬度。
> - 测试：`Tests/DeepLinkPolicyP0Tests.swift`（22 项）、`Tests/GeoPrivacyDefaultsP0Tests.swift`、`Tests/SpeechPrivacyPolicyP0Tests.swift`；`python Tools/verify_swift_integrity.py`（281 文件/3 targets）、`python Tools/ci_guardrails.py` 通过。未在 Windows 上运行 Xcode/XCTest。

- **风险**（确认）：
  - 开启护盾时，云端语音 fallback 仍将原始 WAV 发给 Gemini / OpenAI-compatible；
  - `requiresOnDeviceRecognition = false` 的 Apple 语音路径可交由 Apple 处理；
  - `lingxi://voice-translate?autostart=1`、`lingxi://screenshot-ai?auto=1` 可无二次确认启动录音/视觉分析；`lingxi://screenshot-ai?deleteId=...`、`lingxi://voice-warmup` 等 query 未校验；
  - 位置页/Info.plist 宣称“100% 留存本机”，但 `aiGeoContextEnabled` 默认 `true`，AI 请求带城市/区县与地标；GPS 还交给 CLGeocoder/MapKit。
- **证据**：`Shared/AIClient.swift:840-910,998-1026`、`Keyboard/UI/VoiceInputPanelView.swift:694-714`、`App/LingxiApp.swift:78-81`、`Keyboard/KeyboardViewController+ScreenshotAndLinks.swift:145-147,205`、`App/Views/VoiceLiveTranslatorView.swift`、`App/Views/ScreenshotVisionView.swift`、`project.yml:47-52`、`App/Services/LiveLocationLexiconService.swift:115,169-192`、`Shared/GeoLocationContext.swift:194-223`、`Shared/LingxiSettings.swift:340-341`、`App/Views/LocationLexiconView.swift:152-165`、`docs/PRIVACY.md:54-67`。
- **验收门槛**：
  - 护盾开启时云端音频被拒绝或经一次性明确同意；承诺本地保护时强制 on-device，不支持则停用；
  - 自动触发深链二次确认，明确接收方与内容；
  - 默认关闭 AI 地理上下文；首次使用披露接收方、字段、触发时机；
  - 真机抓包覆盖关闭/未授权/普通调用/自动深链四类场景。

### P0-6 Passkey/Apple 回调直接信任 Base64 会话 JSON（已在源码层修复，2026-12-20）

> **处理状态**：Provider 5.3.0 已在源码层完成，待 staging/生产部署（D1 `0003_auth_hardening.sql`）与真机验证。
> - 通行密钥：`/api/v1/auth/passkey/challenge` 要求 `mode`/`state`/`codeChallenge`/`deviceID`；register/verify 校验 `clientDataJSON` 的 `type`/`challenge`/`origin`、`rpIdHash`、UP+UV 位与 `signCount` 单调递增；register/verify **不再返回访问令牌**，只返回 2 分钟一次性 `authCode`；网页回调改为 `lingxi://auth-callback?code=...&state=...`。
> - 新增 `POST /api/v1/auth/passkey/exchange`：校验 `code` 哈希、一次性消费、`state`、`deviceID` 与 PKCE S256 `codeVerifier`，返回 `issuer=lingxi-cloud`、`audience=lingxi-ios-app`、`nonce=state`、`accountStatus=active` 的标准会话。
> - Swift `AuthHardening`：`lingxi://auth-callback` 严格只接受 `code`+`state`（拒绝 `payload`、未知/重复/空参数、错误 scheme/host/path/fragment、缺失/过期 pending、state 不匹配），并在本地拒绝时不发起任何网络请求；`completeApplePasskeyCallback` 改为 `async` 并校验交换响应绑定字段；`CloudCredentialStore` 暂存 pending state/verifier（成功后清除）。
> - Sign in with Apple：`APPLE_CLIENT_ID` 缺失时 503 `APPLE_CLIENT_ID_NOT_CONFIGURED`（不再跳过 aud）；必须提供 `nonce` 且 `sha256(nonce)` 与令牌 `nonce` 声明一致；Swift `signInWithApple(identityToken:user:nonce:)` 支持传递 nonce。部署工作流在 staging/production 强制校验 `APPLE_CLIENT_ID`。
> - 测试：`Tests/test_backend_contract.py` 新增 Apple nonce/aud、passkey 注册/兑换/重放/过期/UV/signCount 用例；`Tests/test_worker_auth_hardening.mjs`（7 项 Node 行为测试）；`Tests/AuthHardeningP0Tests.swift`；旧 `payload` 回调测试改为断言拒绝且不改会话。Worker/Python `python -m unittest Tests.test_backend_contract` 25/25、`python Server/lingxi_server.py --self-test`、`node --test Tests/*.mjs` 60/60、Swift 静态检查 283 文件通过。

- **风险**（确认）：
  - `lingxi://auth-callback?payload=<base64url JSON>` 无 state/nonce/PKCE/来源绑定，客户端解码后直接 `persistAuthResponse`；攻击者可构造自己会话的深链使受害者切换账户，或截获回调 URL 取得令牌；
  - 回调 URL 内嵌长期 `refreshToken`、`accessToken`、甚至原始 `apiKey`（`lx_live_...`）与 `e2eeSalt`。
- **证据**：`CloudflareWorker/src/worker.js:178,205,589-600,992-994,1059-1061`、`Shared/Services/CloudBackendClient.swift:769-777,791-793,956`、`App/LingxiApp.swift:40-44`。
- **验收门槛**：
  - 回调只携带短期一次性、服务端签发并绑定 state/nonce/device 的授权码；客户端交换后校验 audience/issuer/nonce/账户状态；
  - 旧码、重复码、伪造码、跨设备码全部失败；优先 Universal Links/Associated Domains；
  - 测试：手工构造 `lingxi://auth-callback?payload=...` 不会改变已存会话；过期/异地 state 被拒绝。

### P0-7 会话吊销与硬件认证缺少即时重放防护（已在源码层修复，2026-12-20）

> **处理状态**：与 P0-6 一并在 Worker/Python 5.3.0 与 Swift 客户端修复，待部署与真机验证。
> - 会话：访问令牌携带 `sid = auth_sessions.token_id`（Worker `lxt` 载荷 `{sub,dev,sid,iat,exp}`；Python HS256 JWT 载荷 `{iss,sub,sid,iat,exp,jti}`）；`resolveAuth`/`authenticate_request` 校验签名、过期、`auth_sessions` 行存在且未过期并匹配 `device_id`，缺失/吊销/不匹配一律 401。新增 `POST /api/v1/auth/logout`（仅吊销当前 sid）与 `POST /api/v1/auth/logout-all`（吊销用户全部会话）；`refresh` 轮换会话并使旧访问令牌立即 401；客户端 `signOut()` 对真实 Bearer 会话尽力调用 logout 后清本地，纯本地/未登录不发起网络请求，并新增 `signOutAllDevices()`。
> - 硬件密钥：新增 `POST /api/v1/auth/apple-device/challenge` 签发 2 分钟一次性随机 `nonce`（`device_challenges` 表）；`/api/v1/auth/apple-device` 要求 `challengeID`+`nonce`，时间窗 ±300s，原子消费挑战（`UPDATE ... WHERE used=0` 且 `changes===1`），签名消息为 `lingxi-apple-device.v1|<hardwareID>|<nonce>|<timestamp>`，重放/伪造/过期/硬件不匹配返回 401 `INVALID_CHALLENGE`。Swift 先取挑战再签名提交。
> - 改密：`POST /api/v1/auth/password/change` 必须提供 `currentPassword` 并校验当前哈希（错误/缺失 401 `STEP_UP_REQUIRED`），新密码 ≥8 位，轮换 `api_key_hash/api_key_prefix` 并返回新 `apiKey`/`apiKeyPrefix`，吊销全部会话；`rotateE2EESalt` 仅在显式 true 时换盐（否则保留）。客户端 `changePasswordAndRotateKey(newPassword:currentPassword:)` 保存新 API Key、用新密码重新登录后再做盐/主密钥迁移与全量重加密；`CloudAccountView` 修改密码表单新增“当前密码”并更新说明。
> - WebAuthn：UP+UV（`flags & 0x04`）、`mode` 绑定、`signCount` 单调递增（0 视为未启用计数）、challenge/state/device 绑定与一次性消费；Worker/Python 行为一致。
> - Apple：强制 `APPLE_CLIENT_ID`（缺失 503 `APPLE_CLIENT_ID_NOT_CONFIGURED`）与 nonce 绑定；部署工作流要求 `APPLE_CLIENT_ID_PROD` / staging `vars.APPLE_CLIENT_ID`。
> - 测试：`Tests/test_backend_contract.py` 新增 hardware challenge/replay、password step-up/API key rotation/salt preservation、logout/logout-all、refresh rotation；`Tests/test_worker_auth_hardening.mjs` 覆盖 Node 行为；Swift `AuthHardeningP0Tests` 与静态检查通过。残留：Worker 仍为内存限流、Python L3 签名为可选增强（P1-8/P1-10 跟踪）；未在 Windows 运行 Xcode/XCTest，未在 wrangler 远端模式执行契约测试。

- **风险**（确认）：
  - access token 仅校验签名/过期，不查 `auth_sessions`；改密/logout-all 不吊销 access token，最长 24h 仍有效；缺少服务端 logout 端点，客户端 `signOut()` 仅清本地；
  - `/api/v1/auth/apple-device` 签名只覆盖 `hardwareID|timestamp`，时间窗 ±86400s，无 nonce/challenge 与已用缓存，可重放；
  - 改密不要求当前密码/step-up，也不轮换 `api_key_hash`；
  - WebAuthn 只检查 UP 位不检查 UV 位，challenge 不绑定 mode，无 signCount 校验；
  - `verifyAppleIdentityToken` 在 `APPLE_CLIENT_ID` 未配置时跳过 aud 校验；无 nonce 绑定；
  - Python 参考后端与 Worker 安全契约不一致（可选 L3 HMAC/nonce 等）。
- **证据**：`CloudflareWorker/src/worker.js:5,241-258,497-521,555-571,942-954,1037-1039,1071,1079-1111,1171-1178,1188-1197`、`Shared/Services/CloudBackendClient.swift:791-793`、`Server/lingxi_server.py:510-523,1345-1398`、`Shared/Services/CloudBackendClient.swift`、`CloudflareWorker/src/dashboard.js:574-609`。
- **验收门槛**：
  - access token 含 `sid` 或 auth epoch，受保护请求检查吊销；改密/logout-all 后旧 token 立即 401；
  - 硬件签名覆盖服务端随机 challenge，一次性、短 TTL、有重放缓存；窗口 ≤120–300s；
  - WebAuthn `userVerification=required`，校验 UV、signCount、challenge mode；
  - 缺少 `APPLE_CLIENT_ID` 时部署直接失败而非跳过；Apple token 绑定 nonce；
  - 改密需 step-up 并轮换 API key；Worker/Python 安全契约统一。

## 5. P1 — 高优先级缺陷、风险与验证缺口

| ID | 标题 | 类型 | 关键证据 |
|---|---|---|---|
| P1-1 | Worker `server_seq` 分配与 LWW 写入非原子 | defect | `worker.js:1200-1235`、`migrations/0001_initial_schema.sql:53-71`、`lingxi_server.py:1452-1538` |
| P1-2 | 结构损坏/非 LXE 同步记录被静默跳过或当明文应用 | defect | `CloudBackendClient.swift:1045-1114,1028-1031,1066`、`SyncEngine.swift:106-126,397-412`、`worker.js:1224-1233` |
| P1-3 | Lamport 恢复与 App Group 整对象写入存在编辑丢失竞态 | defect | `SyncInfra.swift:34-41`、`SyncEngine.swift:376-421`、`LingxiSettings.swift:543-545,611-639`、`AppGroup.swift:129-147` |
| P1-4（已修复） | 语音 capture/IPC/翻译流没有统一 session generation：WebKit epoch、SFSpeech token、VoiceIPC sessionID、后台引擎 captureGeneration 与轮询全部绑定；新增 `VoiceSessionGenerationP0Tests`；内联 JS 语法检查通过 | defect | `App/Services/BackgroundVoiceEngine.swift:315-341,381-417`、`Keyboard/UI/VoiceInputPanelView.swift:377-549,586-614,661-683,825-829`、`Shared/VoiceIPCBridge.swift:7-41,192-231`、`Keyboard/Engine/WebKitAudioCaptureEngine.swift:73-90,273-329` |
| P1-5（已修复，2026-12-20） | 6 个已鉴权变更 POST 路由支持 `Idempotency-Key`（`idempotency_keys` 表，24h TTL，同 key 同体回放、异体/异路由 409 `IDEMPOTENCY_CONFLICT`，仅持久化 2xx）；`typing-events`/`api-usage` 增加 `eventID` 部分唯一索引去重；客户端为每个逻辑请求生成一次 key 并在 401 刷新重放复用，非幂等请求仅在可证明未发送前失败时才切换通道/IP，未带 key 的非幂等请求不自动 401 重放；待上传事件补齐并持久化稳定 `eventID`，成功后仅移除已上传 ID；时间戳钳制到 `[now-7d, now]`。新增 `Tests/CloudClientHardeningP1Tests.swift`、`Tests/test_worker_idempotency_parity.mjs` 与 Python 契约测试。 | defect | `Shared/Services/CloudIdempotency.swift`、`Shared/Services/CloudBackendClient.swift`、`Shared/Services/TypingHabitTracker.swift`、`CloudflareWorker/src/worker.js`、`CloudflareWorker/migrations/0006_idempotency_and_event_ids.sql`、`Server/lingxi_server.py`、`docs/api/contract.json` |
| P1-6（已修复，2026-12-20） | `.recordTypingHabit` 遵守打字统计开关；habitBuffer/翻译历史/草稿/撤销缓冲在密码框与无痕模式禁用；关闭「打字习惯分析」时先清空本地待传事件/AI 用量队列再向服务端撤回 `typing_analytics` 授权，避免日后重新开启时补传旧队列。 | defect | `Shared/PrivacyGate.swift:122-131`、`Shared/Services/TypingHabitTracker.swift`、`App/Views/CloudAccountView.swift` |
| P1-7（已修复，2026-12-20） | 键盘侧翻译/组字/撤销/统计路径统一接入 `KeyboardInputPrivacyPolicy` 与 `PrivacyGate`：密码框/无痕下禁止创建选择撤销缓冲、禁止快速撤销学习与异步候选计算/发布；`recordTypingStatsIfAllowed` 门控打字统计；`commitTranslatedOutput` 在私密上下文直接退出翻译态；`AIRecentHistoryStore.record` 强制 `.recordAIHistory` 隐私门（无痕/密码框/关闭统计均拒绝写入）。新增 `Tests/KeyboardPrivacyP1Tests.swift`。 | defect | `Shared/KeyboardInputPrivacyPolicy.swift`、`Keyboard/KeyboardViewController+CommitAndTranslate.swift`、`Keyboard/KeyboardViewController+InputAndCandidates.swift`、`Keyboard/KeyboardViewController+EventDispatch.swift`、`Shared/AIConfig.swift` |
| P1-8（已修复，2026-12-20） | Worker analytics/B2B 限流改为 D1 持久化固定窗口（`rate_limit_windows`，跨 isolate 生效，超限返回 429 `RATE_LIMITED` + `Retry-After`），`scheduled()` 清理过期窗口；Python 端使用同一限流契约（含 B2B per-client 限流与审计）；新增迁移 `0004_sync_and_rate_limits.sql` 与 Node/Python 限流回归。 | defect | `CloudflareWorker/src/worker.js`、`CloudflareWorker/migrations/0004_sync_and_rate_limits.sql`、`Server/lingxi_server.py`、`Tests/test_worker_sync_and_rates.mjs` |
| P1-9（已修复，2026-12-20） | 云端账号不再在本机镜像/哈希保存密码（登录时清除旧镜像）；本机离线档案升级 PBKDF2-HMAC-SHA256(100k)+独立盐、优先 Keychain、旧 SHA-256 记录登录时迁移；「导出我的全部数据」在真实云端登录时合并云端导出（失败明确提示并写入 `cloudError`，不谎称成功）；新增「删除本机档案」仅清本机凭据不发网络请求；云端注销级联删除扩至 `idempotency_keys` 并以事务/batch 原子执行；Worker/Python 导出字段对齐（devices/aiUsageLogs/sync records）。 | defect | `Shared/Services/LocalAccountVault.swift`、`Shared/Services/CloudBackendClient.swift`、`Shared/Services/CloudBackendConfig.swift`、`App/Views/CloudAccountView.swift`、`App/ViewModels/AppState.swift`、`worker.js`、`lingxi_server.py` |
| P1-10（已修复，2026-12-20） | Worker/Python 安全契约对齐：`ctEqualSecret` 统一常量时间比较；L3 HMAC 不再回退 `JWT_SECRET`，密钥取 `X-API-Key`/`Bearer lx_live_` 或 `LINGXI_L3_SIGNING_SECRET`；CORS 支持 `CORS_ORIGIN` 白名单并反射允许来源；`seed-demo` 改用每次随机密码并仅在响应返回；B2B 审计 180 天清理移出读路径到 `scheduled()`/启动清理；WebAuthn rpIdHash 等使用常量时间比较。 | risk | `CloudflareWorker/src/worker.js`、`Server/lingxi_server.py`、`docs/api/contract.json` |
| P1-11（已修复，2026-12-20） | 备份演练增加快照 SHA-256、`integrity_check`、`foreign_key_check`、schema 与行数一致性校验并写入构建证据 `release-evidence/backup-drill.json`；`deploy-worker.yml` 在迁移前扫描 `migrations/*.sql` 拒绝破坏性语句（破坏性变更只能放 `migrations_post_deploy/`），迁移前采集 D1 Time Travel 书签 artifact（生产严格、staging best-effort），失败回滚日志/summary 输出书签与人工 restore 指引；`check_release_evidence.py` 支持 `--require-d1-bookmark`。 | evidence-gap | `Server/lingxi_server.py`、`Tools/check_release_evidence.py`、`.github/workflows/deploy-worker.yml`、`.github/workflows/build-ipa.yml`、`Tests/test_check_release_evidence.py`、`Tests/test_ci_guardrails.py` |
| P1-12 | 远端 smoke 与当前提交 iOS/签名/设备证据未建立 | evidence-gap | `probe_backend.py:70-131`、`deploy-worker.yml:155-183,294-300`、`build-ipa.yml:62-128`、`project.yml:144-177`、`verify_ipa.py`、验收矩阵 |

补充细节（微观发现）：

- `AIPrivacyShield` 之外，`OutboundPrivacyAuditTrail` 只记录初始 endpoint，failover 后不更新；AI 流式输出每 45/80ms 重复清理完整累计文本。
- 输入法：`performSwipeDelete` 在 secure/incognito 下仍把删除文本存入撤销缓冲；`habitBuffer` 计数器在私密字段下累加且进入私密字段不重置；快速撤销分支无 `allowsPersonalLearning/isSecureField/incognito` 检查；异步候选发布未校验字段身份/安全字段状态（plausible）。
- `Reporting: "typing stats off"` 后 `PrivacyGate.evaluate(.recordTypingHabit)` 仍允许写入 `allEventsFile` / 生成 profile；AI 上下文可携带最多 6 个个人词条。
- 语音：`VoiceInputPanelView` 的 `recordingSessionID` 仅 watchdog 检查，WebKit `onStarted/onPCM/onError`、SFSpeech 回调、`BackgroundVoiceEngine` recognitionTask 回调均未绑定 session；200ms 轮询可能读取上一会话 transcript 并持续运行；本地 2.8s host-stop fallback 可能误判新会话状态。
- 权限中心把 `notDetermined/denied/restricted` 都显示为“未允许”并统一给“设置”按钮；语音面板固定字体/非 44pt 点击区/仅 1 个无障碍标签/无状态播报。
- 安全运维：`b2b_audit_logs` 声称 180 天不可变，实际每次 aggregate 即原地删除旧记录；analytics 写入信任客户端时间戳；Python lexicon-habits 无 batch/size 上限；seed-demo 固定密码 `lingxi2026`；dashboard shell 匿名可取。

## 6. P2 / P3

### P2-1 键盘热路径与流式 UI 缺乏设备预算（源码层部分修复，2026-12-20）

> **处理状态（2026-12-20）**：PinyinEngine 的 `CacheKey` 加入 `UserLexicon.cacheRevision`（学习/删除/置顶/导入/清空/恢复后递增，含后台落盘/恢复），学习后不再命中旧 boost/penalty；`CandidateService` 缓存键同时拼入 revision；`fetchRows` 接入 row 级取消检查（每 128 行检查一次，取消时 `sqlite3_reset` 并返回空，不把半截结果写入缓存）；`storeInCache` 放宽为 `rows.count <= maxTotalCachedRows`，使 `99` 等 ≤12,000 行的九宫格热桶可整体缓存；未降低原 `abbr LIMIT 3000`/`t9_abbr LIMIT 8000` 覆盖范围。
> **仍未完成**：T9 短输入（`< 8` 键）主线程同步查询、`ensureCandidatesFreshBeforeCommit` 同步重算、语音桥主线程 I/O、AI 流式重排等未做结构性改造；固定最低支持设备 Release 性能基线（首候选 p95、帧时、内存、电量、长流）仍只能在 macOS/真机执行，未获得设备证据。**结论**：P2-1 不能标记为已验收，仅消除了缓存失效与取消/大桶缓存的源码缺陷。

- T9 短输入在主线程同步扫描完整 `t9_abbr` 桶（`99` 达 7,689 行，`LIMIT 8000`），每行 Swift 字符串解析；只有 `rawComposing.count >= 8` 才走异步 `CandidateService`；超大桶因 `rows.count > maxTotalCachedRows/2`（6,000）永不入缓存；`fetchRows` 无 row 级取消检查；异步提交前 `ensureCandidatesFreshBeforeCommit` 可能强制同步重算；缓存 key 不含 learner revision，学习更新后可能读到旧 boost/penalty。
- 语音桥主线程 JSON 编解码/整文件原子写；200ms 轮询；AI 流反复重排全部累计文本。
- 现有质量报告与延迟数据来自 Python 原型（329 条合成语料，100% top1），不是 iOS/Swift/真机证据；`PerfTests` 仅测环形缓冲。
- 证据：`Keyboard/Engine/PinyinEngine.swift`、`Keyboard/Engine/CandidateService.swift`、`Shared/UserLexicon.swift`、`Keyboard/KeyboardViewController+InputAndCandidates.swift:490-500,587-641`、`App/Services/BackgroundVoiceEngine.swift:15,202-209,381-390,491-499`、`Shared/AppGroup.swift:123-148`、`Keyboard/UI/AIAssistantPanelView.swift:1697-1769`、`Shared/AITextSanitizer.swift:32-167`、`Tools/evaluate_input_quality.py:4-6,37,65-87`。
- 门槛：固定最低支持设备 Release 构建；首候选 p95 ≤100ms；长流无持续 >16.7ms 主线程卡顿；内存水位、5–10 分钟电量/文件 I/O 有阈值并阻断回归；缓存命中、桶扫描上限与性能基准测试进入 CI。

### P2-2 PR 合并前 CI 触发与工具链可复现性

> **处理状态（2026-12-20）**：已新增 `pr-checks.yml`（pull_request 触发，Node/Python/静态检查/参考后端自测，无 Xcode），并在 Python 单测前安装 PyYAML 以免 5 个 workflow YAML 守卫用例在 CI 跳过；`deploy-worker.yml` 的 PR/push 路径过滤补齐 `Server/**` 与 `docs/api/contract.json`，Wrangler 固定为 `4.147.0`；`build-ipa.yml` 的 XcodeGen 固定为 `2.44.1` 发布包；`Tools/check_d1_migrations.py`、Time Travel 书签 artifact、`probe_backend.py --contract` 与 `check_release_evidence.py` 已接入。
> **仍未完成**：`build-ipa.yml` 仍只在 push 到 `feat/**`/`main` 后跑 Swift 编译与 XCTest（PR 阶段无 Swift 编译）；Wrangler 无 lockfile/npm ci；仓库 required status checks 需在 GitHub 设置中人工开启。

- workflows 缺 `pull_request` 触发；普通 PR/fix/release 分支可能无自动测试；XcodeGen 由 Homebrew 浮动，Wrangler 仅锁主版本 4 且无 lockfile；staging 迁移先于 Worker 上传，失败回滚不回滚 schema。
- 证据：`build-ipa.yml:3-7,13,47-51`、`deploy-worker.yml:24-34,60-62,151-153,200-222,272-313`、`CloudflareWorker/src/package.json:1-4`。
- 门槛：required PR checks、固定 XcodeGen/Wrangler 版本 + lockfile/npm ci、d1 export artifact + bookmark 留存、staging 真实合约与双入口 probe。

### P2-3 权限中心与无障碍状态（源码层修复，待真机验收，2026-12-20）

> **处理状态（2026-12-20）**：新增 `Shared/PermissionsCenterStatus.swift` 纯状态映射（尚未询问/已允许/部分照片/已拒绝/受系统限制，分别给出状态文案、按钮标题、是否可在 App 内请求与 VoiceOver 状态）；`PermissionsCenterSheet` 照片/麦克风/语音识别/位置均改走该映射并补齐按钮 `accessibilityLabel/Hint/Value`，仅“尚未询问”走系统授权弹窗，其余引导至设置；新增 `Tests/PermissionsCenterStatusTests.swift`。`VoiceInputPanelView` 所有标签/按钮改用 `UIFontMetrics` 动态字体（上限 1.45x）并开启 `adjustsFontForContentSizeCategory`，补齐按钮无障碍标签/提示与状态值，状态变化时 VoiceOver 播报，`hitTest` 将视觉高度 <44pt 的按钮热区扩展到 44×44pt。
> **未完成**：仍未在真机/模拟器完成 VoiceOver、动态字体超大字号、对比度、横竖屏验收；`Keyboard/KeyboardViewController+ChromeAndEditing.swift` 与 App 其它页面仅做静态检查。

- 见 P1 补充；已确认 `PermissionsCenterSheet` 状态合并、`VoiceInputPanelView` 固定字体与触控区不足。
- 门槛：区分“尚未询问/已允许/已拒绝/受限”，按钮与 VoiceOver 标签一致；目标设备完成 VoiceOver、动态字体、44pt 热区、对比度、横竖屏验收。

### P2-4 第三方数据/代码许可闭环

> **处理状态（2026-12-20）**：`Tools/data/SOURCES.lock.json` 记录全部 `Tools/data/**` 与生成资源的 SHA-256/大小/`bundled_in_ipa`，`Tests/test_licenses_manifest.py` 校验清单完整性与哈希，`THIRD_PARTY_LICENSES.md` 已逐文件列出来源/版本/许可。仍不是完整 SBOM：`regress.tsv` 上游路径、rime-ice/rime-stroke 二级条款、`china_geo.tsv`、`extra_words.txt`、`EmojiCatalog.swift` 的 CLDR 派生关系均标为 unverified。

- IPA 实际携带构建器合成的 `pinyin.sqlite`、Tatoeba 派生词频、rime-radical-pinyin/rime-stroke 数据与 WowType Emoji 映射，集中清单/IPA 封装未覆盖全部来源、版本、许可证义务。
- 证据：`Tools/build_dict.py:150-225,303-361,535-546,644-656`、`Tools/data/wowtype/tatoeba-freq.tsv:1-8`、`Shared/EmojiCatalog.swift:18-20`、`THIRD_PARTY_LICENSES.md:3-24`、`project.yml:96-109`。
- 门槛：SBOM/数据来源清单（上游 URL、版本、修改方式、许可证与署名），CI 解包校验；未核实前不宣称清单完整。

### P2-5 诊断脱敏与日志边界

> **处理状态（2026-12-20）**：`Redactor` 已加入邮箱规则并通过共享夹具（`Tests/Fixtures/redactor_cases.json`，Swift `RedactorTests` + Python `test_redactor_fixtures.py`）；`AIPrivacyShield` 已补齐 `lxt.*.*`、`lxr_*`、`lx_*`、短 `sk-ant-*` 与 `Bearer` 令牌规则（`Tests/test_privacy_shield_tokens.py` 与 Swift `AIPrivacyPayloadP0Tests`）。调用点日志/崩溃附件/诊断导出的敏感样本测试与误报/漏报率统计仍未完成。

- `Redactor` 缺邮箱规则；调用点与系统日志/崩溃附件/诊断导出未做敏感样本测试；记录误报/漏报率。
- 证据：`Shared/Redactor.swift`、`Shared/PrivacyGate.swift`、`docs/PRIVACY.md`。

### P3-1 文档与词库规模漂移

> **处理状态（2026-12-20）**：`Tools/check_docs_stats.py` 从 `pinyin.sqlite` meta 与表行数校验 README 7 项词库数字与约 51 MB 声明（`Tests/test_docs_stats.py`），README 已更新为 408,728 词条 / 206,144 二元搭配；隐私能力文案已做 source-to-claim 复核（见 `docs/README_CLAIMS_EVIDENCE.md`）。剩余：README 其它非词库数字尚无统一生成/校验。

- README 宣称 Rime 词条 396,225 vs 当前加载器 406,556；二元搭配 203,060 vs 数据库 meta 206,144；隐私文案与默认关闭/覆盖范围存在冲突。
- 证据：`README.md:47,125-130`、`Tools/build_dict.py:77-121,648-656`、`Keyboard/Resources/pinyin.sqlite`、`docs/PRIVACY.md:19-32,59`。
- 门槛：构建流程从同一 meta/source 生成 README 统计并在 CI 校验；隐私能力做 source-to-claim review。

## 7. 质量门槛（目标基线）

- **安全**：无未经鉴权的管理/relay 读取；access token 可即时吊销；回调码一次性且绑定 state/nonce；硬件签名覆盖服务端挑战；WebAuthn `userVerification=required`、Apple aud/issuer/nonce fail closed；Worker/Python 安全契约一致。
- **隐私**：默认 fail closed；所有 outbound payload（文本、上下文、图像、音频、位置、自动深链）受同一可审计策略控制；每个隐私开关对应可验证的生命周期；导出/删除完整且残留可查询证明。
- **输入体验**：支持设备真实设备验收通过；组字、删除、光标、候选、面板状态、语音取消、宿主切换无静默错误或可恢复；关键文字与状态可访问。
- **性能**：固定 Release 设备基线；首候选 p50/p95、帧时、内存、CPU、电量、I/O 有预算；T9 大桶/长流/缓存失效有专项测试。
- **可靠性**：并发同步无重复、无丢失、无游标跳项；损坏数据不静默丢弃、不清空 cursor；所有 mutation 幂等一次；跨进程设置无丢更新；迁移/恢复/备份演练可重复。
- **运营**：每个已发布版本可追溯 commit、Worker version、D1 migration、secrets 配置；staging 真实远端合约与双入口探测；持久化备份、checksum 与隔离恢复证明。
- **测试与发布**：PR required checks 覆盖 iOS/Worker；Swift/XCTest/UI/设备/真机性能/协议 fuzz/并发重放/签名安装证据齐全；明确区分“已通过”“失败”“未运行当前提交”。

## 8. 分阶段路线图

### 阶段 0：立即遏制与生产事实核验

- 进度：P0-1 的生产暴露已处理并复测通过；P0-2 同步主密钥 fail-closed、P0-3 relay E2EE、P0-4 AI 隐私出口、P0-5 语音/深链/位置、P0-6 回调一次性授权码与 Apple nonce/aud、P0-7 会话吊销/硬件挑战/WebAuthn UV 均已在源码层修复；P1-1–P1-12 与 P2-2/P2-4/P2-5/P3-1（含 `check_docs_stats.py` 统计校验）已在源码层完成（P1-12 的设备/签名证据仍需真机生成）；P2-1/P2-3 仅完成源码层改进；但 P0-2/P0-3/P0-6/P0-7 与迁移 `0002`–`0004`/`0006`、Worker 5.3.0 尚未应用到生产 D1/Worker（2026-12-20 本地验证：Swift 静态完整性 295 文件/3 target、guardrails 0 warning、Python 274 项（271 通过、3 跳过）、Node 75/75 通过；未运行 Xcode/XCTest/真机/wrangler 远端），P0-5/P0-6/P0-7/P2-1/P2-3 尚待真机/Xcode 验证；P2-1 设备性能基线仍开放。
- 目标：把未知生产状态与最危险的明文/未授权外发路径降到可控范围。
- 交付：生产双入口 deployment/version/commit/route/Access/secret 清单；只读探测证据；临时禁用 relay 明文、云端语音 fallback、自动录音/视觉深链与同步回退；发布批准记录记录当前 HEAD/未提交改动/回滚方案。
- 退出条件：双入口满足 P0 探测门槛；匿名管理/relay 被拒；无法证明的旧部分被禁用；无未审计签名发布。

### 阶段 1：认证、密钥与隐私出口重构

- 目标：服务端无法凭可见材料解密内容；回调不可伪造；会话可立即吊销；AI/语音/relay 出口受同一隐私策略控制。
- 交付：客户端主密钥/恢复密钥与旧账户迁移；一次性 Passkey/Apple callback code + state/nonce/challenge + session epoch；统一 outbound payload 脱敏与图像/音频门控；relay E2EE 默认与高熵信道；隐私文案与默认值收敛。
- 退出条件：P0 request-capture、重放、会话吊销、relay 明文、语音/图像泄漏测试全部通过；Worker/Python 安全行为一致。

### 阶段 2：同步与本地状态完整性

- 目标：并发、损坏、离线、恢复、跨进程场景下数据不丢、不回退、不跳游标。
- 交付：原子 `server_seq` allocator 与 LWW 唯一约束；严格 envelope/base64 校验与 quarantine；Lamport 恢复与 App Group CAS/actor；mutation idempotency 与 batch 确认协议。
- 退出条件：屏障控制并发测试通过；损坏 payload 不推进 cursor；时钟损坏不丢本地编辑；双进程并发不同字段修改保留；响应丢失测试恰好一次副作用。

### 阶段 3：同意、删除导出与数据流可理解性

- 目标：每个开关、隐私模式、撤回、导出、删除承诺对应可验证的数据生命周期。
- 交付：consent matrix（daily stats/habit profile/personal lexicon/AI context/cloud analytics/retention）；habit/analytics/AI context 存储与发送门控；账户删除覆盖 relay/原始事件/离线队列；位置/Apple 系统服务/AI 接收方明确披露与验证。
- 退出条件：关闭状态测试通过；导出/删除与残留查询通过；真机网络捕获覆盖四类场景并与文案一致；“全部数据”承诺仅保留可证明项或改窄。

### 阶段 4：语音、输入性能与无障碍体验

- 目标：消除旧任务污染、会话交叉、主线程 I/O、重复全量处理，建立真实设备预算。
- 交付：统一 voice session generation coordinator（含 IPC 锁与回调泄漏防护）；T9 桶裁剪/缓存/取消；语音状态版本化；AI 文本批量更新；固定最低支持设备性能基准；权限状态与 VoiceOver/动态字体/点击区/横竖屏适配。
- 退出条件：取消/重启/后台/权限/内存压力下无泄漏会话；首候选与长流延迟达预算；关键无障碍项可审计结果。

### 阶段 5：发布、运营与证据闸门

- 目标：把正确性转成当前提交、远端部署、备份、可安装发布物的证据。
- 交付：PR required checks、固定 XcodeGen/Wrangler、ref allow-list；远端 staging 真实 app contract、双入口 canary、版本/迁移 provenance；持久化 SQLite/D1 备份与恢复演练 RPO/RTO；签名 IPA/App/appex entitlement、安装、SBOM 与许可闭环。
- 退出条件：当前提交 CI、远端合约、签名与安装、设备与无障碍、备份恢复均有可追溯证据；发布物可追到 commit/Worker version/D1 schema/IPA hash；失败时数据可恢复。

## 9. 已确认的优点

- `PrivacyGate` 已集中处理多个主要写入/网络动作，secure field/incognito/拒绝原因采用较保守规则；诊断拒绝记录不带输入正文。
- 本地持久化有原子写、文件保护、备份恢复、SQLite `integrity_check`、回滚恢复和多处有界缓存；`SyncEngine` 有页数/停滞游标/不可解密页熔断。
- 候选生成有异步代际丢弃、取消、输入快照和 bounded LRU 基础。
- 后端源码已有认证哈希、API key 哈希、Apple token 校验、CSP nonce、request ID、body/batch 上限与 admin fail-closed 方向。
- 测试体系覆盖 Node Worker、Python API/工具、Swift 共享逻辑、静态完整性和原型回归；本次实测 42 Node 测试、148 Python 测试（3 跳过）、92+66 引擎回归、静态完整性 271 文件/3 target 均通过。
- 产品文档已区分键盘完全访问、主 App 网络权限、无痕模式与主动 AI 请求；首次启用把离线基础输入放在登录和 AI 配置之前。

## 10. 本次审计未证明的事项

- 未运行 Swift/XCTest、Xcode build、模拟器/真机、签名安装、Wrangler/Miniflare 并发集成、网络故障注入或完整生产写入流程。
- 生产暴露已由本次纯 GET 探测确认（见 P0-1），但未做任何写入或利用测试；Pages 是否由独立部署、鉴权头是否被丢弃仍需受控验证。
- 同步竞态、语音取消、跨进程设置丢失均由源码建立可行交错，但未用 D1 barrier、真机生命周期或双进程测试重现实际频率。
- 位置、CLGeocoder/MapKit、非设备端 Apple 语音的实际网络接收方，以及自定义 scheme 冲突/深链后台行为尚未通过设备抓包确认。
- 未证明所有用户数据、备份、日志、relay 记录在“全部导出/删除”后的残留窗口。
- 未证明具体许可证条款已被违反；已确认的是构建实际使用的来源多于集中声明清单。
- Python 原型延迟（约 3.2ms p50 / 40.9ms p95 / 62.6ms max，329 条合成语料）不代表 iOS 键盘性能。

## 11. 审计执行记录

- 原始工作流：9 条审计线 + 反证复核 + 完整性批评 + 综合；18 个智能体中 16 个完成，`audit:security` 与 `audit:input-experience` 因上下文过长失败。
- 重试 1：缩小范围后仍失败（安全线上下文过长、体验线 503）。
- 重试 2（微审计）：拆为 7 个受读取上限约束的微审计任务 + 7 个反证复核，14 个智能体全部完成，0 错误。
- 合并结果：原 7 条线 36 项发现 + 微审计 42 项发现；3 项被反证驳回（`IAE-04`、`INPUT-06`、`ops-F5`），其余确认/可能/未验证；最终归纳 25 项优先级（7 P0 / 12 P1 / 5 P2 / 1 P3），并补充输入法隐私与体验专项发现。
