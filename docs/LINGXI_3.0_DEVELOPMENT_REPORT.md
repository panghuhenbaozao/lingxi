# 灵犀输入法 · 持续发展与全面优化报告

- **文档版本**：1.0（2026-12-04）
- **初版基线**：`main` @ `0b7e857`，`MARKETING_VERSION = 7.1.0`
- **复核基线**：`main` @ `e1f1bbb`（2026-12-05），Waves 1-6 重构已合入
- **审计范围**：`App/`、`Keyboard/`、`Shared/`、`Tests/`、`Server/`、`CloudflareWorker/`、`Tools/`、`docs/`、`project.yml`、CI
- **作者立场**：本报告由工程侧独立完成，优先级与结论以可复现的代码事实为准；与既有审计（`docs/superpowers/reviews/2026-12-02-*.md`）冲突时，以当前代码为准，并在文中注明。
- **执行授权**：用户已授权全权设计与推进；本报告是唯一的路线依据，后续实施计划从本报告派生。

---

## 0. 执行摘要（一页读完）

### 0.1 一句话结论

灵犀的**离线输入内核与键盘手感已经达到可用甚至优秀水平**，真正的风险不在"能不能打"，而在**功能半径远超维护能力**：单体文件、双后端漂移、隐私承诺与实现边界、以及大量"声明存在但缺乏验证"的面。下一阶段不应再做加法，而应做**内核替换 + 产品收敛 + 单后端 + 隐私可证**四件事。

### 0.2 基线事实（可复核）

| 指标 | 当前值 | 说明 |
|---|---|---|
| Swift 代码量 | **84,551 行 / 167 个文件** | `find App Keyboard Shared Tests -name '*.swift' | xargs wc -l` |
| 键盘主控制器 | **4,857 行**（`Keyboard/KeyboardViewController.swift`） | 单文件 115 个 `private var`、112 个方法 |
| 最大 App 视图 | **2,478 行**（`App/Views/ClipboardPhrasesView.swift`） | 内含 12 个顶层 View 类型 |
| 最大共享服务 | **2,244 行**（`Shared/Services/CloudBackendClient.swift`） | 网络 + 加密 + 同步 + 账号混杂 |
| AI 客户端 | **2,748 行**（`Shared/AIClient.swift`） | 三协议 + 视觉 + 音频 + 重试 + 计费 |
| 单元测试 | **254 个 `func test*`**，其中 `Tests/LingxiTests.swift` 一个文件 92 个 | 单类 4,165 行 |
| 主词库 | **51 MB** `Keyboard/Resources/pinyin.sqlite` | Git 直接跟踪，未用 LFS |
| CI | GitHub Actions，macOS Intel runner，Xcode + XcodeGen | 无缓存、无 lint、无性能门禁 |
| 最低系统 | iOS 16.0，Swift 5 语言模式 | 未启用 Strict Concurrency |
| 后端 | Python 4,294 行 + Worker 1,196 行 | 双实现对等性靠人工维护 |

### 0.3 五条最重要的判断

1. **不要另起仓库做大爆炸重写。** 单人、主力开发环境是 Windows（无 Xcode）、254 个测试与现有模块边界强耦合。正确做法是**原地做内核替换（Strangler Fig）**：先立边界，再逐块换心；对外行为保持，内部 API 可以破坏。这比"Lingxi3.0 平行目录"风险低一个数量级，且几个月内能看到真实收益。
2. **产品必须收敛为一等公民 + 二等功能。** "最优秀的核心输入法"与"全能 AI 助手"不是并列关系：键盘是入口，AI 是入口之后的增值层。所有不服务于"更快更准更稳地输入"的功能，降级为二级入口或离线工具，不再占据首屏与顶栏。
3. **云端只保留一个生产后端：Cloudflare Worker + D1。** Worker 已覆盖 passkey、sync、relay、analytics、B2B、compliance 等 40+ 路由（`CloudflareWorker/src/worker.js:533-1160`），Python 端保留为**本地契约测试与自托管参考实现**，不再对外宣称"双后端生产部署"。这能一次性消除最大的文档漂移源。
4. **隐私从"文案承诺"升级为"可执行门禁"。** 定义威胁模型与数据流矩阵；所有出网调用收口到唯一网关；无痕模式用**存储层开关**而非视图层判断；在 CI 里加"零网络断言"测试。做不到的承诺要从 README 删除。
5. **先修信任，再谈体验。** 性能与 UI 的收益需要用户愿意继续用才成立。P0 顺序：隐私/数据安全 → 数据丢失风险 → 键盘启动与输入延迟 → 视觉与文案 → 新功能。

### 0.4 目标（8.0 达成时）

| 维度 | 指标 | 验收方式 |
|---|---|---|
| 响应 | 按键到候选刷新 P95 < **16 ms**；键盘冷启动 < **120 ms** | Signpost + XCTest measure |
| 内存 | 键盘扩展峰值 < **40 MB**；`didReceiveMemoryWarning` 后 < **25 MB** | Instruments Allocations / MetricKit |
| 稳定 | 崩溃率 < **0.05%** 会话；OOM 归零 | 本地诊断 + 用户回执 |
| 隐私 | 无痕/无完全访问下**出网请求数 = 0**；内容字段出网 = 0（除用户主动 AI） | 网关计数器 + CI 断言 |
| 质量 | 核心引擎回归 **100%**；新增模块单测覆盖 > **80%**；单文件 < **800 行** | CI 门禁 |
| 体验 | 首屏 3 秒内完成"试打"；全部主要操作 ≤ 3 次点击；VoiceOver 可完成输入 | 手工验收清单 |
| 文档 | README ≤ 150 行；功能声明与代码一一对应 | 文档-代码对照表 |

### 0.5 明确不做（Non-goals，本周期）

- 不上架 App Store，不引入付费/订阅/账号体系扩张。
- 不做多租户 SaaS、不做 B2B 控制台的产品化（代码保留，不投入体验）。
- 不在本周期内做端侧大语言模型（先做端侧**小模型**：纠错重排、语气分类）。
- 不追求"功能数量对等"；允许删除/合并入口。
- 不做平行重写仓库；不做跨平台（macOS/Android）。

### 0.6 2026-12-05 复核更新（Waves 1-6 合入后）

**规模变化**：Swift 84,551 行 / 167 文件 → **88,840 行 / 219 文件**；测试 254 → **302** 个；CI 在 `e1f1bbb` 的 Run 104 **已恢复绿灯**（此前 97-103 连续失败，均为编译/单测回归，已逐条修复）。

**已落地（与本报告对应）**：

- 键盘主文件 4,857 → 1,298 行，拆为 7 个 extension + `KeyboardPanelRegistry`；`KeyboardCompositionState`、`CandidateService`（代际丢弃 + 32 条 LRU）、`KeyboardSessionHabitBuffer` 已抽取。
- `AppState` 设置/主题/AI 配置改为 350ms 去抖 + 前后台/切页 flush；`Shared/Debouncer.swift`。
- `PrivacyGate` + 无痕六路径接入 + 500 条拒绝审计；`NetworkAuditTracker` 本地出网计数；`Redactor`。
- `SchemaMigrationEngine`（设置 schema v2、迁移前备份、safeMode 状态）。
- `AIClient` 2,748 → 1,756 行（拆出 ModelDiscovery/Parsers/Payloads/Types）；`CloudBackendClient` 2,244 → 1,470 行（拆出 `CloudBackendConfig`、`TypingHabitTracker`）。
- 单后端：Worker 5.2.0 为生产，Python 降为契约参考；`docs/api/contract.json` + 双实现契约测试；两个后端的分析上报都改为**未授权 403 CONSENT_REQUIRED**。
- CI：Guardrails 脚本、45 分钟超时、DerivedData 缓存、IPA 体积门禁、SHA256；`Tools/ci_guardrails.py` 接入。
- ATS：两个 target 移除 `NSAllowsArbitraryLoads`；`PrivacyZeroNetworkTests`、测试拆分（Engine/Privacy/Storage/Product）。
- 文档：README 130 行、DESIGN 令牌对齐代码、Changelog 迁出、PRIVACY/SECURITY/CONTRIBUTING/CHANGELOG 建立。

**复核新增/仍开放的问题**（按严重度）：

1. **P0 线上后端仍是旧版且管理看板匿名可读**：两个生产域名的 `/api/v1/health` 仍是 5.1.4 且返回 users/syncRecords/habitEvents 等计数；`/api/v1/dashboard/overview` 返回 HTTP 200。源码 5.2.0 已 fail-closed，但**未部署**。新增 `Tools/probe_backend.py`（只读）与 `docs/DEPLOY_BACKEND.md`。这是当前唯一会直接伤害用户信任的线上问题。
2. **P1 键盘控制器仍是"一个类、多个文件"**：主文件缩小了，但 `KeyboardViewController*.swift` 合计 5,114 行、状态仍集中在同一对象；`HostAdapter` / `InputPipeline` / `CandidateCoordinator` 尚未按报告拆分。收益是编译与阅读，尚未获得可测试边界。
3. **P1 设置 safeMode 只提示不阻断**：`SchemaMigrationEngine` 检测到"更高版本"时返回 `.safeMode`，但 `AppState` 仅展示错误，`persistSettingsNow` 仍会写盘，可能把新版本文件覆盖成旧 schema。需加只读标志或写盘前检查。
4. **P1 密码轮换仍可能丢服务端独有数据**：`changePasswordAndRotateKey` 重置账本后用新盐重推本地数据；但 `pull` 对无法解密的新密钥旧密文返回 nil 并推进游标，服务端独有记录会被静默跳过。需要"旧钥全量拉取 → 重加密 → 推送 → 再轮换"或至少阻止游标前进并告警。
5. **P1 ATS 移除与 HTTP 远程 AI 地址冲突**：编辑器仍允许 `http://` 远程地址（只提示明文），但 iOS 会直接拦截。应改为远程仅允许 https（局域网 http 保留），或在表单明确"iOS 会阻止"。
6. **P2 零网络测试是"计数器为 0"，不是真正的网络拦截**：`ZeroNetworkSpyURLProtocol` 只注入测试自己的 session；`NetworkAuditTracker` 依赖各调用点主动记账。文案不能据此宣称"已证明零网络"。
7. **P2 异步候选窗口（raw ≥ 8）内直接点候选不会先 `ensureCandidatesFreshBeforeCommit`**：可能提交上一次输入的候选；空格/回车路径已处理，候选条点击路径未处理。
8. **P2 `UserLexicon.learn` 改为主线程 `queue.sync`，且 `lookup` 会同步 flush 待写批次**：极端情况下（App 同时写共享库）可让按键等待 `busy_timeout` 150ms。建议保留批量合并，但把 flush 从读路径移走或用内存叠加读。
9. **P2 ChinaDirect IPv4 通道未设置显式 TLS verify block**：以 IP 作为 endpoint、以域名作 SNI，默认校验可能按 IP 验证主机名而失败；需真机验证或补 `sec_protocol_options_set_verify_block`（按 `host` 评估），否则这条兜底通道可能从未生效。
10. **P2 大测试文件**：`FlagshipFeatureTests.swift` 1,622 行、`V5FeatureTests.swift` 1,194 行，仍高于 400 行/Suite 的目标；`L10n` 仅 2 处调用，脚手架尚未铺开。

**结论**：Waves 1-6 把报告里"基础设施"一层基本做完了，CI 也重新变绿；下一阶段的瓶颈从"没有抽象"变成"抽象尚未收口 + 线上未部署"。先部署后端并补 safeMode/轮换两个数据安全口子，再继续拆控制器，收益最大。

---

## 1. 现状体检

### 1.1 真正做得好的部分（应保留并放大）

1. **输入内核的工程密度高。** `PinyinEngine` 有缓存上限（56 桶 / 12,000 行，`PinyinEngine.swift:66-67`）、递归锁保护只读语句、内存警告释放（`:227-241`）、固定语句复用（`:181-216`）。这在个人项目里属于少见的质量。
2. **回归测试是真金白银。** 92 个引擎/产品测试 + WowType 官方 `regress.tsv` 66 条 + Python 契约测试，CI 每次跑通才出 IPA。这是后续重构的安全网。
3. **设计系统方向正确。** `Shared/DesignTokens.swift` 已是动态色 + 语义令牌；`App/Views/LingxiComponents.swift` 的 `LXCard/LXGroupCard/LXCleanRow/LXEmptyState` 足以支撑 90% 页面。问题不是"没有系统"，而是"系统外还有 108 处硬编码圆角、88 处固定字号"。
4. **失败关闭的安全姿态。** 管理接口在未配置 `LINGXI_ADMIN_TOKEN` 时返回 503（`Server/lingxi_server.py:2461-2470`），Worker 同样 fail-closed（`worker.js:280-289`）。这个原则应推广到所有隐私开关。
5. **隐私产品化的意图领先于多数同类。** 无痕模式、草稿黑匣子、净链、发前冷静室等，都是"离线也能给用户价值"的正确方向。问题在实现边界，不在方向。

### 1.2 结构性债务清单（按危害排序）

| # | 债务 | 证据 | 危害 | 处置 |
|---|---|---|---|---|
| D1 | 键盘控制器上帝对象 | `KeyboardViewController.swift` 4,857 行；`recomputeCandidates` 单函数约 200 行（`:3086-3289`） | 任何改动都可能影响输入主链路；无法单测 | 拆为 6 个协作对象（见 §4.2） |
| D2 | 双后端语义漂移 | Python 4,294 行 vs Worker 1,196 行；既有审计已发现路由/错误码漂移 | 用户与文档都不知道"哪个是真的" | 收敛为 Worker 唯一生产端 |
| D3 | 隐私判断分散在视图层 | 无痕判断散布于键盘/统计/AI/剪贴板；既有审计确认多条泄漏路径 | 承诺不可证明 | 单一 `PrivacyGate` + 存储层开关 |
| D4 | 巨型 SwiftUI 视图 | 50 个 App 视图文件中 9 个 > 800 行；`ClipboardPhrasesView` 2,478 行含 11 个顶层类型 | 编译慢、预览慢、状态难推理 | 按路由/子域拆文件 |
| D5 | 测试集中在一个类 | `Tests/LingxiTests.swift` 4,165 行 / 92 测试 | 并行度低、失败定位慢、冲突频繁 | 按引擎/功能拆 8-10 个 Suite |
| D6 | 设置保存同步落盘 | `AppState.settings.didSet` 直接 `settings.save()`（`AppState.swift:10-31`）；`LingxiSettings.save` 走 JSON + 原子写 + Darwin 通知 | 滑杆/打字开关高频写盘，主线程抖动 | 去抖 300ms + 合并写 + 后台队列 |
| D7 | ATS 全开 | `project.yml` 两目标均 `NSAllowsArbitraryLoads: true` | 安全审计红灯；中间人风险 | 默认关，按用户自定义域名白名单降级 |
| D8 | 键盘无动态字体/VoiceOver | `Keyboard/` 中 `UIFontMetrics` 0 处、`isAccessibilityElement` 1 处 | 无障碍不可用；长辈模式只是放大字号 | 键帽无障碍化 + Dynamic Type |
| D9 | iPad 名义支持、实际未适配 | `TARGETED_DEVICE_FAMILY: "1,2"`，App 内 `horizontalSizeClass` 0 处 | 大屏拉伸、分屏异常 | 要么适配，要么明确仅 iPhone |
| D10 | 文档与实现脱节 | README 功能墙 124 行；DESIGN.md 变更日志 56KB 混在产品规范里；既有审计已列 6 条漂移 | 新用户/贡献者被误导 | 文档分层与"声明-代码"对照 |
| D11 | 51MB 词库在 Git 主库 | `Keyboard/Resources/pinyin.sqlite` 被跟踪 | 克隆慢、diff 不可读、仓库膨胀 | 评估 Git LFS 或构建期生成 |
| D12 | 缺少统一网络出口 | `AIClient`、`CloudBackendClient`、`ClipboardRelay`、`ScreenshotVision` 各自建 `URLSession` | 无法统计出网、无法统一脱敏/超时/重试 | `NetworkGateway` 单点收口 |

### 1.3 风险地图（产品 × 工程 × 信任）

```
用户信任
   ▲
   │  [隐私文案 vs 实现]      [数据丢失/迁移]
   │        ●                      ●
   │                 [键盘卡顿/OOM]
   │                        ●
   │  [功能找不到]   [AI 失败无解释]
   │        ●              ●
   └──────────────────────────────────► 时间
        现在        3 个月        6 个月
```

- **短期最痛**：用户升级后配置丢失、键盘偶发卡顿、AI 报错只有"失败"。
- **中期最痛**：功能越多越找不到；文档说的和做的不一致。
- **长期最痛**：没有可验证的隐私与质量门禁，口碑建立在不可复现的声明上。

### 1.4 与既有审计的关系

`docs/superpowers/reviews/2026-12-02-feature-truth-audit.md` 已列出 12 个 P0/P1 真实缺陷（密码轮换锁死、密文覆盖本地 JSON、FaceID 共用账号、明文词库上传、接力 SSE 死循环、无痕泄漏、LAN 假成功、截屏路由绕过、备份幻影文件、社区词库删除、双后端漂移、话术 Tab 隐藏等）。本报告**不重复逐条复述**，而是在路线图 Phase 0 把它们作为"发布阻断项"逐条关闭，并把"为什么会产生这类问题"上升为架构约束（单一网关、单一后端、单一隐私门禁、声明-代码对照）。

> 说明：既有审计基于 2026-12-02 代码；近期提交已修复部分项（如 LZFSE、admin fail-closed）。Phase 0 开始前必须先跑一遍"复现清单"，只修仍然存在的项，避免重复劳动。

---

## 2. 产品定位与信息架构

### 2.1 定位：一座房子，不是两个商场

灵犀不是"输入法 + AI 平台"两个产品拼在一起，而是：

```
地基层：离线、稳定、低延迟的输入（不需要登录/网络/完全访问）
居住层：短语、剪贴板、名片、草稿、个人词库（本地效率）
服务层：AI 写作 / 翻译 / 识图 / 语音（用户主动调用，按任务进入）
```

对外一句话（建议用于 README 首屏与 App Store 外的所有介绍）：

> **灵犀：一个把隐私当默认值的离线中文输入法。AI 需要你叫它时才出现。**

这句话同时解决三个问题：说清是什么（输入法）、说清差异（离线/隐私）、说清 AI 的位置（按需）。

### 2.2 信息架构：保留 5 Tab，重排入口

保留 Tab 索引（URL/Siri 回调依赖，见 `DESIGN.md` §2），但每个 Tab 的"第一屏任务"必须唯一：

| Tab | 第一屏唯一任务 | 首屏只允许出现 | 下沉到二级 |
|---|---|---|---|
| 键盘 | **3 秒内完成一次试打** | 试打区、启用引导、配置交接状态 | 手感微调、方案切换、统计入口 |
| 外观 | **选一个主题并看到真实键帽** | 主题预设网格 + 实时预览 | 颜色逐项编辑、壁纸、社区分享 |
| 助手 | **填一个 Key 或确认当前 AI** | 当前 AI 卡、服务列表、添加服务 | 10 个工作室、圆桌、流水线、记忆库 |
| 常用 | **找到刚复制的内容** | 剪贴板列表 + 搜索 | 短语、名片、草稿、话术、工具 |
| 设置 | **找到某一项设置** | 搜索框 + 8 个分组入口 | 诊断、备份、迁移、关于 |

**硬规则（写进 DESIGN.md）：**

1. 首屏不出现超过 **2 个**"解释性长段落"；说明文字统一放 `LXEmptyState` 或帮助页。
2. 首屏不出现"统计数字墙"。统计只在用户进入统计页后出现。
3. 任何"高级能力"必须有且只有一个入口；不允许同一功能在 3 个地方各有一个按钮（当前 AI 相关入口至少 4 处）。
4. 任何新功能上线前必须回答："它在哪个 Tab 的第一屏？如果不在，它属于哪个二级入口？"答不出就不上线。

### 2.3 功能收敛：从"数量"转为"路径"

当前 AI 目录有 25 个视图文件（`App/Views/AI/`），用户无法建立心智模型。建议归并为 **4 个任务域**，视图可以保留，但入口只暴露 4 个：

| 任务域 | 吸收的现有入口 | 用户语言 |
|---|---|---|
| **写** | 写作工作室、语气微调、发前冷静室、离线质检、提示词工坊 | "帮我把这段话写好" |
| **译** | 翻译工作室、边打边译、语言切换 | "翻译" |
| **读** | 截屏识图、语音转写、知识卡、文风 DNA | "看懂/听懂" |
| **问** | 多模型圆桌、参数化指令、流水线、记忆库/图谱、自动托管 | "让 AI 帮我决定/记住" |

每个域的第一个页面只做一件事：**选输入 → 选动作 → 看结果**。参数、模型、温度、预算全部折叠在"高级"里，默认值必须可用。

### 2.4 首次运行（First Run）：把"配置"变成"完成一次输入"

现状：首页同时出现签名提醒、语音引擎横幅、配置交接卡、试打卡、工具入口，信息密度过高（`HomeTestView.swift:24-52`）。

建议流程（4 步，可跳过）：

1. **添加键盘**：一张系统设置路径图 + "我已添加"按钮；检测不到时只保留这一张卡。
2. **打一句**：预置一句话（如"今天天气不错"），让用户用灵犀打出来；成功即庆祝，不成功给"哪里卡住"的三个选项。
3. **选一个顺手的样子**：3 个主题缩略图（不是 20 个）。
4. **可选：连接 AI**：一个"以后再说"与一个"现在填 Key"；填 Key 页只保留服务商、Key、模型三项。

验收：新用户从打开 App 到完成第一次键盘输入 ≤ **90 秒**；中途退出可恢复。

### 2.5 文案系统（Content Design）

#### 2.5.1 术语表（强制统一）

| 概念 | 唯一叫法 | 禁止叫法 |
|---|---|---|
| 用户配置的大模型服务 | **AI 服务** | 渠道、接口、供应商、API |
| 服务下的具体模型 | **模型** | 引擎、版本 |
| 键盘内的 AI 功能页 | **AI 助手** | 智能面板、AI 面板（文案层） |
| 本地词库学习 | **输入习惯** | 学习、训练、画像 |
| 端到端加密同步 | **加密同步** | 云同步（在隐私语境下） |
| 无痕 | **无痕模式** | 隐私模式、隐身模式 |
| 隔离沙盒下的数据带回 | **配置交接** | 同步、传输、桥接 |

#### 2.5.2 文案规则

1. **按钮说动作，不说状态**："保存并交接"优于"确定"；"删除这条短语"优于"删除"。
2. **错误说三件事**：发生了什么、数据是否安全、下一步做什么。
   - 反例："保存失败，请稍后重试。"
   - 正例："设置没有保存成功，原设置仍然有效。请检查存储空间后重试。"
3. **隐私文案只写可验证的事实**。禁止"绝不""100%""军事级"等无法证明的词；改为具体机制："未开启完全访问时，键盘不会发起网络请求。"
4. **不用恐吓式营销**。"你的隐私正在被窥探"这类句式一律删除。
5. **中文标点统一**：正文用全角，代码/URL/路径用半角；省略号用"…"，不用"..."；破折号用"——"。
6. **数字与单位**：`1,024` 千分位；时间用"3 秒"而非"3s"（技术日志除外）。

#### 2.5.3 需要重写的三类文案（示例）

| 场景 | 现状（示例） | 建议 |
|---|---|---|
| 无痕模式说明 | 长段落罗列 5 个"零" | "开启后：不学习、不统计、不留草稿、不记剪贴板、不保存 AI 对话。关闭后恢复。" |
| AI 失败 | "请求失败" | "DeepSeek 返回 402（余额不足）。已尝试备用服务，均未成功。检查余额或换一个服务。" |
| 配置交接 | 多段解释 + 回执 | 三步条："1 复制配置 → 2 粘贴到键盘 → 3 回 App 确认"；每步一个状态点 |

### 2.6 文档体系重构（Content Architecture）

当前问题：README 是功能墙（124 行、单段 900+ 字）；DESIGN.md 把 56KB 变更日志塞进设计规范；`docs/` 下 8 份验收文档命名与用途不统一；没有 CHANGELOG/SECURITY/PRIVACY/CONTRIBUTING。

目标结构：

```
README.md                  ≤150 行：是什么 / 隐私边界 / 安装 / 截图 / 文档索引
CHANGELOG.md               人类可读的版本历史（从 DESIGN.md 迁移）
SECURITY.md                威胁模型、报告渠道、支持的版本
PRIVACY.md                 数据流矩阵：什么数据、何时、去哪、如何关闭
CONTRIBUTING.md            构建、测试、代码风格、提交规范
ROADMAP.md                 本报告的公开精简版（只放用户关心的）
DESIGN.md                  只保留：原则 / 令牌 / 组件 / 交互规则 / 验收清单
ARCHITECTURE.md            模块图、数据流、单后端说明、关键 ADR 链接
docs/features/*.md         每个大功能一页（是什么/怎么用/边界/不支持什么）
docs/adr/NNNN-*.md         架构决策记录（现有 0001 保留）
docs/validation/*.md       验收记录（把现有 8 份归档并统一模板）
```

**文档门禁（CI 可做）**：

- README 行数 > 150 → 失败。
- `DESIGN.md` 中出现 "Changelog" 段落 → 失败（应迁至 CHANGELOG）。
- 任一 `docs/features/*.md` 声明的开关名在代码中不存在 → 失败（脚本 grep）。
- PR 模板勾选："我更新了受影响的文档 / 不需要更新，因为……"

### 2.7 本地化（为未来留门，不在本期全量翻译）

- 现状：界面字符串全部硬编码中文；`developmentLanguage: zh-Hans`。
- 本期做**脚手架**而非翻译：
  1. 新增 `Shared/L10n.swift`，提供 `L10n.tr("key", fallback:)`；新代码必须走它。
  2. 建立 `Localizable.xcstrings`（String Catalog），先只放 5 个高频页面（首页、设置、权限、AI 错误、键盘顶栏）。
  3. 键盘文案单独 key 前缀 `kb.`，因为扩展与主 App 共享 bundle 策略不同。
  4. 加伪语言（Double Length）截图测试，提前发现截断。
- 不在本期做英文完整翻译；但**所有新增文案必须可本地化**，避免二次返工。

---

## 3. 视觉与交互设计

### 3.1 设计系统：从"有令牌"到"只能用令牌"

现状：`DesignTokens.swift` 定义了色板/圆角/间距，但全仓仍有 **108 处硬编码 `cornerRadius`**、**88 处 `.font(.system(size:))`**、**59 处固定 `frame(width/height)`**。令牌存在，但没有约束力。

#### 3.1.1 令牌补全（先补齐缺口，再谈风格）

```swift
// Shared/DesignTokens.swift 建议新增
enum Design {
    enum TypeScale {            // 对应系统 Dynamic Type
        static let display  = Font.largeTitle.weight(.bold)
        static let title    = Font.title2.weight(.bold)
        static let headline = Font.headline
        static let body     = Font.body
        static let callout  = Font.callout
        static let footnote = Font.footnote
        static let caption  = Font.caption
        static let mono     = Font.system(.body, design: .monospaced)
    }
    enum Motion {
        static let press     = Animation.spring(response: 0.18, dampingFraction: 0.86)
        static let appear    = Animation.spring(response: 0.32, dampingFraction: 0.88)
        static let toast     = Animation.easeOut(duration: 0.22)
        static let reduceMotionScale: Double = 0     // 读 accessibilityReduceMotion
    }
    enum Elevation {
        static let card = (radius: CGFloat(10), y: CGFloat(3), opacity: 0.035)
        static let floating = (radius: CGFloat(16), y: CGFloat(6), opacity: 0.06)
    }
    enum HitTarget {
        static let minimum: CGFloat = 44   // HIG
    }
}
```

**硬规则：**

- App 层禁止出现 `.font(.system(size:`；全部改用 `Design.TypeScale` 或语义字体（`.headline` 等）。例外：纯装饰性图标（如 `LXIconTile` 内部比例）可保留，但必须注释 `// decorative`。
- 圆角只用 `Design.Radius` 四档（card 18 / small 12 / input 10 / full）。新增数值必须在 DESIGN.md 登记。
- 间距只用 4/8/12/16/20/24/32；禁止 6/10/14/18 等"手感值"。

#### 3.1.2 DESIGN.md 与代码对齐

当前 DESIGN.md 的令牌表（页面 `#FFFFFF`/`#161618` 等）与 `DesignTokens.swift`（page `#F4F5F7`/`#000000`，canvas `#FFFFFF`/`#1C1C1E`）不一致。处理：

1. 以代码为准，更新 DESIGN.md 表格。
2. 增加"令牌变更需同时改代码 + 文档 + 截图"的 PR 检查项。
3. 删除 DESIGN.md 中所有历史 Changelog（迁 `CHANGELOG.md`），规范只描述"现在"。

### 3.2 字体与 Dynamic Type

- App 正文全部使用语义字体（`.body/.subheadline/.footnote`），已大体做到；**键盘没有**。
- 键盘键帽字体建议：
  - 主标签：`UIFontMetrics(forTextStyle: .title3).scaledFont(for: base, maximumPointSize: ...)`，但键帽尺寸固定，缩放上限设为 **1.15×**，避免溢出；长辈模式直接走独立字号档（22pt）。
  - 候选栏：支持系统字号到 **1.3×**，超长候选改为横向滚动而非缩字。
- 增加"**大字体快照测试**"：用 `UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)` 截图 6 个关键页面，人工验收截断。

### 3.3 深色模式与键盘主题

- App 已有动态色；需补：
  1. 纯黑背景上的卡片描边 `#38383A` 对比度不足，建议 hairline 深色提到 `#3A3A3E`，并对 `LXCard` 阴影改为 0（深色下阴影不可见且浪费性能）。
  2. 深色下强调色 `#5B82FF` 与白字对比度约 **3.9:1**，低于正文 4.5:1；按钮文字改用 `Design.Palette.actionText(on:)`（已有实现，但仅部分组件使用）。全仓审计所有 `foregroundStyle(.white)` on accent。
- 键盘固定白底（`keyboardCanvas`）是产品决定，但需处理：
  - 深色宿主 App 中白键盘的"亮度突刺"；建议提供"跟随系统深色"选项（默认关），并在 ThemeStudio 明示。
  - 背景图主题在深色下必须自动加 35%-50% 黑色蒙层，保证键帽文字对比度；当前 `KeyboardBackdropView` 是否统一处理需实测。

### 3.4 动效与触感

- **原则**：输入链路上的动效只允许"即时反馈"，不允许"入场动画"。
  - 键帽按下：缩放 0.96 + 高亮，时长 **80ms**，松手 120ms 回弹；不阻塞上屏。
  - 候选切换：不做整条淡入，只做选中态滑动。
  - 面板切换：120ms 交叉淡入；`reduceMotion` 时改为无动画。
- **触感分级**（`KeyboardVibrator`/`FeedbackManager`）：
  - 轻触按键：`.selection`；候选上屏：`.light`；删除到底：`.rigid`；错误/风控：`.warning`。
  - 提供"触感强度"三档（关/轻/标准），并确保关闭后**零** Taptic 调用（省电）。
- **禁止**：键盘弹出时的整体缩放/弹簧；这会让"键入"感觉延迟。

### 3.5 无障碍（Accessibility）：本期必须补齐的硬缺口

Apple 对第三方键盘的无障碍有明确预期。当前键盘几乎不可被 VoiceOver 使用（`isAccessibilityElement` 仅 1 处）。

#### 3.5.1 键帽

- 每个 `KeyCapView` 设置：
  - `isAccessibilityElement = true`
  - `accessibilityLabel`：字符/功能名（"删除"、"空格"、"切换到数字"、"A，大写"）
  - `accessibilityTraits = .keyboardKey`（iOS 16 可用）
  - `accessibilityHint`：仅对非显然按键提供（"上滑输入 1"）
- 候选栏：每个候选是按钮，`label` 为词 + 拼音；朗读上屏用 `UIAccessibility.post(notification: .announcement, argument: "已输入 你好")`（仅当"朗读候选"开启）。
- 焦点顺序：按视觉行优先，使用 `accessibilityElements` 数组显式排序；避免 VoiceOver 按 subview 顺序跳。
- 键盘切换地球键必须可聚焦且可双击触发 `handleInputModeList`。

#### 3.5.2 App

- 所有图表（统计热力图、用量曲线）必须有 `accessibilityChartDescriptor` 或等价文字表；现有统计页已有明细表（`DESIGN.md` 要求），需逐页核对。
- 所有仅用颜色表达的状态（余额、连接、预算）增加图标 + 文字。
- 支持"减弱动态效果"与"增强对比度"：`@Environment(\.accessibilityReduceMotion)`、`@Environment(\.colorSchemeContrast)`。
- 触控目标最小 44×44：审计 `LXTag`（高 22）、`LXRemovableChip`（高 32）、工具栏小图标；给它们加 `.contentShape` + 外层 padding，或改为 44 高。

### 3.6 逐屏改进清单

#### 3.6.1 键盘 Tab（`HomeTestView`）

| 问题 | 改法 |
|---|---|
| 顶部可能同时出现语音横幅 + 签名横幅 + 配置交接卡 | 同屏最多 1 条横幅，按优先级：签名过期 > 键盘未启用 > 配置未交接 > 语音状态；其余折叠为"查看全部状态" |
| 试打区没有"下一步" | 试打完成（≥10 字）后出现一个轻量提示："去外观挑个主题" / "添加 AI 服务"（二选一，可关闭） |
| 统计入口与"常用"重复 | 统计只保留在键盘 Tab 的"今天/本周/连续"小条，点入统计页；常用 Tab 不放统计 |
| 介绍文案 2 行 + 徽章 1 行 | 保留 1 行主标题 + 1 行副标题；方案/布局徽章移到试打区下方 |

#### 3.6.2 外观 Tab（`ThemeStudioView`）

- 首屏只保留：**当前主题卡 + 预设网格（2 列）+ "高级定制"入口**。
- 预设卡上的"5 个假键帽"改为真实 `ResolvedTheme` 渲染的小键盘缩略图（当前已是伪键帽，但颜色与真实键帽有偏差，需统一渲染函数）。
- 颜色编辑器：把 30+ 颜色项分成 3 组（键帽 / 背景 / 文字），每组默认折叠；只暴露 6 个"最常改"的颜色。
- 壁纸选择：增加"同一图片在深/浅色下的自动蒙层"预览，避免用户选完发现看不清字。
- "社区分享"下沉到高级；默认不请求网络。

#### 3.6.3 助手 Tab（`AISettingsView`）

- 当前 AI 卡：只显示服务名、模型名、连接状态（绿点 + 文字）、一个"切换"按钮。删除卡内多余说明。
- 服务列表：每行 = 图标 + 名称 + 模型数 + 状态；长按菜单（设为当前 / 编辑 / 删除）；点击进入编辑。
- "按任务选模型"保持独立入口，但默认折叠"26 项"为"已单独指定 3 项"。
- 10 个工作室入口改为 4 个任务域（见 §2.3），每个域一屏，内部再用分段控件切换工具。
- 错误提示统一走 `AIErrorPresenter`：错误码 → 人话 + 建议动作（重试 / 换服务 / 检查余额 / 检查地址）。

#### 3.6.4 常用 Tab（`ClipboardPhrasesView`）

- 顶部三段控件（剪贴板/常用短语/工具）保留，但"工具"内再分 4 组：**速填 / 草稿 / 话术 / 更多**；不要 6 宫格大图标墙。
- 剪贴板卡片：默认 2 行摘要 + 类型图标 + 时间；操作（复制/净链/钉住/删除）放在左滑与长按菜单，不在卡片上排 5 个按钮。
- 搜索：全局搜索框固定在导航栏下方，可搜剪贴板、短语、名片、草稿（现在分散在各自页面）。
- 大批量操作：支持多选后"合并为上屏段落"（已有能力），补一个"全选今天"。

#### 3.6.5 设置 Tab（`DictionarySettingsView`）

- 顶部搜索框：输入即过滤所有设置项（现在只有任务目录）。
- 8 个分组：**输入 / 外观 / 隐私与权限 / AI 与模型 / 数据与备份 / 键盘与系统 / 诊断 / 关于**。
- 每行右侧只放"当前值"（短），详细说明放行下方 footnote 或详情页。
- 危险操作（清除数据、删除账号、重置主题）统一红色 + 二次确认 + 说明影响范围。

#### 3.6.6 键盘内部

- 顶栏（`TopToolbarView`）现状 1,399 行、按钮多；建议：
  - 默认只显示 **5 个**：AI、剪贴板、翻译、编辑台、更多。
  - "更多"是半屏 sheet，承载其余 15+ 功能；支持用户自定义 5 个常用。
  - 顶栏高度固定 44，候选栏独立一行；不要在候选栏里塞功能按钮。
- 候选栏：
  - 首选词永远在最左且宽度自适应；第 2-5 位等宽；超出横向滚动。
  - 长按候选 = 查看拼音/编码 + 删除学习 + 固定到首位（现在只有部分）。
  - 展开候选：网格 6 列 × 3 行，首屏不滚动；搜索框可选。
- AI 面板（`AIAssistantPanelView` 2,100 行）：
  - 首屏只有：输入摘要（可折叠）+ 6 个动作（润色/更短/更正式/翻译/续写/自定义）+ 结果区。
  - 模型切换放在顶部右侧一个小胶囊，不在首屏展开完整服务列表。
  - 生成中：只显示"停止"与已生成文本；不要同时显示 5 个禁用按钮。
  - 失败：显示原因 + "换服务重试" + "复制原文"。
- 语音面板：明确两种模式（键盘内 WebAudio / 宿主 App 后台引擎），用一行小字说明当前模式与限制；录音时显示波形 + 计时 + 取消。
- 截屏识图：先给"最近一张截屏"缩略图 + "识别"按钮；不要一进面板就请求相册权限。

### 3.7 SwiftUI 性能与稳定性清单（App 层）

1. **列表用 `LazyVStack`/`List`，避免 `ScrollView + VStack + ForEach(大数组)`**：审计统计页、用量页、剪贴板历史。
2. **`ForEach` 的 id 必须稳定**：禁止 `id: \.self` 用于可能重复的字符串（候选、剪贴板文本）。
3. **重计算移出 body**：`body` 内禁止排序/过滤/日期格式化；用 `@State` + `.task` 或缓存的 ViewModel。
4. **`@Published` 拆分**：`AppState` 是单一巨型 `ObservableObject`（50 个 `@Published`），任何字段变化都会让所有订阅视图重算。按域拆为 `SettingsStore`、`AIStore`、`ClipboardStore`、`StatsStore`、`AccountStore`，用 `@EnvironmentObject` 分别注入；迁移期可保留 `AppState` 作为门面。
5. **图片降采样**：头像、壁纸、截屏预览统一走 `ImageDownsampler`（最大 1024px），禁止直接 `UIImage(data:)` 放进 SwiftUI。
6. **避免嵌套滚动**：剪贴板与工具页存在 `ScrollView` 内再 `ScrollView(.horizontal)`，横向滚动会抢手势；改为 `LazyHStack` + `scrollTargetBehavior`（iOS 17）或固定行。
7. **减少阴影**：`LXCard` 每张卡都加 shadow，长列表滚动掉帧；非浮动卡片改用 0.5pt 描边，不加阴影。
8. **`onChange` 去抖**：搜索、滑杆、文本输入统一 200-300ms 去抖。
9. **`sheet` 收敛**：`ContentView` 同时挂 7 个 sheet + 1 个 alert（`ContentView.swift:63-120`），容易出现"sheet 叠 sheet"；改为单一 `AppRoute` 枚举 + 一个 `.sheet(item:)`。
10. **启动路径**：`AppState.init` 同步恢复备份、读多个 JSON、加载统计；改为"最小可用状态先渲染，其余 `.task` 异步补齐"。

---

## 4. 技术架构重构（原地替换，不另起仓库）

### 4.1 模块与依赖规则

保持现有 3 个 target（`Lingxi` / `LingxiKeyboard` / `LingxiTests`）不变，先在**目录与协议**层建立边界，再逐块搬迁。最终目录：

```
Core/                 纯逻辑，无 UIKit/SwiftUI，可进 Tests
  Input/              PinyinEngine, Segmenter, UserLexicon, Reranker
  Privacy/            PrivacyGate, Redactor, AuditLog
  Model/              Settings, AIConfig, Theme 的纯数据层
Services/             有副作用，可依赖 Foundation/UIKit（但不得依赖 App 视图）
  Network/            NetworkGateway, BackendClient, AIProvider 适配器
  Storage/            SettingsStore, ClipboardStore, StatsStore, Vault
  Sync/               SyncEngine, Crypto, Relay
UI/                   仅视图与视图模型
  Keyboard/           KeyboardKit（UIKit）
  App/                SwiftUI
AppShell/             依赖注入、路由、生命周期
```

**依赖方向（CI 可用脚本检查 import/目录）：**

```
UI → Services → Core
AppShell → UI, Services, Core
Core 不得依赖 UIKit / SwiftUI / Services
Services 不得依赖 UI
```

落地方式（不打断现有构建）：

1. 新建目录，文件用 `git mv` 移动；`project.yml` 的 `sources` 按目录加入，不再全量 `Shared/**`。
2. 每次只移动一个模块，跑全量测试；移动后保留 `typealias` 兼容旧引用，下一阶段删除。
3. 新增代码必须落在目标目录；旧文件只减不增（CI 统计行数，超标失败）。

### 4.2 键盘控制器拆分（最高优先级）

`KeyboardViewController` 4,857 行、115 个状态字段。按"职责 + 变更原因"拆为 6 个对象，控制器只做装配与生命周期：

| 新对象 | 职责 | 从现有代码迁移 |
|---|---|---|
| `KeyboardCompositionState` | 纯状态：`rawComposing`、`englishComposing`、tokens、候选、shift、undo、引号状态 | 字段声明 `:235-305` |
| `CandidateCoordinator` | 候选计算与选择：`recomputeCandidates`、`selectCandidate`、`commitCandidate`、展开候选 | `:3086-3625` |
| `InputPipeline` | 按键 → 组合 → 上屏：`handleCharacterInput`、space/return/backspace、`insertFinalText` | `:2599-3050`, `:3640-3767` |
| `PanelCoordinator` | 面板挂载/切换/懒加载：`ActivePanel`、`mountSubpanelIfNeeded`、`switchToPanel` | `:83-93`, `:860-872`, `:4320-4425` |
| `HostAdapter` | 与 `UITextDocumentProxy` 的所有交互：上下文、marked text、选区、field 特征 | `:671-699`, `:705-786`, `:3913-3942` |
| `KeyboardChrome` | 顶栏/工具栏/主题/高度：`applyThemeAndSettings`、`refreshToolbar`、高度约束 | `:4426-4590`, `:1058-1107` |

拆分顺序（每步可独立提交、可回滚）：

1. **先抽纯状态**（无行为，只移动字段）：`KeyboardCompositionState`。风险最低。
2. **再抽 `HostAdapter`**：把所有 `textDocumentProxy` 访问收口，便于 Mock 测试。
3. **再抽 `CandidateCoordinator`**：它依赖 `engine`、`settings`、`HostAdapter`，通过协议注入。
4. **`PanelCoordinator`**：面板创建改为注册表（`PanelFactory`），删除 `hasCreatedXxx` 十个布尔。
5. **`KeyboardChrome`** 与 `InputPipeline` 最后拆。
6. 控制器最终目标 **< 800 行**，只保留：生命周期、依赖装配、事件转发。

**收益**：可对 `CandidateCoordinator` / `InputPipeline` 写单元测试（当前几乎无法测）；编译增量时间下降；未来协作冲突减少。

### 4.3 输入管线：从"同步重算"到"带代际的异步管线"

现状问题：

- 每次按键同步调用 `recomputeCandidates` → SQLite 查询 → 排序 → 刷新 UI，全部在主线程（`:3086`）。
- 快速连打时无法取消上一次计算；长输入（>8 音节）可能超过一帧。
- `recomputeCandidates` 内含 U 模式/T9/五笔/全拼/英文/Geo/Emoji/繁简 8 条分支，单函数约 200 行。

目标管线：

```
按键事件（主线程，<1ms）
  → 更新 CompositionState
  → 立即用"本地增量候选"刷新（缓存命中 / 首字母桶）
  → 发起异步精算任务（engine queue，带 generation）
  → generation 过期则丢弃
  → 主线程合并精算结果（diff 更新候选栏）
```

实现要点：

1. `CandidateRequest` 值类型：`raw`, `scheme`, `contextHash`, `generation`, `settingsSnapshot`。
2. `CandidateService` actor：内部串行队列 + 缓存；同一 generation 只保留最后一次。
3. UI 先显示 `instantCandidates`（来自上次缓存 / 前缀桶），200ms 内被精算结果替换；避免"空候选闪烁"。
4. 所有 `engine` 调用必须可取消：SQLite 查询无法中断，但可在结果返回后丢弃；更重的 Beam Search 增加 `Task.isCancelled` 检查点。
5. 每次按键打 signpost：`input.key`, `input.candidates.cache`, `input.candidates.compute`, `input.commit`；用 Instruments 验证 P95。
6. 首屏预热：`viewDidLoad` 只打开 DB + 加载首字母桶；`viewDidAppear` 后再预热常用词/大词库，避免冷启动阻塞（现有 `preloadEngine` 在 `viewDidLoad` 调 `DispatchQueue.global`，方向对，但需加预算与取消）。

### 4.4 设置与配置：去抖、版本化、可迁移

#### 4.4.1 去抖保存

现状：`AppState.settings.didSet` 每次变更 `save()`（JSON 编码 + 原子写 + Mach 通知），滑杆拖动会每秒写十几次（`AppState.swift:10-31`）。

改法：

```swift
final class SettingsStore: ObservableObject {
    @Published var settings: LingxiSettings { didSet { scheduleSave() } }
    private var saveWork: DispatchWorkItem?
    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = settings
        let work = DispatchWorkItem { Self.persist(snapshot) }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35, execute: work)
    }
    static func flush() { /* 前台切换/退出时同步落盘 */ }
}
```

- 关键节点强制 flush：进入后台、切换 Tab、点"完成"、键盘 `viewWillDisappear`。
- 落盘失败必须回滚 UI 并提示（现有逻辑保留）。
- Darwin 通知在 flush 后发一次，避免每 tick 通知键盘重载。

#### 4.4.2 版本化与迁移

- 所有持久化 JSON 增加 `schemaVersion`；`LingxiSettings` 已有大量 `decodeIfPresent` 兼容，但没有显式版本与迁移链。
- 新增 `Shared/Migrations.swift`：`migrate(from:to:)`，每次 schema 变更追加一步；迁移失败进入"安全模式"（只读 + 导出备份），绝不覆盖原文件。
- 备份包（`.lingxibak`）同样带 schemaVersion；恢复时先 dry-run 校验，再原子替换。

#### 4.4.3 配置交接

- 现状：`KeyboardConfigTransfer` + `SideloadConfigBridge` + 回执 + 剪贴板，路径多、状态多。
- 收敛为**一个状态机**：`idle → copied → delivered → confirmed / expired`；UI 只渲染状态机，不再各自推断。
- 交接内容分级：`settings`（不含密钥）/ `secrets`（AI Key）/ `content`（短语、名片、记忆）；允许用户只交接一部分。
- 大包走"系统粘贴按钮"，App 不主动读剪贴板（保留现有隐私原则）。

### 4.5 并发模型

- 现状：`DispatchQueue.global` 16 处、`asyncAfter` 21 处、`NSRecursiveLock` + `queue.sync` 多处；Swift 5 模式，无严格并发检查。
- 目标：
  1. 新代码一律 `async/await` + `actor`；UI 状态 `@MainActor`。
  2. 每个存储对象一个串行 actor/队列；禁止在 `queue.sync` 里回调主线程（`CloudBackendClient` 多处 `queue.sync`，需审计死锁风险）。
  3. 定时/延迟任务统一封装 `Debouncer` / `Throttler`，可取消；禁止裸 `asyncAfter`。
  4. 开启 `-strict-concurrency=targeted`（Swift 5.9+），逐步清零警告；不急于切 Swift 6 模式。
- 禁止事项：`DispatchQueue.main.sync`（当前无）、跨 actor 持有 `OpaquePointer`、在 `deinit` 里同步等待队列。

### 4.6 存储与引擎性能

#### 4.6.1 SQLite 策略（测量优先，不盲目分片）

- 51MB 文件本身不常驻内存；真正影响是 page cache 与 mmap。当前 `PRAGMA mmap_size = 0; cache_size = -1024`（1MB）（`PinyinEngine.swift:184`）。
- 建议：用 Instruments + `sqlite3_status` 实测后决定：
  - 冷启动查询 P95 > 5ms → 将 `cache_size` 提到 2-4MB 或启用 `mmap_size=64MB`（扩展内存受限，需实测）。
  - 若 page cache 压力大 → 再考虑按"核心词 / 扩展词 / 英文+五笔+拆字"拆 3 个 DB，用 `ATTACH` 或独立连接；**不要**按字母分片。
- 索引审计：`dict(abbr, lp)`、`dict(t9_abbr, lp)`、`en_dict(lower)`、`wubi(code)`、`chaizi(code)`、`strokes(code)`、`glide_dict(first_c,last_c,lp)`；用 `EXPLAIN QUERY PLAN` 确认无全表扫描。
- 写路径（`UserLexicon`）：批量学习用事务；`learn` 已异步，但每条一个事务；建议 200ms 合并一次批量 upsert。
- 迁移到 WAL 模式（用户库已用；系统只读库无需）。

#### 4.6.2 内存预算

| 模块 | 预算 | 措施 |
|---|---|---|
| SQLite page cache | 4 MB | PRAGMA 调整 |
| 查询缓存 | 3 MB | 12,000 行上限（已有） |
| 候选/UI 模型 | 4 MB | 只保留当前会话 |
| 图片（壁纸/头像/截图） | 8 MB | 降采样 + `NSCache` 上限 |
| AI 流式缓冲 | 2 MB | 超长截断 + 落盘 |
| 其他 | 8 MB | — |
| **合计目标** | **< 40 MB** | 内存警告时释放到 <25MB |

- 在 `didReceiveMemoryWarning` 中按模块释放（已有 `releaseMemory`，需接入所有缓存）。
- 增加"内存水位"日志：每次警告记录各模块占用（`task_info`），写本地诊断，不上传。

#### 4.6.3 引擎算法

- `PinyinSegmenter` 725 行，音节切分组合数随长度增长；已有 beam/剪枝，但需：
  - 对长度 > 16 的输入直接走"最长匹配 + 单音节兜底"，不做全组合。
  - 缓存 segmentations（按 raw+scheme），上限 64 条。
- Beam Search（`decodeSentenceBeam`）需加：最大状态数、时间预算（如 8ms）、超时降级到贪心。
- 纠错（4 路容错 + 邻键 + 鼻音）只在"结果不足或明显无效"时触发；阈值集中为常量表，便于回归调参。
- Geo/Emoji/繁简等后处理移出主查询，在 `CandidateCoordinator` 层合并，保持引擎纯粹。

### 4.7 AI 架构：从"巨型客户端"到"适配器 + 编排"

现状：`AIClient` 2,748 行，三协议、流式、视觉、音频、重试、计费、脱敏全在一起；`AIConfig` 831 行；`AIAssistantPanelView` 2,100 行。

目标：

```
AIProvider (protocol)
  ├─ OpenAICompatibleProvider   (DeepSeek/Qwen/OpenAI/中转)
  ├─ AnthropicProvider
  ├─ GeminiProvider
  └─ LocalProvider (CoreML, 后续)
AIService (actor)
  ├─ key 轮换 / 失败切换 / 预算
  ├─ 流式解析（SSE 解码器独立）
  └─ 用量记账
AIOrchestrator
  ├─ 任务路由（task → provider/model）
  ├─ 提示词组装（Graph-RAG / 记忆 / 场景）
  └─ 隐私网关（脱敏 → 调用 → 还原）
```

实施顺序：

1. 先把 `SSEParser`、`PayloadBuilder`、`UsageParser` 抽成纯函数/独立文件（可单测；现有静态方法已是雏形）。
2. 再抽 `AIProvider` 协议与三个适配器；`AIClient` 保留为门面，内部转调。
3. 最后拆 UI：`AIAssistantPanelView` 拆为 `AIPanelHeader`、`AIActionGrid`、`AIResultView`、`AIModelPicker`。
4. 统一错误模型：`AIError { auth, quota, rateLimit, network, server, cancelled, invalidResponse }`，每个 case 带 `userMessage` + `recoveryActions`。
5. 统一取消：每次生成持有 `Task`，切换面板/退出键盘/再次点击必须取消并释放流。

### 4.8 隐私：单一门禁 + 数据流矩阵

#### 4.8.1 PrivacyGate

```swift
struct PrivacyContext {
    let fullAccess: Bool
    let incognito: Bool
    let secureField: Bool
    let statsEnabled: Bool
    let aiConfigured: Bool
}

enum PrivacyAction { case learnWord, recordStats, persistDraft, readClipboard, writeClipboard, sendAI, syncCloud }

final class PrivacyGate {
    func allows(_ action: PrivacyAction, in ctx: PrivacyContext) -> Bool
}
```

- 所有存储/网络入口先问 `PrivacyGate`；**默认拒绝**（fail-closed）。
- 无痕模式在**存储层**生效：`UserLexicon`、`ClipboardStore`、`DraftRecoveryStore`、`TypingStatsStore`、`AIHistory`、`NetworkGateway` 都接受 `PrivacyContext`；不再是视图层 if。
- 每次拒绝打本地审计（最多 500 条，环形缓冲），诊断页可看"被拦截的操作"，增强可解释性。

#### 4.8.2 数据流矩阵（写入 PRIVACY.md）

| 数据 | 何时产生 | 默认去向 | 无痕 | 无完全访问 | 用户如何删除 |
|---|---|---|---|---|---|
| 输入正文 | 打字 | 仅内存 | 不落盘 | 不落盘 | 关闭键盘即消失 |
| 学习词 | 选词 | App Group SQLite | 禁止 | 禁止（隔离则不可用） | 词库页删除/清空 |
| 打字统计 | 提交/删除 | App Group JSON | 禁止 | 禁止 | 统计页按日期清除 |
| 草稿 | ≥18 字 | App Group 文件 | 禁止 | 禁止 | 草稿页删除 |
| 剪贴板历史 | 复制 | App Group 文件 | 禁止 | 不读 | 清空/单条删除 |
| AI 请求 | 用户点击 | 用户配置的服务商 | 不落历史 | 不可用 | 历史页删除 |
| AI 用量 | 每次调用 | 本地账本 | 仅计数 | 不可用 | 用量页清除 |
| 云同步 | 用户开启 | 用户选的后端（E2EE） | 禁止 | 不可用 | 删除账号级联 |
| 崩溃诊断 | 崩溃 | 仅本地 | 仅本地 | 仅本地 | 诊断页清除 |

> 注意："无痕"不等于"离线"；用户主动点 AI 仍会出网。文案必须说清。

### 4.9 单后端：Cloudflare Worker + D1

**决策**：生产唯一后端 = Worker（`CloudflareWorker/src/worker.js` + D1）。Python 端（`Server/lingxi_server.py`）降级为：

1. CI 契约测试的"参考实现"（`--self-test` 继续跑）。
2. 用户自托管的可选路径（文档保留一页，不主推）。
3. 不再与 Worker 争夺"生产"定位，避免路由/错误码漂移。

迁移步骤：

1. 以 Worker 路由表为准，生成 `docs/api/contract.json`（方法/路径/请求/响应/错误码）。
2. Python 端与 Worker 端各跑同一套契约测试（扩展 `Tests/test_backend_contract.py` 为双实现）。
3. `CloudBackendClient` 只保留一个 baseURL 与一套错误映射；删除"本地服务器优先"的特殊分支（既有审计指出 `127.0.0.1:8787` 被劫持）。
4. 生产配置：`wrangler.jsonc` 固定 D1；密钥用 `wrangler secret`；CI 增加 `wrangler deploy --dry-run` 校验。
5. 数据迁移：D1 schema 初始化目前散落在 `ensurePasskeyTables` 等函数；补 `migrations/` 目录与版本表，禁止运行时散落 `CREATE TABLE`。

**成本与运维**：Worker 免费额度足以支撑个人/小规模；D1 免费层 5GB。无服务器运维，符合单人项目。

### 4.10 可观测性（本地优先，不上传内容）

- **Signpost**：输入管线、候选计算、AI 首 token、同步、DB 查询。
- **MetricKit**：崩溃、卡顿、内存峰值；仅本地汇总，用户可选择导出。
- **诊断页**（`LocalDiagnosticsView`）：最近 100 条错误、被隐私门禁拦截的操作、DB 文件大小、缓存命中率、AI 错误码分布。
- **不引入**第三方分析 SDK；不默认上传任何数据。
- 日志分级：`debug/info/warn/error`；Release 只保留 warn/error；日志滚动上限 2MB。

---

## 5. 性能工程

### 5.1 预算表（发布门禁）

| 场景 | 指标 | 预算 | 测量方式 |
|---|---|---|---|
| 键盘冷启动 | `viewDidAppear` 首帧 | **< 120 ms** | `os_signpost` + Instruments |
| 键盘热启动 | 再次弹出首帧 | **< 60 ms** | 同上 |
| 按键反馈 | touchDown → 键帽高亮 | **< 16 ms** | `CACurrentMediaTime` 差值 |
| 候选刷新 | 按键 → 首屏候选稳定 | P50 < 8 ms / P95 < 16 ms | signpost interval |
| 上屏 | 选词 → `insertText` 返回 | **< 10 ms** | signpost |
| 长输入 | 20 音节整句候选 | **< 30 ms** | 基准用例 |
| 面板切换 | 点击 → 面板可见 | **< 120 ms** | signpost |
| 内存峰值 | 键盘扩展 | **< 40 MB** | Instruments / MetricKit |
| 内存警告后 | 释放后常驻 | **< 25 MB** | 手工触发 |
| App 启动 | 首屏可交互 | **< 800 ms** | signpost |
| 列表滚动 | 剪贴板 500 条 | 稳定 60 fps | Instruments Core Animation |

### 5.2 测量基础设施（先有仪表，再谈优化）

1. 新增 `Shared/Perf.swift`：`Perf.begin("candidate.compute")` / `Perf.end(...)`，内部 `os_signpost` + 可选环形统计（P50/P95）。
2. 键盘每次 `viewDidAppear` 记录：首帧耗时、DB 打开耗时、预热耗时、缓存命中率，写入本地诊断（最多 50 条）。
3. XCTest 性能用例：
   - `testCandidateLatency_20Syllables`
   - `testEngineColdQuery`
   - `testSettingsSaveDebounce`
   - `testMemoryWarningRelease`
4. CI 不跑耗时基准（runner 波动大），但跑"结构性门禁"：单文件行数、禁止 import、禁止裸 `asyncAfter`、README 行数。

### 5.3 关键优化项（按投入产出排序）

| 优化 | 预期收益 | 成本 | 风险 |
|---|---|---|---|
| 候选异步化 + generation 丢弃 | 连打不卡；P95 降 40%+ | 中 | 中（状态一致性） |
| 设置去抖保存 | 主线程卡顿显著下降 | 低 | 低 |
| 候选栏 diff 更新（不整条重建） | 减少 UI 重建 | 中 | 低 |
| 键盘首屏只加载必要资源 | 冷启动 -30~50ms | 低 | 低 |
| SQLite cache 调优 | 查询 P95 降 20-40% | 低 | 低（内存升） |
| 壁纸/头像降采样 | 内存 -5~10MB | 低 | 无 |
| `AppState` 拆分 | 全局重算减少 | 高 | 中 |
| Metal 渲染键帽 | 理论上限高，但收益不确定 | 很高 | 高 |

> **不建议**本期做 Metal 键帽渲染。键盘 UI 的瓶颈在候选计算与状态重算，不在键帽绘制；引入 Metal 会增加崩溃面与维护成本。先把管线与状态做对。

### 5.4 内存专项

- 触发测试：模拟 50 次键盘开关、连续输入 10 分钟、打开 AI/语音/识图面板各 20 次。
- 必查泄漏点：`Timer`（undoHideTimer、repeatDeleteTimer）、`CADisplayLink`、`NotificationCenter`、Darwin observer、`Task` 未取消、`WKWebView`（语音）未销毁。
- 统一 `deinit` 断言（DEBUG）：关键对象释放时打印；配合 Instruments Leaks。
- `WKWebView` 语音采集是最大风险：确保 `teardownWebAudio()` 在 `viewWillDisappear` 与内存警告时都调用（现有已调用，需回归）。

---

## 6. 质量、测试与 CI

### 6.1 测试结构重构

现状：`Tests/LingxiTests.swift` 4,165 行 / 92 测试一个类；总计 254 个测试函数。

目标（按 Suite 拆文件，不改测试逻辑）：

```
Tests/
  Engine/
    SegmentationTests.swift
    PinyinQueryTests.swift
    WubiTests.swift
    T9Tests.swift
    GlideTests.swift
    UModeTests.swift
    ContextRerankTests.swift
    GoldenRegressionTests.swift        // WowType regress.tsv
  Privacy/
    PrivacyGateTests.swift
    RedactorTests.swift
    IncognitoFlowTests.swift
  Storage/
    SettingsMigrationTests.swift
    StatsStoreTests.swift
    LexiconTests.swift
    BackupRestoreTests.swift
  AI/
    SSEParserTests.swift
    FailoverTests.swift
    UsageLedgerTests.swift
    BalanceTests.swift
  Product/
    ConfigTransferTests.swift
    SigningHealthTests.swift
    KeyboardDataReceiptTests.swift
  Legacy/
    LingxiTests.swift                  // 逐步搬空，最后删除
```

规则：

- 每个 Suite < 400 行；共享 fixture 放 `Tests/Support/`。
- 测试命名：`test_<行为>_<条件>_<期望>`；禁止 `test1`。
- 新增核心模块必须带测试；覆盖率目标 80%（用 `xccov` 统计 `Core/`）。
- 引擎黄金集保持"只增不减"；每次调参必须更新 `regress.tsv` 的期望并说明原因。

### 6.2 新增测试类型

1. **隐私零网络测试**：启动键盘（无完全访问/无痕），用 `URLProtocol` 拦截并断言 `URLSession` 请求数 = 0。
2. **数据迁移测试**：从 7.0 / 7.1 的样例 JSON 迁移到当前 schema，字段不丢、密钥不丢、失败可回滚。
3. **备份恢复演练**：CI 里已有 Python `--backup-drill`；Swift 侧补 `BackupReliabilityTests` 覆盖"写入中断/磁盘满/损坏包"。
4. **AI 契约测试**：对三个 provider 的请求体做快照（不含密钥），防止字段回退。
5. **UI 冒烟**：用 XCUITest 启动 App，走"首页 → 试打 → 切换主题 → 打开设置搜索"，不追求全量。

### 6.3 CI 改造

现状（`.github/workflows/build-ipa.yml`）：

- `macos-15-intel`；先跑 Python 校验，再 `xcodegen`、`xcodebuild test`、Release 构建、打包 IPA、上传 Release。
- 无依赖缓存、无 lint、无并行、无超时控制、无构建产物大小检查。

建议：

1. **缓存**：`brew` 缓存 XcodeGen；`DerivedData` 用 `actions/cache`（按 `project.yml`/Swift 文件哈希）。
2. **Runner**：`macos-15`（Apple Silicon）通常比 Intel 快；若需兼容，保留 Intel 作为 nightly。
3. **超时**：`timeout-minutes: 45`；避免卡死消耗额度。
4. **Lint（可选，不阻断）**：`swiftformat --lint`（规则先只开空白/import 排序），避免一次性大量格式 diff。
5. **静态检查**：脚本禁止 `print(`, `try!`, `fatalError("init(coder:)` 以外的 fatalError、`UserDefaults.standard` 出现在 `Keyboard/`。
6. **产物门禁**：IPA 大小 > 80MB 警告；`pinyin.sqlite` 存在且 < 60MB；`verify_ipa.py` 已做。
7. **Release 自动化**：从 `CHANGELOG.md` 提取当前版本段落作为 Release notes；不要写死。
8. **失败可诊断**：现有 `test.log` 摘要保留；增加上传 `.xcresult`（已有）。

### 6.4 发布流程（个人签名场景）

```
1. 版本号：MARKETING_VERSION + CURRENT_PROJECT_VERSION（CI 用 run number）
2. CHANGELOG 更新（必须）
3. 本地/CI 全绿 → 打 tag（v7.2.0）
4. GitHub Release 上传 IPA + 校验和（SHA256）
5. 安装后自检：键盘可启用、可打字、配置交接成功、AI 可调用（手工清单）
6. 失败回滚：保留上一版 IPA 链接；数据迁移失败进入安全模式
```

### 6.5 安全检查清单（每次发布）

- [ ] ATS：`NSAllowsArbitraryLoads` 是否仍必要？自定义域名能否用 `NSExceptionDomains` 替代。
- [ ] 密钥：日志/诊断/错误信息中无 API Key、密码、令牌。
- [ ] 剪贴板：读取前有用户意图或系统粘贴；不后台轮询。
- [ ] 无痕：网络、统计、词库、草稿、剪贴板、AI 历史六条路径全部关闭。
- [ ] 管理接口：未配置 token 时 503。
- [ ] 备份包：加密、版本、恢复 dry-run。
- [ ] 依赖：无新增第三方 SDK；如新增，记录许可证与数据访问。

---

## 7. 路线图（单人，约 22 周，含缓冲）

> 节奏：2 周一个 Sprint，每个 Sprint 末尾必须"可构建 + 全测试通过 + 可安装自检"。任何阶段延期，优先砍"新功能"，不砍"隐私/稳定/性能门禁"。

### Phase 0 · 止血与立规矩（第 1-2 周）

**目标**：把"会伤害用户"的问题清零，建立后续所有工作的测量与门禁。

- [ ] 逐条复现既有审计的 P0/P1，只修仍存在的问题；每条附带一个回归测试。
- [ ] 隐私六路径（学习/统计/草稿/剪贴板/AI 历史/同步）统一走 `PrivacyGate`，无痕下全部关闭。
- [ ] 修复数据丢失类问题：密文覆盖 JSON、恢复中断、迁移失败；所有写盘先备份后替换。
- [ ] 配置交接状态机收口；不再有多套"是否已交接"的判断。
- [ ] 建立 `Perf` signpost 与本地诊断计数；记录基线（冷启动、候选 P95、内存峰值）。
- [ ] 文档真相化：README 删除无法验证的声明；DESIGN.md 令牌与代码对齐；新增 `PRIVACY.md`、`SECURITY.md`、`CHANGELOG.md` 骨架。
- [ ] CI 加三道门：单文件 > 2,000 行失败（存量白名单递减）；`print/try!/裸 asyncAfter` 新增失败；README > 150 行失败。

**退出标准**：无痕/无完全访问下网络请求为 0（测试证明）；全量测试通过；能生成 IPA；基线数据入库。

### Phase 1 · 去单体（第 3-8 周）

**目标**：键盘控制器从 4,857 行降到 < 1,500 行；设置保存不再抖主线程；测试可按模块跑。

- Sprint 1（3-4 周）：
  - 抽 `KeyboardCompositionState` + `HostAdapter`；控制器只保留生命周期与事件转发。
  - `PanelCoordinator` + `PanelFactory`，删除 `hasCreatedXxx` 布尔。
  - `AppState` 拆出 `SettingsStore`（含 350ms 去抖 + 前后台 flush），其余暂留门面。
- Sprint 2（5-6 周）：
  - 抽 `CandidateCoordinator`；把 `recomputeCandidates` 的 8 条分支拆为策略对象（`T9Strategy`/`WubiStrategy`/`UModeStrategy`/`QuanpinStrategy`/`EnglishStrategy`），由协调器按顺序组装。
  - 引入 `CandidateService`（先同步包装，行为不变），为 Phase 2 异步化铺路。
  - 测试拆分：先把 `LingxiTests.swift` 中引擎相关测试搬到 `Tests/Engine/*`。
- Sprint 3（7-8 周）：
  - 抽 `InputPipeline`（按键→上屏）；补 20+ 单元测试覆盖空格/回车/退格/撤销/引号配对。
  - 统一 `Debouncer` 工具，替换 10 处裸 `asyncAfter`。
  - 键盘无障碍第一批：键帽 `isAccessibilityElement` + label/traits；候选栏可聚焦。

**退出标准**：控制器 < 1,500 行；新增测试 ≥ 40 个；输入行为零回归（黄金集 + 手工清单）；键盘冷启动不劣化。

### Phase 2 · 输入管线异步化与性能（第 9-12 周）

**目标**：连打不卡；候选 P95 < 16ms；键盘内存峰值 < 40MB。

- 候选异步化：`CandidateService` actor + generation；先显示缓存候选，再合并精算结果。
- 长输入保护：>16 字符走快速路径；Beam Search 加时间预算（8ms）与取消点。
- SQLite 调优：实测后调整 `cache_size`/`mmap`；用 `EXPLAIN QUERY PLAN` 清理慢查询。
- 内存预算接入：图片降采样、`NSCache` 上限、内存警告分级释放；新增内存回归用例。
- 面板懒加载与销毁：AI/语音/识图面板退出时释放大对象；`WKWebView` 确认销毁。
- 性能门禁：CI 跑结构性检查；本地每月跑一次完整 Instruments 基准并记录。

**退出标准**：基准表达标或明确记录差距与原因；无 OOM；连打 200 字无掉帧（手工 + signpost）。

### Phase 3 · AI 与后端收敛（第 13-16 周）

**目标**：AI 代码可维护；生产只有一个后端；同步与加密可信。

- `AIClient` 拆分为 `AIProvider` 三适配器 + `SSEParser` + `UsageParser` + `AIOrchestrator`；门面保留。
- 统一 `AIError` 与用户提示；错误页给"重试/换服务/查余额/查地址"。
- 键盘 AI 面板拆分（Header/ActionGrid/Result/ModelPicker）；生成可取消、可追问。
- 单后端：Worker + D1 成为唯一生产端；Python 降级为契约参考；`docs/api/contract.json` + 双实现契约测试。
- 同步加固：密码轮换后的密钥派生一致；恢复密钥 UX；冲突解决明确为"字段级最后写入胜出 + 版本号"。
- 隐私护盾测试：手机号/身份证/银行卡/密钥的脱敏-还原往返；失败时**不发送**。

**退出标准**：三协议流式/失败切换/用量记账测试全绿；Worker 契约测试通过；无明文敏感字段出网（测试断言）。

### Phase 4 · 体验与内容（第 17-20 周）

**目标**：首屏更安静；主要任务 ≤3 次点击；文案统一；VoiceOver 可完成输入。

- 五 Tab 首屏按 §3.6 重排；删除重复入口；AI 入口归并为 4 个任务域。
- 设计系统收口：App 层清零 `.font(.system(size:`；圆角/间距只用令牌；深色对比度修复。
- Dynamic Type：App 全量语义字体；键盘候选栏支持 1.3×；大字号截图验收。
- 文案重写：无痕说明、AI 错误、配置交接、空状态、危险操作五类优先。
- VoiceOver 走查：键帽、候选、顶栏、设置搜索、统计图表；修复焦点顺序。
- 文档分层完成：README/CHANGELOG/PRIVACY/SECURITY/CONTRIBUTING/ROADMAP；功能页 10 篇。

**退出标准**：新手 90 秒完成首次输入（3 人可用性测试）；VoiceOver 可独立完成"打一句话并上屏"；文档门禁全绿。

### Phase 5 · 稳定化与发布（第 21-22 周）

- 全量回归：引擎黄金集、WowType 66 条、254+ 新测试、Python 契约、备份演练。
- 72 小时 dogfood：日常只用灵犀；记录所有卡顿/崩溃/文案问题并清零 P0/P1。
- 迁移演练：7.1 数据 → 8.0；隔离沙盒（无 App Group）路径；备份恢复。
- 发布 8.0：CHANGELOG、Release notes、IPA SHA256、回滚链接。
- 复盘：更新本报告指标；把未完成项转入 8.1 待办。

### 7.1 如果时间不够（预设砍单顺序）

1. 社区分享 / 主题市场（非核心）
2. 多模型圆桌 / 流水线的高级参数
3. B2B / 可持续性页面
4. iPad 适配（若决定不支持，则从 project.yml 移除 iPad）
5. 端侧小模型（顺延到 8.1）

**绝不砍**：隐私门禁、数据迁移、输入管线异步化、无障碍基础、备份/恢复。

### 7.2 每周节奏（单人可执行）

- 周一：选 1 个"本周唯一目标" + 3 个验收条件；写进 `docs/ROADMAP.md`。
- 周二至周四：实现 + 测试；每天结束前跑一次相关测试。
- 周五：全量测试 + 构建 IPA + 手工自检 10 分钟；更新 CHANGELOG 草稿。
- 每两周：一次"删除周"——删除死代码、合并重复组件、更新文档；不新增功能。

---

## 8. 指标与验收

### 8.1 北极星与护栏

- **北极星**：每周"成功输入会话数"（打开键盘并上屏 ≥1 字的会话）。它同时反映可用性、稳定性与留存。
- **护栏**（任一恶化即停止加功能）：
  - 键盘崩溃/被系统杀（OOM）次数
  - 候选 P95 延迟
  - 无痕模式网络请求数（必须为 0）
  - 数据恢复失败率（必须为 0）
  - 新手首次输入完成率

### 8.2 指标看板（本地 + 用户主动回执）

| 类别 | 指标 | 采集方式 | 频率 |
|---|---|---|---|
| 性能 | 冷启动 P50/P95 | 键盘本地 signpost 环形记录 | 每次弹出 |
| 性能 | 候选计算 P50/P95 | 同上 | 每次输入 |
| 性能 | 内存峰值 | MetricKit / 内存警告 | 每次会话 |
| 稳定 | 崩溃数 / 卡顿数 | MetricKit（仅本地） | 每日 |
| 隐私 | 被门禁拦截次数 | PrivacyGate 审计 | 每日 |
| 隐私 | 出网请求数（按场景） | NetworkGateway 计数 | 每日 |
| 质量 | 测试通过率 / 覆盖率 | CI | 每次提交 |
| 体验 | 首屏任务完成步数 | 手工验收 | 每版本 |
| AI | 首 token 延迟 / 失败率 / 错误码分布 | 本地账本 | 每次调用 |

> 不引入日活/留存等需要服务端埋点的指标；个人项目不做用户追踪。

---

## 9. 风险登记与关键决策

### 9.1 风险登记

| 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|
| 单人时间不足，重构半途 | 高 | 高 | 每阶段可发布；砍单顺序预设；不做平行重写 |
| Windows 无 Xcode，反馈慢 | 高 | 中 | 所有改动小步提交；CI 作为唯一编译真相；本地只做 Python/静态检查 |
| 签名到期/重签丢数据 | 中 | 高 | 签名提醒 + 一键备份 + 迁移演练；Bundle ID 不变 |
| 无 App Group（免费签名）路径回归 | 中 | 高 | 契约测试覆盖隔离沙盒；配置交接状态机 |
| AI 服务商接口变更 | 中 | 中 | Provider 适配器 + 契约快照 + 错误降级 |
| 删除功能引发用户不满 | 中 | 中 | 只下沉不删除；提供"经典入口"开关一个版本 |
| 性能优化引入竞态 | 中 | 高 | generation + 串行 actor + 黄金集 + 灰度自用 |
| 文档再次漂移 | 高 | 中 | CI 声明-代码对照；PR 模板 |

### 9.2 关键决策记录（ADR 摘要）

- **D1 原地重构，不平行重写**：保留可发布产物与测试网；以模块边界与协议替换实现。
- **D2 单后端 Worker + D1**：Python 仅作契约参考与自托管；消除双实现漂移。
- **D3 隐私门禁下沉到存储/网络层**：视图层不再做隐私判断；默认拒绝。
- **D4 输入管线异步化 + 代际丢弃**：保证连打不卡，允许结果乱序丢弃。
- **D5 产品收敛为 4 个 AI 任务域**：视图可保留，入口只暴露 4 个。
- **D6 本期不做 Metal 键帽**：瓶颈不在绘制。
- **D7 本期不做端侧 LLM**：先做小模型（纠错重排/语气分类）与规则。
- **D8 文档与代码同仓同 PR**：声明即测试对象。
- **D9 不引入第三方分析/崩溃 SDK**：本地诊断优先。
- **D10 允许破坏内部 API，不破坏用户数据**：迁移与回滚优先。

---

## 10. 立刻可做的 30 个具体改动

> 均为低风险、可独立提交；按收益排序。行号以当前 `main` 为准，实施前先 `git grep` 复核。

### 10.1 稳定与数据安全（先做）

1. `AppState.settings/theme/aiConfig.didSet` 改为去抖保存（350ms），前后台与页面退出强制 flush。`App/ViewModels/AppState.swift:10-77`
2. `LingxiSettings.save` 失败时保留旧文件并写 `.bak`；启动时若主文件损坏自动回退。`Shared/LingxiSettings.swift:576-606`
3. 配置交接统一状态机，删除各处重复的"是否已交接"推断。`Shared/KeyboardConfigTransfer.swift`
4. `ContentView` 的 7 个 sheet 收敛为单一 `AppRoute` + `.sheet(item:)`，消除叠层。`App/Views/ContentView.swift:63-120`
5. 备份恢复增加 dry-run：先校验包结构/版本/解密，再原子替换；失败进入只读安全模式。
6. 统计页"按日期清除"增加二次确认与影响范围说明（多少天、多少字）。`App/Views/TypingStatsView.swift`
7. 剪贴板批量删除改为可撤销（5 秒内 toast 撤销）。
8. 所有 `Task` 在 `viewWillDisappear`/面板关闭时取消；AI/翻译/语音各一处。
9. `UserLexicon.learn` 合并 200ms 批量事务，降低写放大。`Shared/UserLexicon.swift:266-298`
10. 数据库写失败（磁盘满/只读）统一提示"输入仍可用，学习未保存"，不阻塞上屏。

### 10.2 性能

11. 候选栏改为 diff 更新：仅当候选数组变化时重建按钮；相同前缀只更新文字。
12. `recomputeCandidates` 开头加 0ms 快速路径：空输入/单字母直接走缓存桶，不进入分词。
13. `PinyinSegmenter` 增加 raw+scheme 的 segmentation 缓存（上限 64）。
14. 壁纸/头像/截屏预览统一降采样到 ≤1024px，`NSCache` 设 8MB 上限。
15. `LXCard` 在列表内去掉 shadow，仅保留 0.5pt 描边（滚动性能）。
16. `AppState` 的 `@Published` 按域拆分的过渡方案：先拆 `clipboardItems/quickPhrases` 到独立 Store。
17. `KeyboardViewController.viewDidLoad` 中 `LingxiSettings.load(force: true)` 改为非 force + 6s 缓存（已有缓存机制，避免每次冷启动重复解析）。`Keyboard/KeyboardViewController.swift:335-352`
18. `preloadEngine` 增加"仅 WiFi/低电量策略"？不——改为"仅在前台且非低电量模式预热大词库"，降低后台被杀概率。
19. `KeyboardCanvasView` 布局签名比较避免每次 `layoutSubviews` 构造大字典；把 `customSwipeUpMap/DownMap` 的相等比较改为版本号。
20. 面板切换使用 `UIView.transition` 120ms，`reduceMotion` 时关闭。

### 10.3 隐私与安全

21. `project.yml` 两目标移除 `NSAllowsArbitraryLoads`，改为默认 ATS + 用户自定义域名时按需开启（或在设置页明示"允许不安全地址"）。`project.yml`
22. 新增 `PrivacyGate`，先把 `TypingStatsStore.record*` 与 `DraftRecoveryStore` 接入；无痕下直接 return。
23. 无痕模式关闭 `AIUsageLedger` 落盘（仅内存计数或完全不计），并在 UI 说明。
24. 日志/错误信息统一走 `Redactor.redact()`；禁止把 URL query、Header、Key 写进日志。
25. 诊断页增加"网络请求计数（本次会话）"，让用户可自证"无痕=0 请求"。
26. 剪贴板读取前检查 `UIPasteboard.detectPatterns` 的异步结果，敏感内容不进入历史（已有部分，统一入口）。
27. 管理接口/自托管文档强调：默认只监听 127.0.0.1；公网部署必须设 `LINGXI_ADMIN_TOKEN` 与 TLS。

### 10.4 体验与文档

28. README 压到 150 行：保留"是什么/隐私边界/安装/文档索引"，功能墙迁 `docs/features/`。`README.md`
29. `DESIGN.md` 删除 Changelog（迁 `CHANGELOG.md`），令牌表与 `DesignTokens.swift` 对齐。`DESIGN.md`
30. 新增 `PRIVACY.md`（数据流矩阵）与 `SECURITY.md`（威胁模型/报告方式），并在 App 设置页放置入口。

---

## 附录 A · 文件规模 Top 20（需拆分/关注）

| 行数 | 文件 |
|---|---|
| 4,857 | `Keyboard/KeyboardViewController.swift` |
| 4,165 | `Tests/LingxiTests.swift` |
| 2,748 | `Shared/AIClient.swift` |
| 2,478 | `App/Views/ClipboardPhrasesView.swift` |
| 2,244 | `Shared/Services/CloudBackendClient.swift` |
| 2,100 | `Keyboard/UI/AIAssistantPanelView.swift` |
| 2,091 | `Keyboard/Engine/PinyinEngine.swift` |
| 1,821 | `App/Views/AI/AIWorkbenchSheet.swift` |
| 1,717 | `Shared/AIConfig.swift` |
| 1,537 | `Shared/AICognitiveMemoryDB.swift` |
| 1,488 | `Keyboard/UI/KeyboardCanvasView.swift` |
| 1,487 | `App/Views/DictionarySettingsView.swift` |
| 1,444 | `Shared/StylishTextConverter.swift` |
| 1,399 | `Keyboard/UI/TopToolbarView.swift` |
| 1,287 | `Shared/AIAutoInsightService.swift` |
| 1,253 | `App/ViewModels/AppState.swift` |
| 1,242 | `Shared/Services/CrossDeviceSyncAndRelay.swift` |
| 1,119 | `App/Views/AI/AIPromptsWorkshopView.swift` |
| 1,064 | `Keyboard/UI/VoiceInputPanelView.swift` |
| 1,000 | `App/Views/ThemeStudioView.swift` |

## 附录 B · 术语与缩写

| 缩写 | 含义 |
|---|---|
| IME | 输入法编辑器（Input Method Editor） |
| P0/P1 | 发布阻断 / 高优缺陷 |
| P95 | 95 分位延迟 |
| E2EE | 端到端加密 |
| RAG | 检索增强生成 |
| Graph-RAG | 基于知识图谱的 2-Hop 召回 |
| CRDT | 无冲突复制数据类型 |
| ATS | App Transport Security |
| D1 | Cloudflare 的 SQLite 托管数据库 |

## 附录 C · 参考与既有文档

- `docs/superpowers/reviews/2026-12-02-feature-truth-audit.md`（功能真相审计，P0/P1 清单）
- `docs/superpowers/reviews/2026-12-02-keyboard-audit.md`（键盘专项）
- `docs/superpowers/reviews/2026-12-02-app-screens-audit.md`（页面专项）
- `docs/ARCHITECTURE_AND_BACKEND.md`（将被本报告 §4 取代并重写）
- `docs/ADAPTIVE_TYPING_VALIDATION.md`、`docs/STATISTICS_ACCOUNTING_VALIDATION.md`（验收模板参考）
- ADR `docs/adr/0001-sync-protocols.md`

## 附录 D · 每版本发布验收清单

- [ ] 引擎黄金集 92/92、WowType 66/66、Python 契约、Swift 单测全绿
- [ ] 键盘冷启动/候选 P95/内存峰值在预算内（记录数值）
- [ ] 无痕 + 无完全访问：网络请求 0（测试证明）
- [ ] 7.x → 当前版本迁移成功；备份/恢复演练成功；隔离沙盒交接成功
- [ ] VoiceOver 能完成"打一句话并上屏"；大字号无截断
- [ ] README/CHANGELOG/PRIVACY 已更新；无未验证声明
- [ ] IPA 构建、`verify_ipa.py` 通过、SHA256 记录、上一版可回滚

---

## 结语

灵犀最稀缺的不是功能，而是**可信度**：可信的输入延迟、可信的数据安全、可信的隐私边界。把这三件事做到可测量、可复现，再谈"全能 AI"，产品才立得住。本报告的执行顺序刻意把"信任"放在"体验"之前、"体验"放在"新功能"之前——这不是保守，而是单人项目唯一能积累复利的路径。

下一步：从 Phase 0 的复现清单开始，逐条关闭；每关闭一条，把对应测试与文档一起提交。路线图不是承诺，是排序；只要每个 Sprint 都在减少"不可验证的面"，方向就是对的。
