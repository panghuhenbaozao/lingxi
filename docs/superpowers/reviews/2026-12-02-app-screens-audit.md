# 灵犀（Lingxi）iOS App 全量页面可达性、产品缺陷与 UI/UX 工艺审计报告

- **审计日期**：2026-12-02
- **审计范围**：`D:\Lingxi\App\Views\` 全部 **50 个 SwiftUI 视图文件（117 个 `View` 结构体）**、`D:\Lingxi\App\LingxiApp.swift`、`D:\Lingxi\App\ViewModels\AppState.swift`、`D:\Lingxi\App\Services\AIServiceBalanceStore.swift`、`D:\Lingxi\Shared\KeyboardSettingsCatalog.swift`、`D:\Lingxi\Shared\DesignTokens.swift`、`D:\Lingxi\Shared\KeyboardConfigTransfer.swift`
- **构建与分发约束**：
  - 部署目标：**iOS 16.0**，Swift 5.0（`project.yml`）
  - 分发形态：**个人签名 / 侧载优先**（App 与键盘扩展通常无共享 App Group，`AppGroup.isAvailable == false`；配置通过 `LXBRIDGE1:` 单向传给键盘，统计与 AI 用量通过 `LXRECEIPT2:` 回传给 App）
  - 固定 5 Tab 架构与索引不可变更：`0 键盘 (HomeTestView)`、`1 外观 (ThemeStudioView)`、`2 助手 (AISettingsView)`、`3 常用 (ClipboardPhrasesView)`、`4 设置 (DictionarySettingsView)`
  - 零新增第三方依赖、零新增 Entitlements、不引入 Sign in with Apple

---

## 执行摘要（Executive Summary）

本次对全 App **50 个视图文件 / 117 个 SwiftUI 视图结构体** 进行了逐文件、逐行代码审计与可达性追踪。整体来看，灵犀在本地优先隐私叙事、个人签名配置交接机制（`ConfigurationDeliveryCard` / `LXBRIDGE1:` / `LXRECEIPT2:`）和 AI 工作流广度上投入很深，但快速叠加功能导致以下结构性问题：

| 严重级别 | 确认缺陷数 | 核心风险概览 |
| :--- | :---: | :--- |
| **P0（编译失败 / 数据损毁 / 崩溃）** | **3 项（含 8 处编译错误）** | 8 处 iOS 17 专属 `.topBarTrailing` 导致 iOS 16.0 编译失败；`WritingEditorView` 表单同行三按钮无 `.buttonStyle` 导致点「保存」触发「粘贴」覆盖整篇文稿；`PipelineEditorSheet` 删除步骤时的数组越界崩溃隐患 |
| **P1（功能失效 / 死页面 / 假成功 / 暗黑反转）** | **13 项** | 3 处模态弹窗叠弹窗静默失效；`lingxi://voice-warmup` 写入无人消费的状态；2 个完全不可达死视图 + 1 个仅靠深度链接才能打开的视图；个人签名脏状态漏刷导致「已接收」误报；3 处 Toast 被打开中的 Sheet 遮挡；7 处忽略 `addQuickPhrase` 失败返回值的假成功提示；暗黑模式主页面与卡片明度反转 |
| **P2（搜索盲区 / 无障碍 / 小屏布局 / 过期文案）** | **14 项** | `KeyboardSettingsCatalog` 缺失账号/权限/诊断/外观/双链/上下滑等高频入口；11 处过期 Tab/按钮名称；6 个 AI 工作室未配置密钥时仅灰掉按钮无引导；icon-only 按钮与滑块缺失 `accessibilityLabel`；多处 `<44pt` 触控区与固定字号阻断 Dynamic Type；iPhone SE 按钮行溢出；未确认全滑删除 |

> **正面确认（避免误报）**：
> - 全量 50 个视图文件与 `Shared/` 中的 SF Symbols 已逐一核对，未发现 iOS 17+（SF Symbols 5）独占符号。
> - 多处 `.font(.caption.monospaced())` 调用的是 iOS 15.0+ 的 `Font.monospaced()`，而非 iOS 16.4+ 的 `View.monospaced()`，可正常在 iOS 16.0 编译。

---

## 一、全量页面与视图可达性清单（50 文件 / 117 视图）

### 1.1 全局入口拓扑

- **根容器**：`App/Views/ContentView.swift:3` (`ContentView`)
  - **Tab 0**：`HomeTestView`（键盘）
  - **Tab 1**：`ThemeStudioView`（外观）
  - **Tab 2**：`AISettingsView`（助手）
  - **Tab 3**：`ClipboardPhrasesView`（常用）
  - **Tab 4**：`DictionarySettingsView`（设置）
- **全局 Sheet 与 Alert**（`ContentView.swift:51-101`）：
  - `showPermissionsCenter` → `PermissionsCenterSheet`
  - `showConfigurationTransfer` → `KeyboardConfigurationTransferView`
  - `showVoiceTranslator` → `VoiceLiveTranslatorView`
  - `showScreenshotVision` → `ScreenshotVisionView`
  - `showKeyboardDataImport` → `KeyboardDataImportView`（**App 内无任何按钮触发，仅深链可达**）
  - `showTypingStats` → `TypingStatsView`
  - `showAccountSheet` → `CloudAccountView`
  - `keyboardServiceSuggestion` → 键盘与 App AI 服务切换建议 Alert
- **URL Scheme 深链**（`App/LingxiApp.swift:17-88`）：
  - `lingxi://keyboard-receipt` → `appState.importKeyboardData(from:)`（静默导入回执，Toast 提示）
  - `lingxi://keyboard-data` → `appState.showKeyboardDataImport = true`
  - `lingxi://typing-stats` → `appState.showTypingStats = true`
  - `lingxi://auth-callback` → `handleCloudAuthCallback(url)`
  - `lingxi://ai-settings` → `appState.requestedTab = 2` + `revealAIServices = true`
  - `lingxi://permissions` → `appState.showPermissionsCenter = true`
  - `lingxi://voice-warmup` → `appState.requestedTab = 0` + 写 `appState.voiceEngineBannerMessage`（**无人渲染，见 P1-3**）
  - `lingxi://voice-translate` → `appState.showVoiceTranslator = true`
  - `lingxi://screenshot-ai` → `appState.showScreenshotVision = true`
- **设置搜索目录**（`Shared/KeyboardSettingsCatalog.swift:4-75`，12 个 `KeyboardSettingsPage`）：
  - `.aiServices` → 跳转 Tab 2 并展开 AI 服务
  - `.scheme` → `SchemeLayoutSettingsView`
  - `.feel` → `KeyboardFeelSettingsView`
  - `.toolbar` → `ToolbarSettingsView`
  - `.smart` → `SmartInputSettingsView`
  - `.fuzzy` → `FuzzyPinyinSettingsView`
  - `.lexicon` → `LexiconAndLocationHubView`
  - `.autopilot` → `AIAutopilotHubView`
  - `.stats` → `TypingStatsView`
  - `.sync` → `DataSyncAndBackupHubView`
  - `.vault` → `SecureVaultSubView`
  - `.guide` → `UsageGuideAndDiagnosticsView`

### 1.2 全部 50 个视图文件可达性矩阵

#### A. 根目录视图文件（`App/Views/*.swift`，23 个文件）

| 文件（行数） | 包含的 `View` 结构体 | 到达路径 | 可达状态 |
| :--- | :--- | :--- | :--- |
| `AccountEntryViews.swift` (49L) | `AccountSummaryRow`, `AccountToolbarButton` | Tab 0/1/2/3 Toolbar + Tab 4 顶部账号行 | 可达 |
| `AdaptiveKeyboardSizeSection.swift` (39L) | `AdaptiveKeyboardSizeSection` | Tab 4 → 输入方案与布局 / 手感与手势 | 可达 |
| `AppleAccountComponents.swift` (632L) | `UserAvatarView`, `AppleStyleSignInSheet` | `AccountEntryViews` / `CloudAccountView` 登录弹窗 | 可达（**含 P0 `.topBarTrailing` 编译错**） |
| `BackupSettingsView.swift` (467L) | `BackupSettingsView` | Tab 4 → 同步与备份 → 加密备份与换机恢复 | 可达 |
| `ClipboardPhrasesView.swift` (2454L) | `ClipboardPhrasesView`, `CrossDeviceRelaySubView`, `EmojiKaomojiCatalogSubView`, `SecureVaultSubView`, `CustomSwipeKeymapEditorView`, `VaultItemEditorSheet`, `PersonalFillCardsSubView`, `PersonalFillCardEditorSheet`, `DraftRecoverySubView`, `SocialScriptBankSubView` | Tab 3 根页及「更多」子页；但 `SecureVaultSubView` 仅由 Tab 4 `.vault` 进入，`CustomSwipeKeymapEditorView` 仅由 Tab 4 → 手感与手势进入 | 可达（**含 P0 `.topBarTrailing` 编译错、死 Sheet `showVoiceStudio`**） |
| `CloudAccountView.swift` (758L) | `CloudAccountView` | Tab 0/1/2/3 右上角头像 Sheet + Tab 4 顶部账号行 Push | 可达 |
| `ContentView.swift` (103L) | `ContentView` | `LingxiApp` 根视图 | 可达 |
| `DictionarySettingsView.swift` (1436L) | `DictionarySettingsView`, `SchemeLayoutSettingsView`, `KeyboardFeelSettingsView`, `LexiconAndLocationHubView`, `DataSyncAndBackupHubView`, `UsageGuideAndDiagnosticsView`, `SmartInputSettingsView`, `FuzzyPinyinSettingsView`, **`StylishFontSettingsView`**, `LexiconSettingsView` | Tab 4 根页与子页 | **部分不可达**：`StylishFontSettingsView`（720L）为 `private struct` 且 **0 调用方** |
| `HomeTestView.swift` (227L) | `HomeTestView` | Tab 0 根页 | 可达 |
| `KeyboardConfigurationTransferView.swift` (168L) | `ConfigurationDeliveryCard`, `KeyboardConfigurationTransferView` | Tab 0/1/2/3/4 配置交接卡片 → 全局 Sheet | 可达 |
| `KeyboardDataImportView.swift` (64L) | `KeyboardDataImportView` | 仅 `lingxi://keyboard-data` 深链触发 `ContentView.swift:67` | **App 内完全不可达（仅深链）** |
| `KeyboardSettingsTryoutSection.swift` (21L) | `KeyboardSettingsTryoutSection` | Tab 4 → 输入方案与布局 / 手感与手势 / 智能输入与隐私 | 可达 |
| `LingxiComponents.swift` (472L) | `LXCard`, `LXGroupCard`, `LXSectionLabel`, `LXCleanRow`, `LXIconTile`, `LXTag`, `LXRemovableChip`, `LXAddFieldRow`, `LXToggleRow`, `LXNavRow`, `LXEmptyState`, `LXCapsuleButtonLabel` | 全局通用设计组件 | 全部被引用 |
| `LocalDiagnosticsView.swift` (74L) | `LocalDiagnosticsView` | Tab 4 底部「本机诊断与使用支持」 + `PermissionsCenterSheet` | 可达（**未编入设置搜索目录**） |
| `LocationLexiconView.swift` (281L) | `LocationLexiconView` | Tab 4 → 个人词库与地名 → 附近常用地名 | 可达 |
| `OnboardingGuideView.swift` (111L) | `OnboardingGuideView` | Tab 0「启用步骤」Sheet + Tab 4 → 使用指南 | 可达 |
| `PermissionsCenterSheet.swift` (191L) | `PermissionsCenterSheet` | Tab 0 左上角盾牌 / Tab 4 顶部权限行 / `lingxi://permissions` | 可达（但从 `ScreenshotVisionView` 点击静默失效） |
| `ScreenshotVisionView.swift` (829L) | `ScreenshotVisionView` | Tab 2「截屏识图」/ `lingxi://screenshot-ai` | 可达（**含 P0 `.topBarTrailing` 编译错**） |
| `SustainabilityHubView.swift` (590L) | `SustainabilityHubView` | Tab 4 → 使用指南与共享诊断 → 词库健康与维护中心 | 可达 |
| `ThemeStudioView.swift` (958L) | `ThemeStudioView`, `ThemeColorPaletteView`, `ThemeWallpaperAndKeyDetailView`, `ThemeCommunityShareView` | Tab 1 根页与 3 个子页 | 可达 |
| `ToolbarSettingsView.swift` (387L) | `ToolbarSettingsView` | Tab 1「顶栏按钮排序与显示」+ Tab 4 `.toolbar` | 可达 |
| `TypingStatsView.swift` (662L) | `TypingStatsView` | Tab 0「打字统计」/ Tab 4 `.stats` / `lingxi://typing-stats` | 可达 |
| `VoiceLiveTranslatorView.swift` (832L) | `VoiceLiveTranslatorView` | Tab 2「实时语音同传」/ `lingxi://voice-translate` | 可达（**含 P0 `.topBarTrailing` 编译错**） |

#### B. AI 模块视图文件（`App/Views/AI/*.swift`，25 个文件）

| 文件（行数） | 包含的 `View` 结构体 | 到达路径 | 可达状态 |
| :--- | :--- | :--- | :--- |
| `AIAutoInsightView.swift` (311L) | `AIAutoInsightView` | Tab 2 → 智能画像诊断 | 可达 |
| `AIAutopilotHubView.swift` (644L) | `AIAutopilotHubView` | Tab 2 → 输入调优与托管 + Tab 4 `.autopilot` | 可达 |
| `AIHistoryAndUsageView.swift` (458L) | `AIHistoryAndUsageView` | Tab 2 → 生成历史 | 可达 |
| `AIModelAndChannelSheets.swift` (401L) | **`AIModelPickerSheet`**, `AICustomHeadersSheet` | `AICustomHeadersSheet` 由 `AIServiceEditorView` 弹出；**`AIModelPickerSheet`（18-309L）0 调用方** | **部分死代码**：`AIModelPickerSheet` 完全不可达（**且含 P0 `.topBarTrailing` 编译错**） |
| `AIMultiModelCouncilView.swift` (766L) | `AIMultiModelCouncilView` | Tab 2 → 多模型圆桌 | 可达 |
| `AIOfflineLinterView.swift` (462L) | `AIOfflineLinterView` | Tab 2 → 离线文字检查 | 可达 |
| `AIParameterizedRunnerView.swift` (460L) | `AIParameterizedRunnerView` | Tab 2 → 参数化模板 + `WritingLibraryView` 模板详情 Sheet | 可达 |
| `AIPipelineStudioView.swift` (536L) | `AIPipelineStudioView`, `PipelineRunnerSheet`, `PipelineEditorSheet` | Tab 2 → 链式流水线 | 可达（**含 P0 越界崩溃隐患 & P1 去微调失效**） |
| `AIPrivacyAndBenchmarkViews.swift` (367L) | `AIPrivacyShieldView`, `AIRouteBenchmarkSheet` | Tab 2 → 隐私脱敏护盾；`AIRouteBenchmarkSheet` 由 `AISettingsView` 弹出 | 可达 |
| `AIPromptsWorkshopView.swift` (1111L) | `AIPromptsWorkshopView`, `KeyboardAISkillsLayoutSheet`, `BuiltinSkillDetailSheet`, `CustomPromptEditorSheet`, `AIPromptMarketplaceSheet` | Tab 2 → 键盘技能与指令 | 可达（**含 P0 `.topBarTrailing` 编译错**） |
| `AIServiceComponents.swift` (182L) | `AIServiceIconView`, `AIRoutePickerList`, `AIServiceSwitcherSheet`, `AITaskRoutingView`, `AITaskRoutePicker`, `AIGenerationSettingsView` | Tab 2 服务管理子页与弹窗 | 可达 |
| `AIServiceEditorView.swift` (395L) | `AIServiceEditorView` | Tab 2 → 编辑/新增 AI 服务 Sheet | 可达 |
| `AIServiceModelBrowser.swift` (105L) | `AIServiceModelBrowser` | `AIServiceEditorView` → 选择模型 | 可达 |
| `AISettingsView.swift` (368L) | `AISettingsView` | Tab 2 根页 | 可达 |
| `AIStyleAndContextView.swift` (886L) | `AIStyleAndContextView`, `StyleDNACompareSheet`, `StyleDNAClonerSheet`, `ContextCardEditorSheet` | Tab 2 → 文风与知识卡 | 可达 |
| `AIToneAndDiffStudioView.swift` (580L) | `LXDiffHighlightText`, `AIToneAndDiffStudioView` | Tab 2 → 语气微调与对比（`LXDiffHighlightText` 也被 `VoiceLiveTranslatorView` 复用） | 可达 |
| `AITranslationStudioView.swift` (478L) | `AITranslationStudioView` | Tab 2 → 翻译与对照 | 可达 |
| `AIUsageDashboardView.swift` (314L) | `AIUsageDashboardView` | Tab 2 → 用量、费用与余额 | 可达 |
| `AIWorkbenchSheet.swift` (1808L) | `AIWorkbenchSheet`, `AIWorkbenchThreadsSheet`, `SystemPromptInspectorSheet` | Tab 2 → 写作对话 / 博弈军师 / 跨渠道 PK / 快捷动作 Sheet | 可达（**含 2 处 P0 `.topBarTrailing` 编译错**） |
| `AIWritingStudioView.swift` (754L) | `AIWritingStudioView`, `WritingTemplateRunnerSheet` | Tab 2 → 场景模板写作 | 可达（**含 P1 微调失效**） |
| `LibraryRecordEditor.swift` (99L) | `LibraryRecordEditor` | `WritingLibraryView` 新增/编辑素材与术语 Sheet | 可达 |
| `LXMarkdownMessageView.swift` (149L) | `LXMarkdownMessageView` | `AIWorkbenchSheet` 消息气泡渲染 | 可达 |
| `ObsidianVaultGraphView.swift` (880L) | `ObsidianVaultGraphView`, `ObsidianInteractiveGraphCanvas`, `ObsidianNoteDetailSheet`, `ObsidianNewNoteSheet` | Tab 2 → 双链记忆库 | 可达 |
| `WritingEditorView.swift` (125L) | `WritingEditorView` | `WritingLibraryView` 点击文稿 Sheet | 可达（**含 P0 误覆写正文 Bug**） |
| `WritingLibraryView.swift` (212L) | `WritingLibraryView` | Tab 2 → 文稿与项目资料 + Tab 3 右上角放大镜 Push | 可达 |

#### C. 统计组件视图文件（`App/Views/Statistics/*.swift`，2 个文件）

| 文件（行数） | 包含的 `View` 结构体 | 到达路径 | 可达状态 |
| :--- | :--- | :--- | :--- |
| `Statistics/TypingStatsComponents.swift` (540L) | `TypingStatsMetricGrid`, `TypingStatsTrendChart`, `TypingStatsHeatmap`, `TypingStatsHourlyChart`, `TypingStatsSchemeList`, `TypingStatsRecordsView`, `TypingMonthRecapCard`, `TypingStatsDailyTableView`, `TypingStatsAIUsageSummary` | `TypingStatsView` 子组件 | 全部被引用 |
| `Statistics/TypingYearRecapView.swift` (178L) | `TypingYearRecapView`, `TypingYearShareCard` | `TypingStatsView`「年度回顾」Push | 可达 |

---

## 二、CONFIRMED DEFECTS（已确认缺陷，按严重程度分级）

### P0 — 编译失败、数据损毁与崩溃级缺陷

#### [P0-1] 8 处使用 iOS 17.0 专属 `ToolbarItemPlacement.topBarTrailing`，在 iOS 16.0 部署目标下直接编译报错
- **涉及位置**：
  1. `App/Views/AppleAccountComponents.swift:460`（`AppleStyleSignInSheet`）
  2. `App/Views/ClipboardPhrasesView.swift:1350`（`SecureVaultSubView`）
  3. `App/Views/ScreenshotVisionView.swift:118`（`ScreenshotVisionView`）
  4. `App/Views/VoiceLiveTranslatorView.swift:380`（`VoiceLiveTranslatorView`）
  5. `App/Views/AI/AIModelAndChannelSheets.swift:180`（`AIModelPickerSheet` — 该视图本身亦为死代码）
  6. `App/Views/AI/AIPromptsWorkshopView.swift:140`（`AIPromptsWorkshopView`）
  7. `App/Views/AI/AIWorkbenchSheet.swift:192`（`AIWorkbenchSheet`）
  8. `App/Views/AI/AIWorkbenchSheet.swift:1799`（`SystemPromptInspectorSheet`）
- **根因**：`ToolbarItemPlacement.topBarTrailing` 仅在 iOS 17.0+ 引入；`project.yml` 的 `IPHONEOS_DEPLOYMENT_TARGET` 为 `16.0`，且 `Tools/verify_swift_integrity.py` 未拦截 `.topBarTrailing`/`.topBarLeading`，导致这 8 处漏网。
- **修复**：全部替换为 iOS 14.0+ 兼容的 `.navigationBarTrailing`（或对 `AIModelPickerSheet` 直接删除死代码），并在 `Tools/verify_swift_integrity.py` 增加对 `.topBarTrailing` / `.topBarLeading` 的静态检查。

#### [P0-2] `WritingEditorView` 表单同行 3 个按钮未设置 `.buttonStyle`，点「保存」或「复制正文」会同时触发「粘贴」并覆写整篇文稿
- **涉及位置**：`App/Views/AI/WritingEditorView.swift:39-48`
- **现象与机制**：
  ```swift
  HStack {
      Button("粘贴") {
          if let text = ConcealedPasteboard.readNonConcealedStringForUserPaste() { model.edit(text: text) }
          else { message = "剪贴板为空或受隐私保护" }
      }
      Spacer()
      Button("复制正文") { UIPasteboard.general.string = model.draft.text; message = "已复制正文" }
      Spacer()
      Button("保存") { _ = model.flush() }
  }
  ```
  在 SwiftUI `Form` / `List` 的同一行中，默认 `ButtonStyle` 会将整行注册为单一触控目标，点击行内任意按钮都会按顺序触发该行内**全部**按钮的 Action。结果用户点击「保存」或「复制正文」时，系统会先执行「粘贴」，直接用当前系统剪贴板文本**无确认覆写**用户的整篇 `model.draft.text`，随后再把被覆写的内容复制回去并落盘保存！
- **修复**：为该 `HStack` 或每个按钮显式添加 `.buttonStyle(.borderless)`（或 `LXCapsuleButtonStyle`），同时将「粘贴」语义明确为「覆盖粘贴」或「追加到文末」，避免意外清空长文。

#### [P0-3] `PipelineEditorSheet` 删除串联步骤时的数组索引越界崩溃隐患
- **涉及位置**：`App/Views/AI/AIPipelineStudioView.swift:478-503`
- **现象与机制**：`ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in ... }` 通过值捕获枚举下标 `idx`，并在 `TextField` / `Toggle` 中构造 `Binding(get: { steps[idx].name }, set: { steps[idx].name = $0 })`，同时在第 499 行允许执行 `steps.remove(at: idx)`。在 SwiftUI 列表删除动画重渲染帧中，旧视图的 Binding `get` 会再次用旧 `idx` 访问已缩短的 `steps` 数组，触发 `Fatal error: Index out of range` 崩溃。
- **修复**：改为直接绑定元素 `ForEach($steps)`（利用 `AIPromptPipelineStep: Identifiable`）并通过 `id` 查找序号与执行 `steps.removeAll { $0.id == step.id }`。

---

### P1 — 功能失效、静默丢弃、死页面、假成功与暗黑模式缺陷

#### [P1-1] `ScreenshotVisionView` 顶部权限盾牌按钮点击完全无反应（Sheet 叠 Sheet 冲突）
- **涉及位置**：`App/Views/ScreenshotVisionView.swift:118-125` 与 `App/Views/ContentView.swift:51-66`
- **现象与机制**：`ScreenshotVisionView` 是通过 `ContentView.swift:63` 的 `.sheet(isPresented: $appState.showScreenshotVision)` 弹出的。右上角盾牌按钮直接设置 `appState.showPermissionsCenter = true` 而没有先关闭自身；同一宿主视图上已有展示中的 Sheet 时，UIKit 会直接忽略第二个 `.sheet` 请求（对比 `OnboardingGuideView.swift:66-70` 与 `PermissionsCenterSheet.swift:68-72` 均采取了先 `dismiss()` 再延迟 350ms 触发的写法）。
- **修复**：点击盾牌后先 `streamTask?.cancel(); dismiss()`，再通过 `Task { @MainActor in try? await Task.sleep(nanoseconds: 350_000_000); appState.showPermissionsCenter = true }` 打开权限中心（或在 `ScreenshotVisionView` 内部挂载本地 Sheet）。

#### [P1-2] `PipelineRunnerSheet` 与 `WritingTemplateRunnerSheet` 的「去微调 / 微调」按钮无法打开写作对话工作台
- **涉及位置**：`App/Views/AI/AIPipelineStudioView.swift:62-66`、`App/Views/AI/AIWritingStudioView.swift:296-301`、`App/Views/AI/AISettingsView.swift:72-95`
- **现象与机制**：两个子页面在回调中同步将自身 Sheet 状态置空（`runningPipeline = nil` / `activeTemplate = nil`）并在同一主线程 Runloop 周期立即调用 `onSendToWorkbench(draft)`，从而立刻设置父级 `AISettingsView` 的 `sheet = .workbench(0, draft)`。此时子页面的 Sheet 正在退场过渡，UIKit 拒绝呈现 `AIWorkbenchSheet`，用户点击「去微调」后弹窗关闭，什么也没打开。
- **修复**：在置空本地 Sheet 后延迟 ~350–400ms 再回调 `onSendToWorkbench(draft)`，或使用 `.sheet(item:onDismiss:)` 在 `onDismiss` 回调中触发工作台弹出。

#### [P1-3] `lingxi://voice-warmup` 深链写入 `appState.voiceEngineBannerMessage`，但全 App 零视图渲染该提示
- **涉及位置**：`App/LingxiApp.swift:61-70`、`App/ViewModels/AppState.swift:118`、`App/Views/HomeTestView.swift`
- **现象与机制**：当键盘因权限或语音预热跳回主 App 的 `lingxi://voice-warmup` 时，`LingxiApp` 切换到 Tab 0 并把准备进度与结果写入 `appState.voiceEngineBannerMessage`。但全工程没有任何视图读取 `voiceEngineBannerMessage`，用户从键盘被拉回主 App 首页后完全看不到语音预热成功/失败反馈。
- **修复**：在 `HomeTestView` 顶部渲染可关闭的状态横幅（当 `appState.voiceEngineBannerMessage != nil` 时展示，并给出「返回刚才的输入界面」引导），或在完成时同步写入 `appState.globalToastMessage`。

#### [P1-4] 2 个完全不可达死视图 + 1 个仅靠深链可达页面 + 3 处死状态/死组件
- **涉及位置**：
  1. **完全不可达视图 `StylishFontSettingsView`**：`App/Views/DictionarySettingsView.swift:720-761`（`private struct`，0 调用方）。尽管 `Shared/LingxiSettings.swift:333` 仍保留持久化字段 `stylishFontID` 且键盘端可能读取，但主 App 内没有任何入口可供用户选择或关闭花式字体。
  2. **完全不可达死代码 `AIModelPickerSheet`**：`App/Views/AI/AIModelAndChannelSheets.swift:18-309`（292 行，0 调用方）。已被 `AIServiceModelBrowser` 替代，却未清理，且仍携带 P0-1 的 `.topBarTrailing` 编译错误。
  3. **仅深链可达视图 `KeyboardDataImportView`**：`App/Views/KeyboardDataImportView.swift:3-64`、`App/Views/ContentView.swift:67-70`、`App/LingxiApp.swift:39`。在个人签名无共享 App Group 模式下，`AIUsageDashboardView.swift:54-59` 提示用户需要从键盘带回数据，但全 App 没有任何按钮能打开 `showKeyboardDataImport`，用户只能靠键盘端触发 `lingxi://keyboard-data`。
  4. **死 Sheet `showVoiceStudio`**：`App/Views/ClipboardPhrasesView.swift:28, 124-127` 声明了 `@State private var showVoiceStudio = false` 并绑定 `.sheet(isPresented: $showVoiceStudio)`，但全文件从未将其置为 `true`。
  5. **死状态 `showEmailForm`**：`App/Views/AppleAccountComponents.swift:205` 声明了 `@State private var showEmailForm: Bool = false`，零读写。
  6. **死设计令牌 `Design.Typography.SwiftUIFont`**：`Shared/DesignTokens.swift:104-111` 零调用方，且全为不支持 Dynamic Type 的固定字号。
- **修复**：决定 `StylishFontSettingsView` 是挂回「外观/智能输入」还是彻底移除；删除 `AIModelPickerSheet`、`showVoiceStudio`、`showEmailForm`、`SwiftUIFont`；在 `TypingStatsView` 与 `AIUsageDashboardView`（`!AppGroup.isAvailable` 时）提供「从键盘导入回执」按钮直接打开 `appState.showKeyboardDataImport = true`。

#### [P1-5] `ClipboardPhrasesView` 将两个独立控件塞入同一个 `ToolbarItem`，导致 iOS 16 导航栏排版错乱/折叠
- **涉及位置**：`App/Views/ClipboardPhrasesView.swift:71-108`
- **现象与机制**：在单个 `ToolbarItem(placement: .navigationBarTrailing)` 内顺序放置了一个 `NavigationLink`（放大镜）和一个条件分支的 `Menu` / `Button`（省略号或加号），外层没有 `ToolbarItemGroup` 也没有拆成两个 `ToolbarItem`。在 iOS 16 SwiftUI `NavigationStack` 中，单 `ToolbarItem` 接收多个兄弟视图会出现重叠、缺失点击热区或被折叠异常。
- **修复**：改为 `ToolbarItemGroup(placement: .navigationBarTrailing)`，或将放大镜拆为独立 `ToolbarItem(placement: .navigationBarTrailing)`。

#### [P1-6] `ToolbarSettingsView` 分段控件中的「自定义」选项点击后毫无作用并自动弹回
- **涉及位置**：`App/Views/ToolbarSettingsView.swift:51-56, 362-363`
- **现象与机制**：分段控件 `Picker("预设方案", selection: presetBinding)` 枚举了 `ToolbarPreset.allCases`（包含「完整 / 精简 / 自定义」），但当用户从「完整」或「精简」点击「自定义」时，`applyPreset(.custom)` 直接 `return`，导致配置未变、`currentPreset` 仍计算为旧预设，分段指示条立刻弹回。
- **修复**：仅在预设分段控件中展示可主动应用的预设（如「完整 / 精简」），或者点击「自定义」时展开自定义区并给予明确状态/滚动定位，或在标签副标题展示「当前：自定义」状态胶囊而不将其做成假可点分段。

#### [P1-7] 个人签名配置交接脏状态漏更新，导致 `ConfigurationDeliveryCard` 误报「键盘已确认接收」
- **涉及位置**：
  - `App/ViewModels/AppState.swift:560-574`（`addCustomWord`、`deleteCustomWord`、`importCustomWordsTSV`）
  - `App/ViewModels/AppState.swift:923-934`（`importSuggestedPhrases`）
  - `App/Views/ClipboardPhrasesView.swift:340-342`（剪贴板「+存名片」）
  - `App/Views/ClipboardPhrasesView.swift:2036-2174`（`PersonalFillCardsSubView` 新增/编辑/删除/剪贴板建卡）
  - 对比：`Shared/KeyboardConfigTransfer.swift:110-128`（`configurationFingerprint` 明确把 `lingxi_custom_words.json`、`lingxi_phrases.json` 和 `personal_fill_cards.json` 纳入指纹哈希）
- **现象与机制**：在 `!AppGroup.isAvailable` 的个人签名场景下，用户修改自定义短语编码、导入推荐短语或增删个人速填名片后，上述路径**全部漏调** `appState.refreshConfigurationDeliveryStatus()`（且 `AppState` 词条方法也漏调 `scheduleAutoSyncIfNeeded()`），且 `PersonalFillCardsSubView` 甚至未注入 `@EnvironmentObject var appState` 也未放置 `ConfigurationDeliveryCard()`。结果用户看到交接卡片仍显示「键盘已确认接收」，误以为名片/短语已生效。
- **额外误导文案**：`App/Views/AI/AIPromptsWorkshopView.swift:201` 无条件提示 `"已装入 \(added) 条技能并同步键盘"`，在 `!AppGroup.isAvailable` 时构成虚假同步承诺。
- **修复**：所有写入 `lingxi_custom_words.json`、`lingxi_phrases.json`、`personal_fill_cards.json` 的路径统一调用 `appState.refreshConfigurationDeliveryStatus()`；在 `PersonalFillCardsSubView` 顶部加入 `ConfigurationDeliveryCard()`；`AIPromptsWorkshopView:201` 依据 `AppGroup.isAvailable` 区分文案（「已装入，请在配置交接中传给键盘」）。

#### [P1-8] 3 处页面在打开中的 Sheet 内修改父页面的 Toast，导致提示被弹窗完全遮挡（违反 `DESIGN.md §4`）
- **涉及位置**：
  1. `App/Views/AI/WritingLibraryView.swift:116-129`：点击「复制内容」（第 124 行）写入父视图的 `message = "已复制"`，被当前打开的 `detailEntry` Sheet 遮住；且该 Sheet 顶部**没有任何关闭/完成按钮**（用户只能猜下拉关闭）。
  2. `App/Views/AI/ObsidianVaultGraphView.swift:692, 713`（`ObsidianNoteDetailSheet`）：点「保存并同步双向链接」或「复制 .md」后不关闭 Sheet，却调用 `onToast(...)` 在底层父页弹提示，用户看不到任何反馈。
  3. `App/Views/AI/AIWorkbenchSheet.swift:1723`（`AIWorkbenchThreadsSheet`）：左滑删除话题调用 `onNotify("已删除话题")` 写到背后工作台，在话题列表弹窗打开期间不可见。
- **修复**：为每个不立即关闭的 Sheet 内部维护独立 `@State private var sheetToast: String?` 并挂载 `.lxToast($sheetToast)`；为 `WritingLibraryView` 的 `detailEntry` Sheet 增加右上角「完成」按钮。

#### [P1-9] 7 处「存为快捷短语」按钮忽略 `addQuickPhrase` 的 `Bool` 返回值，保存失败仍弹「已存为快捷短语」假成功
- **涉及位置**：
  1. `App/Views/AI/AIHistoryAndUsageView.swift:419-421`
  2. `App/Views/AI/AIMultiModelCouncilView.swift:513-515`
  3. `App/Views/AI/AIPipelineStudioView.swift:338-339`
  4. `App/Views/AI/AIToneAndDiffStudioView.swift:333-334`
  5. `App/Views/AI/AIWorkbenchSheet.swift:771-776`
  6. `App/Views/AI/AIWorkbenchSheet.swift:1135-1136`
  7. `App/Views/AI/AIWritingStudioView.swift:660-661`
  - （正确示范对照：`App/Views/AI/AIParameterizedRunnerView.swift:311` 检查了 `let saved = appState.addQuickPhrase(...)`）
- **现象与机制**：`AppState.addQuickPhrase` 带有 `@discardableResult -> Bool`，当底层存储失败或校验不通过时返回 `false` 并设置 `globalErrorMessage`，但以上 7 处完全忽略返回值，紧接着弹出本地绿色「已存为快捷短语」Toast，造成「假成功 + 底层报错」自相矛盾。
- **修复**：统一改为 `if appState.addQuickPhrase(...) { feedback = "已存为快捷短语" }`。

#### [P1-10] 暗黑模式层级明度反转 & 五大 Tab 页面底色分裂
- **涉及位置**：
  - `Shared/DesignTokens.swift:38-42`：`canvas` 为亮 `#FFFFFF` / 暗 `#161618`；`surface` 为亮 `#F4F5F7` / 暗 `#222226`（**暗黑模式下 `surface` 比 `canvas` 更浅！**）
  - `App/Views/LingxiComponents.swift:15, 33`：`LXCard` 与 `LXGroupCard` 填充使用 `Design.Palette.canvas`（暗黑 `#161618`）
  - 页面底色分裂：
    - 使用 `Color(Design.Palette.surface)` 作为页面底色：`HomeTestView.swift:43`、`KeyboardConfigurationTransferView.swift:131`、`OnboardingGuideView.swift:79`、`AIMultiModelCouncilView.swift:106`、`AIParameterizedRunnerView.swift:77`
    - 使用 `Color(.systemGroupedBackground)` 作为页面底色：`ThemeStudioView.swift:109`、`AISettingsView.swift:71`、`ClipboardPhrasesView.swift:51`、`DictionarySettingsView.swift:60`
- **现象与机制**：在 Dark Mode 下，按 Apple HIG 规范，底层页面背景应是最深（`#000000` 或 `#0E0E10`），浮起卡片应更浅（`#1C1C1E`）。当前在 `HomeTestView`（Tab 0 门面页）等 5 个页面中，页面背景是 `#222226`（更浅灰），而里面的 `LXCard` / `LXGroupCard` 是 `#161618`（更深黑），所有卡片在暗黑模式下呈现**凹陷/挖洞**的视觉反转；同时从 Tab 0 切到 Tab 1/2/3/4 时，整屏背景色在 `#222226` 与 `#000000` 之间剧烈跳变。
- **修复**：新增明确语义令牌 `pageBackground`（亮 `#F4F5F7` / 暗 `#000000` 或 `#0E0E10`）与 `cardSurface`（亮 `#FFFFFF` / 暗 `#1C1C1E`）、`inputFill`（亮 `#F2F3F6` / 暗 `#2C2C2E`），统一所有页面底色与卡片层级。

#### [P1-11] 多处核心交互逻辑缺陷（实时翻译脏 Diff、大爆炸重词错选、名片切类型丢数据、盲测未配密钥可点、置顶不排序、长辈模式锁高不一致）
- **涉及位置与具体表现**：
  1. **语音同传残留旧 Diff**（`App/Views/VoiceLiveTranslatorView.swift:559-620`）：点击「离线去口水」写入 `lastOfflineCleanedOriginal` 后，再次录音、点「翻译这段文字」或手动编辑译文均未清空 `lastOfflineCleanedOriginal`，导致「红绿对照」按钮常驻并用上次的旧文本与本次新译文做错误比对。
  2. **大爆炸分词重复词无法选两次 & 缺编码校验**（`App/Views/ClipboardPhrasesView.swift:723-730, 781-787`）：`selectedBigBangTokens` 用 `[String]` 存词内容而非分词索引，句子含重复词时点一个会同时高亮全部同名词且不能选两次；第 784 行「存入短语」未校验 `LexiconTSVParser.isValidCode(code)` 也未反馈结果。
  3. **新建速填名片切换类型直接清空已输入内容**（`App/Views/ClipboardPhrasesView.swift:2209-2214`）：`PersonalFillCardEditorSheet` 的 `.onChange(of: kind)` 在 `initial == nil` 时无条件重置 `title` 与全部 `fields` 的 `value` 为空字符串，用户先填完几行再改名片类型会静默丢失所有输入。
  4. **跨渠道 PK 未配置密钥时按钮仍可点**（`App/Views/AI/AIWorkbenchSheet.swift:1287`）：`.disabled(pkInput.isEmpty || modelsMissing)` 仅检查 `modelA`/`modelB` 字符串是否为空（默认值非空），未检查 `appState.aiConfig.isConfigured`（或对应 profile 有有效 Key），未配置时点击立刻批量报错。
  5. **对话话题置顶不置顶 & 注释承诺功能缺失**（`App/Views/AI/AIWorkbenchSheet.swift:6, 1728-1732`）：`AIWorkbenchThreadsSheet` 切换 `isPinned` 后未重新排序，`ForEach(threads)` 仍按原顺序展示；文件头注释（第 6 行）宣称的「重命名」与「Markdown 导出」在话题管理弹窗中均不存在。
  6. **长辈模式未锁定 `SchemeLayoutSettingsView` 的「键盘高度」选择器**（`App/Views/DictionarySettingsView.swift:146-150`）：与 `KeyboardFeelSettingsView.swift:208` 和 `AdaptiveKeyboardSizeSection.swift:37` 均在 `elderCareModeEnabled == true` 时禁用高度调节相矛盾，用户改了高度却被长辈模式覆盖。
  7. **余额页下拉刷新立刻结束且被 5 分钟冷却静默吞掉**（`App/Views/AI/AIUsageDashboardView.swift:113-116, 291` + `App/Services/AIServiceBalanceStore.swift:28-34, 60-64`）：`.refreshable` 调用同步的 `balances.refreshAll(...)` 后立即返回，系统刷新菊花瞬间消失；且手动下拉不传 `force: true`，在 5 分钟内（含上次失败）会被冷却策略静默忽略，与第 291 行文案 `"下拉刷新查询"` 矛盾。

#### [P1-12] 同步磁盘/SQLite I/O 与非响应式 `UIPasteboard` 读取直接写在 SwiftUI `body` 内（违反 `DESIGN.md §4`）
- **涉及位置**：
  1. `App/Views/AI/AIServiceEditorView.swift:256-258`：在 `ForEach(keys)` 渲染体中同步调用 `AIServiceHealthStore.lookup(...)`（读取 `UserDefaults` 并 JSON 解码）。
  2. `App/Views/AI/AIAutopilotHubView.swift:196-213`：`adaptiveLearningSection` 在 `body` 求值期直接同步读取 `TypingHabitTracker`、`TouchOffsetCalibrator` 并对全部 `settingTitles.keys` 循环查询 `AICognitiveMemoryDB.shared.getMeta(...)` SQLite。
  3. `App/Views/DictionarySettingsView.swift:1368`：导入弹窗里的「粘贴」按钮写 `.disabled(!UIPasteboard.general.hasStrings)`；`UIPasteboard` 不是响应式状态，弹窗打开期间用户切出去复制内容再回来按钮不会解锁。
- **修复**：状态读取移至 `.onAppear` / `.task` / `onChange` 或缓存到 `@State`/`@Published`；移除 `.disabled(!UIPasteboard.general.hasStrings)`，改为点击时检查并给出弹窗内 Toast 提示。

#### [P1-13] 多处 `.fileExporter` / `.fileImporter` 将用户主动点「取消」当成错误弹窗提示；`WritingLibraryView` / `LibraryRecordEditor` / `AIGenerationSettingsView` 缺少空输入校验
- **涉及位置**：
  1. 用户取消被当成报错：`App/Views/TypingStatsView.swift:76`、`App/Views/AI/AISettingsView.swift:107, 114`、`App/Views/AI/WritingLibraryView.swift:131, 144`（均未过滤 `CocoaError.userCancelled` / `NSUserCancelledError`）。
  2. `App/Views/AI/WritingLibraryView.swift:96-98`：新建项目允许提交空/纯空格标题，且全页**无任何重命名或删除项目的入口**。
  3. `App/Views/AI/LibraryRecordEditor.swift:74`：右上角「保存」按钮未在标题/内容为空时禁用，点击后仅静默报错/无效。
  4. `App/Views/AI/AIServiceComponents.swift:176`（`AIGenerationSettingsView`）：`aiTriggerPrefix` 允许清空为空字符串或纯空格，无合法性校验也无「恢复默认 `@ai`」按钮。
  5. `App/Views/DictionarySettingsView.swift:1249-1256`（`LexiconSettingsView.communitySection`）：若 `CommunityLexiconCatalog.packs` 加载为空，`if packs.isEmpty` 会永远旋转 `ProgressView()`（缺少 `packsLoaded` 标志与空状态）。

---

### P2 — 设置搜索盲区、缺失状态、无障碍、小屏布局与产品体验缺陷

#### [P2-1] `Shared/KeyboardSettingsCatalog.swift` 搜索覆盖存在明显盲区，且 `.aiServices` 行视觉不一致
- **涉及位置**：`Shared/KeyboardSettingsCatalog.swift:4-68`、`App/Views/DictionarySettingsView.swift:18-58`
- **具体问题**：
  1. 用户在设置页搜索框输入以下高频词时返回「没有找到设置」或落点错误：
     - 搜「账号 / 登录 / 头像 / 注销」→ 无结果（`CloudAccountView` 未索引）
     - 搜「权限 / 完全访问 / 麦克风 / 照片 / 相册 / 定位」→ 无结果（`PermissionsCenterSheet` 未索引）
     - 搜「上下滑 / 按键映射 / 布局包」→ 无结果（`CustomSwipeKeymapEditorView` 深藏在「手感与手势」内且未加入关键词）
     - 搜「外观 / 皮肤 / 主题 / 壁纸 / 配色」→ 无结果（Tab 1 未作跨页快捷跳转）
     - 搜「本机诊断」或「诊断」→ 只命中 `UsageGuideAndDiagnosticsView`，**不命中**底部 `LocalDiagnosticsView`（搜索态下第 50 行 `if query.isEmpty` 还直接隐藏了它）
     - 搜「文稿 / 资料库 / 术语 / 双链 / 记忆 / 截屏 / 同传 / 语音」→ 均无结果
  2. **视觉不一致**：`DictionarySettingsView.swift:34-38` 中 `.aiServices` 是 `Button` 而其余 11 项是 `NavigationLink`，导致该行缺少右侧披露箭头（disclosure chevron），在分组列表中显得格格不入。
  3. **标题不统一**：`KeyboardSettingsCatalog` 行标题与目标页 `navigationTitle` 存在割裂：`.lexicon`（「个人词库与地名」→ 目标页标题「词库与实时地标」`DictionarySettingsView.swift:311`），`.sync`（「同步与备份」→ 目标页标题「云同步与加密备份」`DictionarySettingsView.swift:383`）。

#### [P2-2] 11 处过期 Tab 名称与不存在的按钮名称误导用户
- **涉及位置**：
  - 仍称 Tab 2（实际名「助手」）为「AI 智脑」或「AI」页：
    - `App/Views/BackupSettingsView.swift:356`（「AI 智脑配置」）
    - `App/Views/DictionarySettingsView.swift:675`（「在『AI 智脑 → 智能画像诊断』里」）
    - `App/Views/AI/AIMultiModelCouncilView.swift:168`（「在『AI 智脑』首页配置」）
    - `App/Views/AI/AIWorkbenchSheet.swift:1630`（「回到『AI 智脑』配置好模型」）
    - `App/Views/ScreenshotVisionView.swift:681`（「请先到『AI』页填写」）
  - 仍称 Tab 3（实际名「常用」）为「工具」页：
    - `App/Views/ClipboardPhrasesView.swift:993`（「打开『工具』页时自动接收」）
  - 引用已改名的设置入口：
    - `App/Views/CloudAccountView.swift:365`（「设置 → 云同步与加密备份」，目录实际叫「同步与备份」）
    - `App/Views/SustainabilityHubView.swift:461`（「设置 → 词库与实时地标 → 词库管理」，目录实际叫「个人词库与地名」）
  - 引用不存在的按钮文案：
    - `App/Views/AI/AIAutopilotHubView.swift:460, 517`（称「AI 深度读库并全权调优」与「立即调优」，实际按钮名为「深度分析与调优」与「本机分析」）
    - `App/Views/AI/ObsidianVaultGraphView.swift:263`（称「用我的 API 全库自学习演化」，实际按钮名为「API 自学习」）

#### [P2-3] 数据驱动视图的空状态、未配置密钥引导与数量上限表达缺失
- **涉及位置**：
  1. **6 个 AI 工作室未配置密钥时仅灰掉主按钮，无行内原因说明与直达配置入口**：
     - `App/Views/AI/AIMultiModelCouncilView.swift:281`
     - `App/Views/AI/AIParameterizedRunnerView.swift:291`
     - `App/Views/AI/AIPipelineStudioView.swift:234`
     - `App/Views/AI/AIToneAndDiffStudioView.swift:279, 465`
     - `App/Views/AI/AITranslationStudioView.swift:219`
     - `App/Views/AI/AIWritingStudioView.swift:437, 625`
     - （对比 `AIWorkbenchSheet.swift:485` 与 `VoiceLiveTranslatorView.swift:665` 则有清晰的未配置提示卡片）
  2. **`ObsidianNoteDetailSheet` 笔记不存在时空屏**：`App/Views/AI/ObsidianVaultGraphView.swift:649-651`，当 `note == nil` 时渲染一个空白的 `List`，缺少空状态或错误提示。
  3. **`AIUsageDashboardView` 清空按钮缺禁用态与反馈**：`App/Views/AI/AIUsageDashboardView.swift:102, 118`，记录为空时「清空用量记录」仍可点，且确认清空后没有 Toast 确认。
  4. **`TypingYearRecapView` 渲染失败静默无响应 + 两步分享冗余**：`App/Views/Statistics/TypingYearRecapView.swift:72-84`，`renderShareImage` 返回 `nil` 时点击毫无反馈；成功时要求用户先点「生成分享图片」再点「分享图片」。
  5. **自学习词条计数上限被展示为精确总数**：`App/Views/DictionarySettingsView.swift:282` 与 `App/Views/TypingStatsView.swift:589` 直接显示 `appState.userWords.count`，而 `AppState` 仅加载最近 250 条，超过 250 条时应标注 `250+` 或显示真实总量。

#### [P2-4] 无障碍缺陷：缺失 `accessibilityLabel`、色盲不友好状态、阻断 Dynamic Type 的固定字号与 `<44pt` 触控区
- **缺失 `accessibilityLabel` / `accessibilityValue`**：
  - `App/Views/AI/AIPromptsWorkshopView.swift:747-761`：10 个图标选择按钮无 `accessibilityLabel`（VoiceOver 仅朗读原始 SF Symbol 英文名或“按钮”）。
  - `App/Views/AI/AIPipelineStudioView.swift:462-472`：8 个图标选择按钮无 `accessibilityLabel` 且无 `.isSelected` trait。
  - `App/Views/AI/AIPromptsWorkshopView.swift:420-425`：`Toggle("", isOn: ...)` 空白标签且未设置技能名称作为 `accessibilityLabel`。
  - `App/Views/AI/AIWorkbenchSheet.swift:1363-1375`：跨渠道 PK 模型下拉图标 `Menu` 无 `accessibilityLabel`。
  - `App/Views/AI/AIOfflineLinterView.swift:272-283`：分数环未合并为单一无障碍元素并播报「文字健康评分 X 分」。
  - `App/Views/AI/ObsidianVaultGraphView.swift:551-579`（`ObsidianInteractiveGraphCanvas`）：图谱节点缺少关联连线数量的无障碍语义。
  - 滑块缺失可读标签/步进值：`App/Views/AI/AIToneAndDiffStudioView.swift:428, 441`（正式度/篇幅滑块）、`App/Views/AI/AIServiceComponents.swift:168`（温度滑块）。
- **仅靠颜色传达状态（无图标/文字辅助）**：
  - `App/Views/AI/AIHistoryAndUsageView.swift:161-163, 376-378`：TTFT 首字延迟仅以绿/黄/红文字色表达快慢。
  - `App/Views/SustainabilityHubView.swift:163-164, 183-194`：`metricBox` 超阈值仅把数字变橙色，缺少告警图标或文字说明。
- **触控区低于 Apple HIG 44×44pt 最小标准**：
  - `App/Views/CloudAccountView.swift:216`（头像色块 `32×32`）
  - `App/Views/AI/AIAutopilotHubView.swift:489`（置顶图钉按钮 `28×28`）
  - `App/Views/AI/AIServiceEditorView.swift:252`（删除 Key 原始 `minus.circle` 图标无扩热区）
  - `App/Views/AI/AITranslationStudioView.swift:110`（互换语言按钮 `38×38`）& `171`（原始朗读图标）
  - `App/Views/AI/AIWorkbenchSheet.swift:392`（新建话题 `28×28`）、`572`（删除附带图片 `xmark.circle.fill`）、`1258`（PK 互换 `32×32`）、`1371`（PK 模型下拉 `30×30`）
  - `App/Views/TypingStatsView.swift:493`（重置按钮 `minHeight: 32`）
- **固定像素字号 `.font(.system(size: ...))` 阻断 Dynamic Type**（已排除拟真键盘预览与固定尺寸分享图）：
  - `App/Views/AppleAccountComponents.swift:237, 340, 347, 357, 367`（登录页标题与所有表单输入框）
  - `App/Views/DictionarySettingsView.swift:665`（模糊音页主状态标题）
  - `App/Views/ThemeStudioView.swift:165, 589, 884`（色板/调色对比度数值/社区分享标题）
  - `App/Views/ToolbarSettingsView.swift:121, 159, 197`（工具栏设置提示与标签）
  - `App/Views/VoiceLiveTranslatorView.swift:721`（大录音按钮文字）
  - `App/Views/SustainabilityHubView.swift:138, 141, 186, 545`（健康分数与指标数字、代码预览）
  - `App/Views/CloudAccountView.swift:280`、`App/Views/AI/AIHistoryAndUsageView.swift:287`、`App/Views/AI/AIPromptsWorkshopView.swift:1031`、`App/Views/ClipboardPhrasesView.swift:918`、`App/Views/AI/ObsidianVaultGraphView.swift:559`、`App/Views/LingxiComponents.swift:415`

#### [P2-5] 小屏（iPhone SE 375pt）溢出、网格孤儿项、列表分割线不一致与隐藏编辑入口
- **涉及位置**：
  1. **4 按钮单行挤压溢出**（`App/Views/AI/AIWritingStudioView.swift:643-673`）：`WritingTemplateRunnerSheet` 结果区将 4 个 `LXCapsuleButtonStyle` 按钮（复制、朗读、存短语、微调）硬塞在同一 `HStack` 中，在 iPhone SE（375pt）及大号字体下文字被严重截断或挤压变形（应改用已有组件 `LXFlowLayout`）。
  2. **知识图谱节点小屏严重重叠**（`App/Views/AI/ObsidianVaultGraphView.swift:257, 272, 546-619`）：最多 14 个带汉字标题的胶囊节点挤在 `height: 230` 画布内，375pt 宽度下圆环半径极小导致标签大面积重叠且难点击。
  3. **2 列网格孤儿卡片**（`App/Views/ScreenshotVisionView.swift:261`）：5 个 `ScreenshotVisionPreset` 放在 2 列 `LazyVGrid` 中，左下角永远留出一个孤单的半宽瓷砖与右下空白。
  4. **Tab 2 分组卡片内缺少分割线**（`App/Views/AI/AISettingsView.swift:263-338`）：8 个 `LXGroupCard` 中有 6 个（写作、对话、看与听、技能、记忆、配置包）省略了行间 `Divider().padding(.leading, 58)`，与同页 `recordsSection`（第 324 行）、`HomeTestView` 和 `ThemeStudioView` 风格割裂。
  5. **快捷短语「编辑」入口藏在无提示的长按菜单里**（`App/Views/ClipboardPhrasesView.swift:628-649`）：单击复制、左滑只有「删除」，用户必须长按唤出 `.contextMenu` 才能找到「编辑短语」，页面底部也无任何操作提示。
  6. **全局双 Toast 堆叠风险**（`App/Views/ContentView.swift:40-41`）：同时挂载两个 `.lxToast`（`globalToastMessage` 与 `globalErrorMessage`），两者均通过 `.safeAreaInset(edge: .bottom)` 渲染；若同时触发（例如 P1-9 的场景或保存失败叠加提示），屏幕底部会竖向叠出两条浮动条。

#### [P2-6] 未确认的全滑破坏性删除 & iOS 16 系统剪贴板弹窗惊扰
- **涉及位置**：
  1. **全滑即删且无二次确认（`allowsFullSwipe: true` 或无确认弹窗）**：
     - `App/Views/ClipboardPhrasesView.swift:2125`（个人速填名片夹 — 存有地址/发票等高价值结构化信息）
     - `App/Views/ClipboardPhrasesView.swift:2314`（草稿保险箱 — 误滑即永久销毁草稿）
     - `App/Views/AI/AIPromptsWorkshopView.swift:315`（自定义键盘 AI 技能）
     - `App/Views/AI/AIStyleAndContextView.swift:313, 450`（文风 DNA 档案与知识卡）
     - `App/Views/AI/AIHistoryAndUsageView.swift:450`（生成历史记录）
     - `App/Views/AI/ObsidianVaultGraphView.swift:393`（双链笔记左滑直接删，默认 `allowsFullSwipe: true`）
     - `App/Views/AI/AIPipelineStudioView.swift:151`（自定义流水线直接删）
  2. **iOS 16 系统级「允许粘贴」弹窗惊扰**：
     - `App/Views/ScreenshotVisionView.swift:546, 558`：进入页面 `onAppear` 自动执行 `loadLatestScreenshot` 并直接读取 `UIPasteboard.general.image`，若用户刚截屏或复制了图片，一进页面就会弹出系统级「“灵犀”想要从…粘贴」拦截框（iOS 16 可对主动导入按钮改用原生 `PasteButton(payloadType:)` 免弹窗）。
     - `App/Views/AI/AIWorkbenchSheet.swift:206`：菜单里「附带剪贴板截图」同样直接读 `UIPasteboard.general.image`。
  3. **跨模块巨型文件耦合（可维护性预警）**：`App/Views/ClipboardPhrasesView.swift` 长达 **2,454 行 / 10 个视图**，把只属于 Tab 4 设置的 `SecureVaultSubView`（1326-1557L）和 `CustomSwipeKeymapEditorView`（1574-1939L）塞在 Tab 3 文件里，极易引发协作冲突和导航心智错乱。

---

## 三、TOP 8 HIGH-LEVERAGE UI/UX CRAFT ELEVATIONS（旗舰级产品与视觉工艺跃升建议）

以下 8 项建议严格遵守「固定 5 Tab、个人签名无共享 App Group、零新第三方依赖、iOS 16.0+」约束，按投入产出比排序，可将灵犀从“功能丰富的工程师工具”提升至 **Apple Design Award 级克制、清晰、温润的旗舰输入法伴侣**。

### 1. 统一设计系统语义层并彻底修好暗黑模式「墨玉」景深
- **痛点现状**：`Design.Palette.surface` 与 `canvas` 在暗黑模式下明度倒置（P1-10）；部分页面用 `surface`、部分用 `.systemGroupedBackground`；`AISettingsView` 多数卡片漏分割线；60+ 处非预览文本使用硬编码 `.font(.system(size:))`。
- **升级方案**：
  - 在 `Shared/DesignTokens.swift` 将背景令牌语义化为清晰的三级景深：`pageBackground`（亮 `#F4F5F7` / 暗 `#000000`）、`cardSurface`（亮 `#FFFFFF` / 暗 `#1C1C1E`）、`insetFill`（亮 `#EFEFF4` / 暗 `#2C2C2E`），废弃死枚举 `SwiftUIFont`。
  - 为 `LXGroupCard` 提供统一的分隔构建器（或在 `LXCleanRow` 内支持 `showsDivider: Bool = true` 的默认规范），全 App 卡片行距、分割线左缩进（`58pt`）、圆角（`18pt`）与触控区（`≥44pt`）一步统一。
  - 将正文、标题、输入框全面迁移到原生 Dynamic Type 文本样式（`.headline` / `.subheadline` / `.body` / `.footnote` / `.caption`），确保用户开启系统大字体时版面依然工整呼吸。

### 2. 把个人签名「配置交接 + 数据回执」打磨成闭环、安心的一等公民流程
- **痛点现状**：个人签名下「设置发给键盘（`LXBRIDGE1:`）」与「键盘数据回传 App（`LXRECEIPT2:`）」目前是割裂的——`ConfigurationDeliveryCard` 漏追踪词条/名片脏状态，而 `KeyboardDataImportView` 在 App 内根本找不到入口。
- **升级方案**：
  - 统一所有可交接存储的脏状态刷新钩子（词库、短语、名片、主题、AI 路由），让 `ConfigurationDeliveryCard` 真正做到**100% 精准**：未同步时显示「有 N 项修改待传给键盘」并高亮主 CTA，已接收时安静退为绿色小徽章（带上次交接时间戳）。
  - 在 `KeyboardConfigurationTransferView` 内把 3 步交接做成清晰的**视觉步骤时间轴**（1. 复制配置 → 2. 切到灵犀键盘 → 3. 点键盘提示条完成接收），并在 `TypingStatsView` 与 `AIUsageDashboardView`（`!AppGroup.isAvailable` 时）直接放置「从键盘导入统计/用量回执」卡片，内嵌原生 `PasteButton`（避免 iOS 16 粘贴确认弹窗）与打开 `KeyboardDataImportView` 的入口。

### 3. 重塑 Tab 0（键盘 `HomeTestView`）的首屏清晰度与「5 秒验证闭环」
- **痛点现状**：Tab 0 当前包含状态卡、试打框、配置交接、快捷入口，但在未启用键盘或刚改完设置时，用户仍需盲猜该打什么字来验证功能；且 `lingxi://voice-warmup` 跳回首页后完全无感知。
- **升级方案**：
  - **状态自适应首屏**：未启用灵犀键盘时，顶部展示 3 步紧凑引导卡（带当前步骤高亮与「一键去系统设置」）；启用后收敛为轻量状态栏 + 突出「沉浸试打沙盒」。
  - **试打沙盒场景胶囊**：在试打框下方提供 3 个极简试打提示胶囊（如「测双拼/模糊音」「测 `@ai` 触发」「测快捷短语」），点一下自动给出示范提示，让新用户在 10 秒内亲手体验灵犀核心价值。
  - **承接 `voiceEngineBannerMessage`**：顶部优雅展示语音预热结果卡，附带清晰下一步引导，不再让键盘跳回落空。

### 4. 将 Tab 1（外观 `ThemeStudioView`）升级为「所见即所得」的触感工作室
- **痛点现状**：进入工具栏设置时「自定义」分段点不动；色板/圆角/粗体/日夜预览分散在不同子页里，调皮肤需要反复进出二级页才能看整体效果。
- **升级方案**：
  - **高保真交互式实时键盘预览**：在 Tab 1 顶部固定（sticky 或紧凑）键盘预览区，加入「日间 / 夜间」与「常规 / 候选栏展开」快速切换胶囊，预览真实反映当前选择的顶栏按钮排列、按键圆角、字体粗细与自定义壁纸遮罩。
  - **高频微调前置**：把用户最常用的「按键圆角」「字重加粗」「按键边框/阴影」做成预览下方的紧凑快捷条，保留色板编辑器、壁纸细节和社区分享在深层子页。
  - **修复 `ToolbarSettingsView`**：移除不可点击的「自定义」假分段，改为「一键预设（完整 / 精简）」+ 下方自由排序区自动标注「已自定义」。

### 5. 为 Tab 2（助手 `AISettingsView`）做信息架构减法：从 18 行大目录升级为「旗舰工作流 + 进阶工坊」
- **痛点现状**：Tab 2 当前纵向平铺 8 个大分组、超过 20 个入口（润色、回复、翻译、文稿、模板、语气、检查、对话、军师、PK、圆桌、截屏、同传、技能、参数化、流水线、双链、文风、隐私、托管、画像、用量、历史、导入导出），认知负担极重；且用户未配密钥时点进 6 个子工作室只会看到一个无解释的灰色按钮。
- **升级方案**：
  - **统一的未配置密钥 Banner 组件**：抽一个 `LXAINeedsSetupBanner`，在所有依赖密钥的 AI 子页顶部当 `!appState.aiConfig.isConfigured` 时展示「还没有可用 AI 服务」+「去添加密钥」一键跳转按钮，彻底消灭无声灰按钮。
  - **渐进式信息披露（Progressive Disclosure）**：首屏保留最常用、最能代表灵犀定位的核心入口（AI 服务状态卡 + 润色/回复/翻译/截屏/语音 + 写作对话与文稿 + 双链记忆与文风），将高阶极客能力（多模型圆桌、链式流水线、参数化模板、跨渠道 PK、路由基准测速、导入导出配置包）收纳进「进阶工坊」二级聚合页，并补齐所有分组卡片分割线。

### 6. 打磨 Tab 3（常用 `ClipboardPhrasesView`）的高频单手人机工学
- **痛点现状**：右上角工具栏因单 `ToolbarItem` 塞双控件导致布局隐患；短语编辑藏在长按菜单；大爆炸分词选重词有 Bug；速填名片改类型会丢内容且漏同步状态。
- **升级方案**：
  - **显性化高频操作**：快捷短语行左滑同时提供「编辑（蓝色）」与「删除（红色，禁止全滑误删）」，单击依然是极速复制，大幅降低学习成本。
  - **升级「大爆炸分词」体验**：改为按索引记录选中分词块，支持二次点选、点击已拼接结果预览即时微调，并在「存入短语」输入框实时校验 `LexiconTSVParser.isValidCode`（如提示「仅支持小写字母与数字」）。
  - **补齐速填名片夹体验**：新建名片切换类型时仅在所有字段值为空时替换默认模板（或保留用户已填内容）；顶部加入 `ConfigurationDeliveryCard()` 并实时刷新脏状态。

### 7. 把 Tab 4（设置 `DictionarySettingsView`）与 `KeyboardSettingsCatalog` 升级为真正的「全局设置搜索中心」
- **痛点现状**：搜索框搜不到「账号」「权限」「壁纸」「上下滑」「本机诊断」「文稿」；目标页标题与目录行名不一致；存在死视图 `StylishFontSettingsView` 和 250 词上限误导。
- **升级方案**：
  - **全量索引 + 跨页直达**：扩展 `KeyboardSettingsCatalog`（或搜索视图层）把「账号与登录」「权限与可用功能」「本机诊断」「外观皮肤与壁纸（跳 Tab 1）」「上下滑自定义键位」「文稿与资料库」全部纳入搜索结果，并消除目录名与页内 `navigationTitle` 的命名分歧。
  - **视觉统一**：为 `.aiServices` 跳转行增加统一的右侧披露箭头（或外跳箭头 `arrow.up.right` 明确表达跨 Tab 跳转语义），把底部「本机诊断与使用支持」纳入分组目录。
  - **清理历史包袱**：明确决定 `StylishFontSettingsView` 的去留（接入或删除），同步更新全 App 11 处过期 Tab/按钮文案。

### 8. 补齐旗舰级微交互、弹窗编排与容错细节
- **痛点现状**：Sheet 叠 Sheet 静默失败、Toast 藏在 Sheet 后面、两层全局 Toast 堆叠、`NSUserCancelledError` 当错误提示、破坏性操作无确认全滑删除、`TypingYearRecapView` 两步分享。
- **升级方案**：
  - **统一弹窗与提示队列**：把 `ContentView` 的两条 `.lxToast` 合并为单一 `LXToastPayload(message, isError)` 通道，杜绝底部双条堆叠；建立「Sheet 内提示就地挂载、切 Sheet 必等 `onDismiss`」的工程规范。
  - **温柔的破坏性防护**：高价值数据（个人名片、草稿箱、自定义技能、文风 DNA、双链笔记、流水线）统一 `allowsFullSwipe: false`，关键资产删除接入 `.confirmationDialog` 或提供 5 秒「撤销」Toast。
  - **无打扰粘贴与顺滑分享**：主动粘贴场景优先使用 iOS 16 `PasteButton`，避免一进截屏识图就弹系统剪贴板拦截框；`TypingYearRecapView` 改为 `.task(id: year)` 后台预渲染分享图，用户点一次即可直接唤起系统分享面板；全量 `.fileExporter`/`.fileImporter` 统一忽略 `CocoaError.userCancelled`。

---

## 四、建议修复优先级与验证清单

1. **第一批（立即阻断修复 — 恢复 iOS 16.0 可编译 & 消除数据损毁/崩溃）**：
   - 修复全部 8 处 `.topBarTrailing` → `.navigationBarTrailing`（并删除死视图 `AIModelPickerSheet`）；同步在 `Tools/verify_swift_integrity.py` 增加 iOS 17 `ToolbarItemPlacement` 静态守卫。
   - 修复 `WritingEditorView.swift:39-48` 三按钮行 `.buttonStyle(.borderless)`。
   - 修复 `AIPipelineStudioView.swift:478-503` `ForEach($steps)` 绑定删除越界隐患。
2. **第二批（核心可用性修复 — 消除静默失效、死入口与个人签名假同步）**：
   - 修复 `ScreenshotVisionView` 盾牌按钮、`PipelineRunnerSheet` / `WritingTemplateRunnerSheet` 去微调按钮的 Sheet 串行编排。
   - 渲染 `voiceEngineBannerMessage`；为 `KeyboardDataImportView` 补齐 App 内入口；决定并处理 `StylishFontSettingsView`；删除 `showVoiceStudio` / `showEmailForm` / `SwiftUIFont`。
   - 修复 `ClipboardPhrasesView` 单 `ToolbarItem` 双控件、`ToolbarSettingsView`「自定义」假分段、个人签名配置交接脏状态漏刷（`AppState` + `PersonalFillCardsSubView`）、7 处 `addQuickPhrase` 假成功、3 处 Sheet 遮挡 Toast。
3. **第三批（体验、暗黑模式与无障碍抛光）**：
   - 统一 `DesignTokens` 暗黑模式三层景深与 5 Tab 底色；补齐 `AISettingsView` 分割线与未配置密钥 Banner；扩充 `KeyboardSettingsCatalog` 搜索词并清理 11 处过期文案；修复 `VoiceLiveTranslatorView` 脏 Diff、大爆炸索引选词、余额下拉强制刷新、`NSUserCancelledError` 过滤与全部无障碍/44pt/Dynamic Type 问题。
