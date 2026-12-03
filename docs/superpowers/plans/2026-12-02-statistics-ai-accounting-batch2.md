# 第二批：真实统计、键盘回传与 AI 账本 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让隔离签名用户能把真实键盘统计与 AI 用量带回 App；提供完整的统计、可核对的服务账本、余额与预算，而不是只增加入口。

**Architecture:** 统计与用量采用可测试的数值快照，键盘为打字统计的唯一生产者。共享目录直接读写；隔离沙盒通过有界的 `LXRECEIPT2:` 回传，按数值最大值或明细 id 幂等合并。页面只消费共享层的时间范围、汇总与记录模型。余额只访问已核实的官方域名，不向自定义中转发送请求，也不将中转 Key 发送到官方域名。

**Tech Stack:** Swift 5 / iOS 16 / Foundation / Compression / SwiftUI / Swift Charts / UIKit / XCTest / XcodeGen；无新增第三方依赖。

**Spec:** `docs/superpowers/specs/2026-11-30-app-redesign-design.md` 的 4.2、B6、C1–C4；2026-12-02 用户进一步授权产品完整化、逐项功能核查和 UI 优化，因此本计划也完成已有设计的月度/年度回顾。独立产品审查的后续修复另列具体验证任务，不把未审查问题预判为已修复。

## Global Constraints

- 五个 Tab 的索引和名称不变（键盘 0、外观 1、助手 2、常用 3、设置 4）。
- 最低支持 iOS 16；不得使用 `chartXSelection`、iOS 17 的 `onChange` 双参数闭包或未经可用性保护的新 API。
- 个人签名可能无 App Group；不得假定 App 能读取键盘沙盒、当前宿主 App、共享钥匙串或实时键盘权限。
- 不新增第三方依赖、App ID、entitlement 或 Apple 登录；不云同步 Key。
- 统计与回执不保存输入正文、词语、剪贴板正文、Key 或宿主 App 信息。用户关闭统计、开启无痕或处于密码框时不记录任何打字统计事件。
- 沿用当前 `feat/personal-signing-product-7-1`；不创建 worktree，不提交、不推送、不触发远程构建或发布。保留现有第一批改动。
- Windows 没有 Swift/Xcode；XCTest 必须先写，但红绿运行、编译和 UI/真机状态必须如实写为未验证。本机静态和 Python 回归不能代替它们。
- 明细和汇总必须可导出核对；图表有数值、可访问标签和表格替代；不只用颜色表示状态。
- 不通过 URL 携带大型统计载荷。小型回执可内联；超过安全 URL 长度时使用限时本机剪贴板与系统粘贴按钮，并明确告诉用户需确认粘贴。

## 文件与职责

| 文件 | 责任 |
|---|---|
| `Shared/TypingStatsStore.swift` | 旧统计解码、统一记录门禁、异步防抖持久化、快照、合并与清除水位 |
| `Shared/TypingStatsAnalytics.swift` | 日/周/月/年/全部、同期比较、趋势/时段/方案、纪录、CSV、回顾的纯函数 |
| `Shared/AIUsageLedger.swift` | 来源、服务维度、500 明细、400 天汇总、预算和幂等合并；从 AIConfig 移出旧 store |
| `Shared/AIServiceBalance.swift` | 官方接口选择、响应解析、受限网络客户端；不持久化 Key |
| `Shared/KeyboardDataReceipt.swift` | 新回执协议、大小/期限/压缩界限、小 URL 与粘贴回退 |
| `Shared/LingxiSettings.swift` | 向键盘传播统计清除水位，兼容旧 JSON |
| `Shared/AIConfig.swift`、`AIClient.swift` | 账本兼容字段、服务预算、记录实际请求来源 |
| `App/Services/AIServiceBalanceStore.swift` | 每个连接和 Key 的余额状态，5 分钟节流、取消、去重 |
| `App/ViewModels/AppState.swift` | 导入回执、数值刷新、显式切换建议、余额状态 |
| `App/Views/Statistics/` | 趋势/热力/明细、数据管理、回顾和原有习惯校准分区 |
| `App/Views/TypingStatsView.swift` | 统计页面编排，隔离沙盒新鲜度与空状态 |
| `App/Views/AI/AIUsageDashboardView.swift` | 服务/模型/任务用量、余额、预算；保留生成历史 |
| `App/Views/AI/AIServiceEditorView.swift`、`AISettingsView.swift` | 每 Key 余额、服务预算和当前 AI 预算提示 |
| `Keyboard/KeyboardViewController.swift`、`UI/QuickSettingsSheetView.swift` | 真正事件记录、周统计、带回 App/手动复制回退 |
| `Tests/TypingStatsAnalyticsTests.swift`、`AIUsageAccountingTests.swift`、`AIServiceBalanceTests.swift`、`KeyboardDataReceiptTests.swift` | 不用真实 Key、文件隔离、确定性日历/时间的单元测试 |

## 稳定接口

```swift
struct TypingStatsRecordingContext: Equatable {
    var enabled: Bool
    var isIncognito: Bool
    var isSecureField: Bool
    var scheme: String
    var allowsRecording: Bool { enabled && !isIncognito && !isSecureField }
}
struct TypingStatsSnapshot: Codable, Equatable {
    var days: [String: TypingDailyStat]
    var clearedBefore: Date?
}
enum TypingStatsPeriod: String, CaseIterable { case day, week, month, year, all }
```

扩展 `TypingDailyStat` 为 `chars`、`activeSeconds`、`deletes`、`corrections`、`glideWords`、24 项 `hourlyChars`、`schemeChars: [String: Int]`、`fastestMinuteChars`。旧文件新增字段解码为零。所有导入数值先归一化：计数限制在 `0...1_000_000_000`，时长限制在 `0...86_400`；时段补齐/裁成 24 项，未知方案只作为「其他」展示。

```swift
// 原有 recordCommit(text:at:)、summary(now:)、recentDays(limit:now:)、flush() 保持可调用。
// 业务调用显式传 context；旧测试可使用兼容重载。
func recordCommit(text: String, context: TypingStatsRecordingContext, at: Date)
func recordDelete(count: Int, context: TypingStatsRecordingContext, at: Date)
func recordCorrection(context: TypingStatsRecordingContext, at: Date)
func recordGlideWord(context: TypingStatsRecordingContext, at: Date)
func snapshot() -> TypingStatsSnapshot
@discardableResult func merge(_ snapshot: TypingStatsSnapshot, now: Date) -> Bool
@discardableResult func clear(before: Date, now: Date) -> Bool
@discardableResult func clearAll(at: Date) -> Bool
```

`TypingStatsStore` 增加可注入文件名和日历的初始化器；默认初始化仍可用。纯分析提供 `TypingStatsAnalytics(snapshot:calendar:now:)`、`interval(period:anchor:)`、`summary(period:anchor:)`、`trend(period:anchor:)`、`hourly(period:anchor:)`、`schemes(period:anchor:)`、`records`、`csv()`。确切返回值结构在 Task 1 中一并定义和测试，供 Task 4 读取其源码使用，禁止页面重新实现日期计算。

```swift
enum AIUsageSource: String, Codable { case app, keyboard, legacy }
struct AIUsageSnapshot: Codable, Equatable {
    var entries: [AIUsageLedgerEntry]
    var daily: [AIUsageDailySummary]
    var clearedBefore: Date?
}
// AIUsageDailySummary 以 day + source 唯一标识；包含 total，以及 services/models/features 的数值分组。
// 同一来源只有自己的进程写入；接收方对每个数值分量取 max，不把整份旧快照再相加。
```

`AIUsageLedgerStore.load()` 保留最近明细 API；新增 `snapshot()`、`merge(_:now:)`、`dailySummaries()`、纯汇总查询。新条目增加可选 `serviceID`、`serviceName` 与 `source`；旧条目为 legacy，不假装知道旧来源。`AIProviderProfile.monthlyBudgetCNY: Double = 0`，零表示不设预算，拒绝非有限数或负数。

`KeyboardDataReceipt.Payload` 仅包含格式版本、生成/到期时间、可选旧 Receipt、统计快照、用量快照、当前服务 id 和导出时完全访问状态。`encode(_:now:) -> String?`、`decode(_:now:) -> Payload?`、`callbackURL(for:) -> URL?`；旧 `KeyboardConfigTransfer` API 保留，不能把数据导入成功冒充配置批次确认。

## Task 1：统计数据与纯分析（独立可测试）

**Files:** `Shared/TypingStatsStore.swift`、新建 `Shared/TypingStatsAnalytics.swift`、`Tests/TypingStatsAnalyticsTests.swift`、调整 `Tests/LingxiTests.swift` 的两处统计夹具使用隔离文件。

- [ ] **Step 1：先写确定性测试**。每个测试用唯一文件名，结束移除；日历固定 Gregorian/Asia-Shanghai，周一为周首日。

```swift
func testPrivateContextsNeverRecordAnyStatistic() {
    let contexts = [
        TypingStatsRecordingContext(enabled: false, isIncognito: false, isSecureField: false, scheme: "quanpin"),
        TypingStatsRecordingContext(enabled: true, isIncognito: true, isSecureField: false, scheme: "quanpin"),
        TypingStatsRecordingContext(enabled: true, isIncognito: false, isSecureField: true, scheme: "quanpin")
    ]
    for context in contexts {
        store.recordCommit(text: "private", context: context, at: now)
        store.recordDelete(count: 1, context: context, at: now)
        store.recordCorrection(context: context, at: now)
        store.recordGlideWord(context: context, at: now)
    }
    XCTAssertTrue(store.snapshot().days.isEmpty)
}
```

再覆盖：旧 JSON 默认值；跨日只给正确日期计时；30 秒间隙规则；24 时段与各方案；滑动一分钟窗口；1100 天保留；同快照导入两次不翻倍；负数/超大计数不会溢出；清除后旧回执不能复活当前日；键盘收到清除水位后当日新统计可记录；闰年和夏令时；范围不含未来、同比无除零、CSV 一天一行。

- [ ] **Step 2：实现模型和存储**。保留异步 queue 与 1.2 秒写盘防抖；持久化前合并最新清除水位，不能以磁盘旧值覆盖尚未落盘的新统计。快照同步读取必须排在之前记录事件之后。活动窗口只保存时间和计数，不保存文本。旧裸字典可读取，新快照带清除水位。未识别/非法日期不入库。
- [ ] **Step 3：实现清除语义**。水位单调增加。清除全部用操作时间；清除某日之前用所选日的本地零点。来自更旧清除世代、跨越清除当天的记录不能导入；无法从按天数据拆分清除前后时丢弃该日，提示需要重新交接，绝不假装能准确拆分。新的键盘世代可记录当日的新计数。午夜清除只排除其前日期。
- [ ] **Step 4：实现纯分析**。日按小时、周/月按天、年/全部按月补零；区间为起点包含/终点不包含。当前周期和上期同期比较；无上期显示「上期无数据」，全部显示保留范围，不伪称无限历史。计算连续/最长天数、峰值、删除率和 1万/10万/100万里程碑。保留原 Summary 六字段兼容构造；新增周字数等字段给默认值。
- [ ] **Step 5：执行 `python -X utf8 -B Tools/verify_swift_integrity.py` 和 `git diff --check`**。记录 XCTest 未运行，不提交。

## Task 2：可信 AI 账本、官方余额与预算模型

**Files:** 新 `Shared/AIUsageLedger.swift`、`Shared/AIServiceBalance.swift`，修改 `AIConfig.swift`、`AIClient.swift`，新 `Tests/AIUsageAccountingTests.swift`、`Tests/AIServiceBalanceTests.swift`。

- [ ] **Step 1：先写账本测试**：旧数组/旧条目能读；500 明细裁剪后 400 天总量仍完整；服务/模型/任务分组与实际总量一致；id 去重；同日不同 source 不相互覆盖；导入同一快照两次不增加；清除后旧快照不复活；并发追加不会丢失；计数归一化不会溢出。
- [ ] **Step 2：实现账本**。将旧 store 从 AIConfig 移到独立文件，保留旧公开 API。使用进程内序列队列与 `NSFileCoordinator` 协调读改写，防 App/键盘在共享目录覆盖彼此。旧 200 条明细迁移一次生成汇总，不能每次加载重复累加；汇总以 day+source 保存，各维度是同一批调用的不同投影，展示时不把投影重复相加。总量优先真实 Token，否则标为估算；费用沿用 AICostEstimator，明确参考估算不是服务商账单。
- [ ] **Step 3：在请求成功处记录真实服务**。对话和识图跟踪备用实际 serviceID；原生音频转写和后续翻译分别记录，不把 ASR 模型当成翻译模型。测试请求也可记录用量但不记录个人内容。source 由当前 Bundle 是 App 还是 appex 决定；解码旧记录用 legacy。
- [ ] **Step 4：先写余额 JSON 与端点安全测试**。

```swift
func testDeepSeekBalanceKeepsCurrenciesSeparate() throws {
    let data = Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"12.30","granted_balance":"2.30","topped_up_balance":"10.00"},{"currency":"USD","total_balance":"1.00","granted_balance":"0","topped_up_balance":"1.00"}]}"#.utf8)
    let value = try AIServiceBalance.decodeDeepSeek(data)
    XCTAssertEqual(value.balances.count, 2)
    XCTAssertEqual(value.balances.first?.currency, "CNY")
}
func testRelayKeysNeverGoToAnOfficialBalanceEndpoint() {
    let relay = AIProviderProfile(name: "DeepSeek 中转", provider: .openAICompatible,
        baseURL: "https://relay.example/v1", apiKey: "relay-key", model: "model")
    XCTAssertNil(AIServiceBalance.endpoint(for: relay))
}
```

再覆盖 OpenRouter `limit_remaining: null` 为无上限（不是 0）、usage_monthly、未知字段/畸形数字/接口失败、官方域名子串伪装、http、公网自定义协议、预算负数。
- [ ] **Step 5：实现官方余额客户端**。DeepSeek 固定 `https://api.deepseek.com/user/balance`，OpenRouter 固定 `https://openrouter.ai/api/v1/key`，Bearer Key；只在原服务地址为对应官方 HTTPS 主机且协议匹配时允许查询。拒绝跨主机重定向，不基于 presetID 把代理 Key 发送到官方。其他服务显示不支持，不猜接口。网络失败只产生无敏感细节的「余额未知」，不阻止模型请求。返回金额用 Decimal/原币种，不相加不同币种，不落日志或配置文件。
- [ ] **Step 6：预算字段兼容解码，计算本月服务估算费用和 80%/100% 阈值**。数据来源必须包含已裁掉明细对应的汇总；没有准确价格时标明参考估算。
- [ ] **Step 7：运行本机检查，提交实现报告；不提交 Git、不使用真实 Key**。

官方参考：DeepSeek https://api-docs.deepseek.com/api/get-user-balance （本会话已读到字段）；OpenRouter https://openrouter.ai/docs/api/api-reference/api-keys/get-current-key （若当前网络不可读，保持设计已有字段并在验收注明未复核）；不因文档失败对用户服务发探测请求。

## Task 3：有界回执、键盘事件与 App 导入闭环

**Files:** 新 `Shared/KeyboardDataReceipt.swift`；`LingxiSettings.swift`、`SideloadConfigBridge.swift`；`Keyboard/KeyboardViewController.swift`、`Keyboard/UI/QuickSettingsSheetView.swift`；`App/ViewModels/AppState.swift`、`App/LingxiApp.swift`、`App/Views/ContentView.swift`、`App/Views/KeyboardConfigurationTransferView.swift`；新 `Tests/KeyboardDataReceiptTests.swift`。

- [ ] **Step 1：先写回执测试**：V2 往返、旧 V1 仍可确认、可不带配置 Receipt 的独立统计回传、重复导入、过期/未来/错误版本、截断/压缩炸弹、token 512 KiB 与解压 2 MiB 上限；JSON 不含 Key/输入文本字段；大型载荷不放 URL；失效配置 Receipt 不得被数据导入成功冒充确认。
- [ ] **Step 2：实现 `LXRECEIPT2:`**。LZFSE JSON，生成时有效期 600 秒，拒绝超过未来 5 秒的生成时间；编码和解码都有大小与条目界限，不使用无限制 NSData 解压。旧 V1 解码保持不变。载荷导入前完成校验，写入失败有反馈且可以重试，重复写入幂等。
- [ ] **Step 3：统一键盘记录门禁**。实际生产调用都显式传 `TypingStatsRecordingContext`，不依赖 `allowsPersonalLearning` 或完全访问来决定本地数字统计。AI/语音替换、直插、正常上屏统一；只记录真实插入内容一次，不将 AI 草稿/候选预览算作上屏。用户退格、实际采用纠错、滑行词各挂一次事件，不把程序化替换删除当作用户退格。保留无痕和密码的严格排除。
- [ ] **Step 4：快捷设置加入「今天 X 字 · 本周 Y 字 · 连续 Z 天」**。隔离时点按生成快照、用本机剪贴板复制（10 分钟过期）并跳回 App。无完全访问不能复制，明确说明原因。共享目录直接打开 `lingxi://typing-stats`。打不开 App 保留手动复制与系统粘贴路径。
- [ ] **Step 5：App 统一处理 URL/系统粘贴**。小 token（URL 总长不超过 8 KiB）可用回调内联；大 token 仅打开导入/统计页面，由用户点击系统 PasteButton，不偷偷读取普通剪贴板。不自动切 AI 服务；显示键盘当前服务与 App 不同时的明确可取消建议。删除的服务不建议切换。
- [ ] **Step 6：传播清除水位**。`LingxiSettings.typingStatsClearedBefore` 可选兼容字段；导出配置自动携带，键盘导入后应用到 store。新鲜度仅在数值成功导入后更新。共享目录不需要导入回执，不把未知权限显示为已开启。
- [ ] **Step 7：运行本机检查并记录无法运行 XCTest/真机的事实**。

## Task 4：完整统计页面、可访问图表与回顾

**Files:** `App/Views/TypingStatsView.swift`、新 `App/Views/Statistics/` 小文件；`App/Views/HomeTestView.swift`、`App/Views/DictionarySettingsView.swift`；按需要增加 `Tests/TypingStatsAnalyticsTests.swift` 的回顾测试。

- [ ] **Step 1：先写纯模型测试**：同期比较、最活跃日、上月/上年范围、无数据不生成假回顾、已关闭月度卡片不再显示、分享模型只含数值元数据；表格与图形使用同一份数据。
- [ ] **Step 2：页面编排**。顶部日/周/月/年/全部与范围翻页；禁止未来。隔离且从未导入时展示操作空状态而不是一排 0；显示更新时刻与明确的「带回最新数据」步骤。录制暂停与旧数据可浏览分别表示。首页统计入口显示真实本周字数。
- [ ] **Step 3：图表和指标**。四项字数/时长/速度/删除率，附同期差异；趋势有均值线、触摸选中数值（chartOverlay）；年度热力日历可点日期；24 时段、方案比例与 AI 分布使用单序列水平/竖直条形与直接文字，避免伪多色分类。提供明细表和图表可访问标签。保留现有习惯、易混音、校准和领域分区，但拆为聚焦小视图，避免一个巨型 ViewBuilder。
- [ ] **Step 4：颜色验证**。图形取单一 Design accent，浅/深色分别在实际 surface 上运行 dataviz validator；热力采用明确的单色递进。若现有 accent 失败，专用 chart token 从已验证蓝色斜坡选值，不改整个品牌。无双轴、无颜色独占含义、不引入 App LazyVGrid。无法运行模拟器时注明视觉未验收。
- [ ] **Step 5：导出/清除**。系统 CSV FileDocument，一天一行；转义分隔符并避免公式注入。全部清除或清除指定日之前都需确认；失败留在页内并保留数据。统计清除不擅自清空按键校准/词库；校准有独立确认。
- [ ] **Step 6：月度与年度回顾**。上月卡片可关闭，按月份保存关闭状态；年度独立页可选择已有年份。分享图片由本机生成，只含数值/日期/公开标题，不含正文、Key、头像邮箱。仅用户点分享才调系统分享面板；不自动发到外部服务。标明统计覆盖范围与更新时刻，不能把不完整回传说成完整全年。
- [ ] **Step 7：静态检查、纯模型测试源码检查与差异检查**。

## Task 5：AI 用量/余额页面与服务编辑闭环

**Files:** 新 `App/Services/AIServiceBalanceStore.swift`、`App/Views/AI/AIUsageDashboardView.swift`；`AppState.swift`、`AIServiceEditorView.swift`、`AISettingsView.swift`、`AIHistoryAndUsageView.swift`。

- [ ] **Step 1：先覆盖纯策略测试**：5 分钟内同一连接同一 Key 不重复查询；连接/Key 改变不复用状态；失败也节流；服务删除、页退出取消；80%/100% 预算边界；未知/无上限/余额不足不会混淆。
- [ ] **Step 2：App 私有余额 store**。按完整协议/地址/认证 Header/Key 哈希识别状态，不存明文 Key；并发请求合并；刷新结果只属于发起它的连接。状态为未查询、刷新中、不支持、未知、金额或无限额度；失败不更新 AI 配置/交接指纹。
- [ ] **Step 3：接入编辑页和当前卡片**。每 Key 显示对应币种金额/上限与更新时间；测试连接后刷新该 Key；进入助手页刷新已配置的支持服务，按 5 分钟节流。未保存草稿结果不污染其他服务，改 Header/Key 时旧状态失效。编辑每服务月度预算，保留零为不限。
- [ ] **Step 4：用量页面**。可选时间范围、按服务/模型/任务分组；总调用、生成字数、真实/估算 Token 和参考费用来自 400 天汇总，最近 500 明细单独说明。保留现有生成历史与继续写作。预算明确币种和估算性质，不把未知余额标为 0，不把本机片面账本冒充服务商扣费账单。隔离时说明键盘用量截至哪次回传。
- [ ] **Step 5：检查第一批兼容性**。服务新增/删除/切换、草稿取消、Key 测试、回执建议、任务路由保持；服务和模型选择仍 iOS16 可用。
- [ ] **Step 6：运行本机检查，并整理实际页面入口/权限说明**。

## Task 6：全批次复核与交付记录

- [ ] 对照本计划和批准设计逐项核对，不用「有入口」代替真实数据流。
- [ ] 独立审查所有新增统计、清除/导入、账本/余额和 UI 集成；确认问题进入修复与复核闭环。
- [ ] 将并行产品审查中的确认问题整理为下一份具体修复计划，继续实施；不把审查建议自动扩展成未验证的新网络能力或新权限。
- [ ] 更新 README、DESIGN、配置交接说明和 `docs/STATISTICS_ACCOUNTING_VALIDATION.md`，写明新功能、系统粘贴回退、仍未编译/签名/真机、余额接口未实测限制。
- [ ] 最终实际执行：`python -X utf8 -B Tools/verify_swift_integrity.py`；`python -X utf8 -B -m unittest discover -s Tests -p 'test_*.py' -v`；`python -X utf8 -B Tools/engine_prototype.py`；`git diff --check`。后端如有修复再运行它自己的 self-test/backup-drill。
- [ ] 不提交、不推送、不生成或发布伪造 IPA；保留精确的本地检查证据以及 macOS/个人签名的验收步骤。
