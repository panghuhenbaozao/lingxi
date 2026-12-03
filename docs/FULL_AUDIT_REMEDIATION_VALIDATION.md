# 灵犀输入法 (Lingxi IME) 全项目四维审计与深度重构验证报告

- **日期**：2026-12-02
- **分支**：`feat/personal-signing-product-7-1`（所有修改保留在本地工作区，未执行 commit / push / 发布）
- **部署目标约束**：iOS 16.0 · Swift 5.0 · XcodeGen (`project.yml`) · 零新增第三方依赖 · 零新增 Entitlements · 保持 5 个固定主 Tab 索引不变

---

## 一、四维并行审计报告索引

1. [Batch 1 & 2 代码审查](file:///D:/Lingxi/docs/superpowers/reviews/2026-12-02-batch2-review.md) — 编译阻塞、整型溢出、无痕泄漏、回执与余额边界
2. [App 全 50 页屏幕与 UI/UX 审查](file:///D:/Lingxi/docs/superpowers/reviews/2026-12-02-app-screens-audit.md) — 117 个 SwiftUI View 可达性、3 P0 / 13 P1 / 14 P2 缺陷、视觉高程与体验升级
3. [40 项对外宣称功能端到端真相审计](file:///D:/Lingxi/docs/superpowers/reviews/2026-12-02-feature-truth-audit.md) — App → Shared → Keyboard → Python Server / Cloudflare Worker 协议闭环
4. [键盘扩展与共享层深度审计](file:///D:/Lingxi/docs/superpowers/reviews/2026-12-02-keyboard-audit.md) — 5 个 P0 Jetsam / 数据竞争隐患、10 P1 / 6 P2 面板交互缺陷

---

## 二、核心修复与升级清单（源码已落地）

### 1. 编译阻塞、安全防线与数据可靠性
- **P0 编译阻塞全清**：`TypingStatsSchemeShare: Equatable`；全仓库 8 处 iOS 17 专属 `.topBarTrailing` 统一修正为 iOS 16 兼容的 `.navigationBarTrailing`；扩展 `Tools/verify_swift_integrity.py` 静态拦截 iOS 17+ API。
- **端到端加密与安全防线**：
  - `CloudBackendClient` 解密失败返回 `nil` 并在 `pull`/`push` 跳过，禁止将密文灌入本地明文；`SnapshotSyncSource` 增加 `LXE1`/`LXE2` 原生密文拒写防线。
  - `SecureSnippetVault` 移除明文降级写盘，读取异常时中止写入以防误删保险箱数据。
  - `POST /api/v1/auth/apple-device` 在 Python 后端与 Cloudflare Worker 双端补齐 P-256 ECDSA 验签与公钥哈希绑定，彻底封堵跨账号碰撞。
  - 词库偏好分析改为端侧本地聚合计数上传（`words: []`、`topTerms: []`），绝不上传明文自学习词表；注册默认 `analytics_opt_in = 0` 且不再伪造同意流水。
  - 全局无痕模式闭环覆盖 `TypingStatsStore`、`AIUsageLedgerStore`、`AIRecentHistoryStore`、`TypingHabitTracker`、`ClipboardStore`、`RecentEmojiStore`、`EditPad` 剪贴板及 `AppState` 自动同步；`LXRECEIPT2:` 加入端云敏感剪贴板拦截。
- **统计与记账数值安全**：`AIUsageLedgerEntry` 上限钳制 (`1_000_000_000`) + `AIUsageTotals` 饱和加法 + `AICostEstimator` 浮点防溢出 + `timestampSeconds` 亚秒精度防同秒误清；`TypingYearRecap` 方案占比上限 `<= 1.0`；五笔方案不再误归因到 T9。
- **同步 / 备份 / 局域网 / 社区词包闭环**：
  - `SyncEngine.makeFullSyncSource()` 补全 `aiUsage` / `writingLibrary` / `fillCards` 与增量合并源；`BackupService` 修复习惯与用量备份文件名并补齐 `AIConfig.promptsSyncFileName`。
  - `LANSyncService` 升级为 4 字节大端长度前缀加密帧 + 真实异步连接（10s 超时报错而非假成功）+ 双向 `LWWMergeEngine.merge` + Bonjour `_lingxi-sync._tcp` 局域网自动发现 + 本机 Wi-Fi IP 显示复制。
  - `CommunityLexiconService` 拆分远端缓存与用户自定义词包，避免同步覆写自定义词包，并支持 `https://` 在线订阅源更新；双端后端持久化 `community_lexicons`。

### 2. 键盘扩展 Jetsam 内存守卫、线程安全与交互升级
- **内存红线守卫（48–65 MB）**：`ScreenshotOCRService.normalizedCGImage` 锁 `scale = 1.0` / `max 1600px`；`SideloadConfigBridge` 改为 64 KB 流式 LZFSE 解压；`ThemeApplier` 下采样上限 `1024px`；`WebKitAudioCaptureEngine` 改为点击录音时懒加载且停录即释 PCM 缓冲；截图压缩解码移出主线程并仅保留低内存缩略图；`didReceiveMemoryWarning` 释放缓存截图、`deinit` 清理全部定时器和异步任务。
- **并发与生命周期修复**：`LingxiSettings` / `KeyboardTheme` / `CustomWordStore` / `GeoLocationContext` 静态缓存统一 `NSLock` 保护；`VoiceInputPanelView` 5 秒看门狗绑定会话 ID、200ms 轮询防重入；`ScreenshotVisionPanelView` 补齐 `AIGenerationGate` 与 `AITaskRouter.resolve(.vision)` 路由。
- **面板体验精细打磨**：
  - `TopToolbarView` 修复自定义按钮顺序生效、长按候选操作栏横向滚动防 320pt 溢出、低高度自适应、无完全访问下放行离线斜杠宏、移除 12 个废弃子视图。
  - `KeyboardCanvasView` & `KeyPopupView` 补齐划动映射与自定义调色布局签名、气泡渲染命令徽标并自动缩字、提升角标可读对比度。
  - `AIAssistantPanelView` / `ScreenshotVisionPanelView` / `VoiceInputPanelView` 修复横屏 `194pt` 高度重叠、主题切换同步重建胶囊、`hasFullAccess` 复制守卫；`AIAssistantPanelView` 异步缓存记忆库计数；`ClipboardPanelView` 恢复「话术」标签、修复未定位行为并给操作胶囊加横向滚动；`QuickSettingsSheetView` 去重保存重建、保留滚动位置并展示当前 AI 服务/模型；`EmojiSymbolPanelView` 修正退格键宽度与无痕记录守卫。

### 3. App 视觉工艺升级与 P0/P1/P2 交互修复
- **统一三层深浅色高程体系**：`Shared/DesignTokens.swift` 引入 `Design.Palette.page`（亮 `#F4F5F7` / 暗 `#000000`）→ `canvas` 卡片（亮 `#FFFFFF` / 暗 `#1C1C1E`）→ `surface` 嵌套控件（亮 `#F4F5F7` / 暗 `#2C2C2E`），彻底修复暗色模式卡片与底色倒挂，并统一 5 大主 Tab 页面底色；`HexColor.ensuredReadable` 保障自定义强调色在候选栏上满足 WCAG ≥ 3.5 对比度。
- **首页与外观工坊升级**：`HomeTestView` 新增可关闭语音预热状态条 + 4 个一键试打场景胶囊；`ThemeStudioView` 在实时预览下方新增日夜快速切换与圆角/粗体键帽即时调节。
- **关键页面缺陷清零**：修复 `WritingEditorView` 表单按钮误触、`AIPipelineStudioView` 删步越界崩溃与 Sheet 叠 Sheet 失效、`AIWritingStudioView` Sheet 叠 Sheet 与 iPhone SE 四按钮溢出、`ScreenshotVisionView` 权限页不弹出与路由检测、`ClipboardPhrasesView` 双控件 ToolbarItem / BigBang 索引多选 / 名片切换清空内容 / 配置交接提示、`ToolbarSettingsView` 无效自定义分段、`DictionarySettingsView` 接入花样字体与大字模式联动、`AIAutopilotHubView` 移除 `body` 同步 SQLite 读取、`WritingLibraryView` / `ObsidianVaultGraphView` / `AIWorkbenchSheet` 补齐弹窗内 Toast、全部 7 处假「已存为快捷短语」提示改为真值校验、全 6 个 AI 工作室接入统一 `LXAINeedsSetupBanner` 引导卡、对齐 `README.md` 与 `docs/ARCHITECTURE_AND_BACKEND.md`。

---

## 三、本机已通过的自动化验证（Windows 环境）

| 序号 | 验证命令 | 结果 |
|---|---|---|
| 1 | `python -X utf8 -B Tools/verify_swift_integrity.py` | **PASSED** (`164 files, 3 Xcode targets, 0 conflicts, 0 unresolved members`, 含 iOS 17 API 静态拦截) |
| 2 | `python -X utf8 -B -m unittest discover -s Tests -p 'test_*.py' -v` | **PASSED** (`7/7 OK`) |
| 3 | `python -X utf8 -B Tools/engine_prototype.py` | **PASSED** (`核心套件 92/92`, `WowType regress.tsv 66/66`) |
| 4 | `python -X utf8 -B Server/lingxi_server.py --self-test` | **PASSED** (`8/8 架构章节 + Admin Guard + L5 Backup Drill`) |
| 5 | `python -X utf8 -B Server/lingxi_server.py --backup-drill` | **PASSED** (`integrityCheck: ok`, `restoredTables: 15`) |
| 6 | `node --check CloudflareWorker/src/worker.js` | **PASSED** (exit 0) |
| 7 | `git diff --check` | **PASSED** (0 空白/冲突标记错误) |

### 本次新增 Swift XCTest 回归用例（已落盘，待 macOS 执行）
- `Tests/TypingStatsAnalyticsTests.swift`：`TypingYearRecap` Equatable 与方案占比 `<= 1.0`；五笔+T9 归因校验
- `Tests/AIUsageAccountingTests.swift`：`Int.max` 钳制与饱和加法防溢出；亚秒级清除后同秒调用保留
- `Tests/AIServiceBalanceTests.swift`：OpenRouter 空 `data` 对象与非法字段类型拒绝
- `Tests/KeyboardDataReceiptTests.swift`：`ClipboardClassifier` 将 `LXRECEIPT2:` 识别为敏感内容
- `Tests/AIServicesTests.swift`：本地 Claude/Gemini 反代免 Key 校验；`voice_audio_translate`/`voice_stt` 归属 `.speech`
- `Tests/LingxiTests.swift`：`SnapshotSyncSource` 拒写原始 `LXE1`/`LXE2` 密文；`LANSyncService` 封帧解帧校验；`HexColor.ensuredReadable` 低对比度提亮校验

---

## 四、需在 macOS / Xcode 与 iPhone 真机完成的验证清单

由于当前运行环境为 Windows（无 Xcode / Swift 编译器 / iOS 真机），以下项目**尚未执行编译与运行验证**，需在 macOS 与真机上确认：

1. **XcodeGen 与全量编译 / 单测**：
   ```bash
   xcodegen generate
   xcodebuild test -project Lingxi.xcodeproj -scheme Lingxi -destination 'platform=iOS Simulator,name=iPhone 16'
   ```
2. **个人签名隔离沙盒真机实测（iOS 16+ iPhone）**：
   - 确认 App → 键盘 `LXBRIDGE1:` 配置交接与键盘 → App `LXRECEIPT2:` 统计/AI 用量回执零弹窗往返；
   - 确认深色模式下 5 个主 Tab 卡片高程、键盘内各面板（横屏 194pt & 竖屏）、截图识图与语音面板内存峰值远低于 Jetsam 上限；
   - 确认局域网同 Wi-Fi Bonjour 设备自动发现与双向加密 LWW 互传；
   - 确认开启无痕模式后打字、AI、语音、剪贴板、表情零留痕。
