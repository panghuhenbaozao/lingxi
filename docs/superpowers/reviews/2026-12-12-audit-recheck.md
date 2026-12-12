# 灵犀输入法 · 审计复核与修复报告（2026-12-12）

- **复核基线**：`main` @ `9ba0781`（工作区在此基线上仅含本次改动）
- **复核范围**：`docs/superpowers/reviews/2026-12-02-{feature-truth,keyboard,app-screens,batch2}-*.md` 全部 P0/P1，以及其中涉及隐私、无痕模式、分析上报、明文上传、闪退、吞字、内存峰值、跨线程静态缓存的条目；`docs/LINGXI_3.0_DEVELOPMENT_REPORT.md` §0.6 的 12-05 复核项
- **状态口径**：已修 / 部分修 / 未修 / 审计有误。"已修"含基线时已修与本轮修复；"部分修"会写清缺什么、为什么
- **验证环境**：Windows，无 Swift 编译器。已实跑 `python Tools/verify_swift_integrity.py`、`python Tools/ci_guardrails.py`、`Tests/` 下 Python 测试，全部 0 error。Swift 编译与 XCTest 只能在 GitHub Actions / macOS 上验证（见文末）

## 本地检查结果

| 检查 | 结果 |
| --- | --- |
| `python -I Tools/verify_swift_integrity.py` | **PASSED**（240 files, 3 Xcode targets, 0 conflicts, 0 unresolved members） |
| `python -I Tools/ci_guardrails.py` | **PASSED**（0 error, 0 warning，含新增的「禁止绕过工厂直建 URLSession」门禁） |
| `python -I -B -m unittest discover -s Tests -p 'test_*.py'` | **PASSED**（34 tests OK，较基线 30 个新增 4 个门禁单测） |

---

## 一、功能真相审计（`2026-12-02-feature-truth-audit.md`）

### 1.1 Top 12 Gap

| 条目 | 原严重度 | 状态 | 证据 | 本次改动 |
| --- | --- | --- | --- | --- |
| Gap #1 改密码轮换密钥不匹配导致锁死 | P0 | **已修（本轮补全为完整流程）** | 基线已有：`CloudBackendClient.swift` 读 `newE2eeSalt ?? e2eeSalt`、传 `rotateE2EESalt: true`、轮换前重置游标全量拉取；两端返回 `e2eeSalt`；`ARCHITECTURE_AND_BACKEND.md` 已不再引用 `/api/v1/auth/rotate-key`。但**缺**：不校验服务端是否真的写入、不上报错误、失败不可恢复 | 重写为两阶段提交状态机，见 §四.1 |
| Gap #2 解密失败返回密文覆写本地 JSON + `LXBRIDGE1:` 触发键盘拉云 | P0 | 已修 | `CloudBackendClient.openPayloadIfNeeded` 解密失败返回 `nil`（`:997-1019`）；`SyncEngine.swift:104-117` 增加 `LXE1`/`LXE2` 魔数头拒写防线；`KeyboardViewController.swift:655-659` `triggerSideloadBridgeSync` 已为空实现（架构铁律：键盘不自动发起云同步），`SideloadConfigBridge.syncIfNeeded` 全仓库零调用方 | 无（基线已修） |
| Gap #3 Face ID 硬件登录无验签 + 跨用户串号；Passkey/FaceID 静默降级 LXE1 | P0 | **已修**（验签基线已修；LXE1 降级本轮修） | 验签：`Server/lingxi_server.py:1082-1102` 读 `hardwareID`、`SHA256(pub)` 绑定、`verify_ecdsa_p256` 验签、时间戳 86400s 窗口、公钥一致性校验；`worker.js:1009-1034` 用 `crypto.subtle.verify`（ECDSA P-256）。**LXE1 降级**：`persistAuthResponse`（`CloudBackendClient.swift:913-947`）原本不派生主密钥，写云时走 `legacyE2EESyncKeyMaterial()` 分支 | 新增 `ensureKeylessE2EEMasterSecret()`，在 Passkey / Face ID 硬件登录（含离线回退）三条路径调用；新增 `CloudCredentialStore.saveKeylessE2EEMasterSecret`（同步到 iCloud 钥匙串以便换机恢复），见 §四.2 |
| Gap #4 关闭分析仍上传明文词库 | P0 | 已修 | `syncTypingHabitsWithServer` 入口 `guard isAuthorized && !incognitoModeEnabled`；`/api/v1/analytics/lexicon-habits` 的 `words` 固定为空数组，只发端侧聚合领域统计（`CloudBackendClient.swift:1260-1274`）；两端注册默认 `analytics_opt_in = 0`（`lingxi_server.py:991,1055,1130,1211`、`worker.js:927,1044`），不再伪造 consent 流水；Python `_require_analytics_consent` 未授权 403，Worker `requireAnalyticsConsent` 返回 `403 CONSENT_REQUIRED` | 无（基线已修）；本轮另加出网闸门作为机制性兜底，见 §四.3 |
| Gap #5 跨屏接力 push 100% 解码失败 + SSE 自旋 DoS | P0 | 已修 | `worker.js:1298` 201 响应已含 `contentText/senderDevice/createdAt` 全字段；`CrossDeviceSyncAndRelay.swift:420-426` 每轮循环末尾有退避 sleep（200 关闭 3.5s / 非 2xx 5-15s / 异常 5s） | 无（基线已修）。残留：429 分支用固定 15s，未读 `Retry-After` 头（功能上已被固定退避覆盖，属 P2 级优化，未做） |
| Gap #6 全局无痕模式泄漏（AI 历史 / 剪贴板 / 用量账本 / 键盘网络同步） | P0 | **已修**（存储层守卫基线已修；本轮补 emoji 守卫 + 机制性出网闸门） | `AIRecentHistoryStore.record`（`AIConfig.swift:760-766`）、`ClipboardStore.record`（`ClipboardStore.swift:280-294`）、`AIUsageLedgerStore.append`（`AIUsageLedger.swift:544-549`）三处入口均走 `PrivacyGate.enforce(..., isIncognito: ...)`；`triggerSideloadBridgeSync` 为空实现。**残留**：`RecentEmojiStore.record` 无无痕判断 | 存储层加 `PrivacyGate` 守卫（新增 `PrivacyAction.recordRecentEmoji`）；新增真实出网拦截层，见 §四.3 |
| Gap #7 局域网 P2P 同步假成功 / TCP 截断 / 无 NWBrowser | P1 | 已修 | `CrossDeviceSyncAndRelay.swift:537-551` 4 字节大端长度前缀封帧；`:611-641` 循环接收读满整帧（4MB 上限）；`:652-655` 15s 入站超时、`:756-766` 10s 超时且不可达时抛错（不再假报"互传完成"）；`:664-674` 监听端先 `collectChanges` 再双向 LWW；`:590-604` 已实现 `NWBrowser` Bonjour 发现并在 `SustainabilityHubView` 渲染 | 无（基线已修） |
| Gap #8 截屏识图绕过 `AITask.vision` 路由 | P1 | 已修 | `ScreenshotVisionView.swift:644-649,698-700` 与 `ScreenshotVisionPanelView.swift:629,695-697` 均先 `AITaskRouter.resolve(task: .vision)` 再判断模型是否支持视觉；权限中心改为视图内本地 `.sheet`；纯 OCR 分支返回前执行自动删图 | 无（基线已修） |
| Gap #9 备份幽灵文件 / 恢复后旧 prompt 复活 / 云同步缺命名空间 / typing_stats 整文件覆盖 / AppState 不 refresh | P1 | **部分修 → 本轮补齐主要项** | 幽灵文件与 `promptsSyncFileName` 已修（`BackupService.swift:56-82`）；`typing_stats.json` 改走 `TypingStatsStore.merge`（`SyncEngine.swift:131-173`）；`AppState.swift:529-534` 拉取后 `refreshAll()`；昵称已接 `PATCH /api/v1/me`。**残留**：`makeFullSyncSource` 不含 `lingxi_touch_calibration.json` 与 `ai_cognitive_memory.sqlite` | 补 `SyncNamespace.touchCalibration` + 同步源条目，见 §四.4。`ai_cognitive_memory.sqlite` **仍未修**，原因见 §五 |
| Gap #10 社区词库 `sourceURL` 不联网拉取 + 「获取更多」清空用户自定义词包 | P1 | 已修 | `CrossDeviceSyncAndRelay.swift:1067-1097` 新增 `updateAllSubscribedPacksOnline()` 真拉取 `https://` 源（200-299 校验 + 2MB 上限）；`:894-895,1100-1116` 远端词包写独立文件 `lingxi_community_remote_packs.json`，不再覆写自定义词包；`:896-899` 补 `canonicalIDAliases` 解决 ID 漂移 | 无（基线已修）。残留：旧的离线 `updateAllSubscribedPacks()` 已成死代码（零调用方），未删除，见 §五 |
| Gap #11 `127.0.0.1:8787` 被强制改写 + Worker 500 + 双后端漂移 | P1 | **已修**（合规导出 schema 漂移本轮对齐） | `CloudBackendConfig.swift:23-28` 只匹配空串与已退役的 `lingxi-cloud.1455952.workers.dev`；`worker.js:1333` 查表已改为 `community_lexicons`；`Server/schema.sql:231` 有建表；CORS 已含 `PATCH`；游标两端统一 `server_seq`。**残留**：两端 `/api/v1/compliance/export` 返回结构不一致 | 对齐 Worker 导出的核心字段（`account` / `syncVaultCiphertext` / `typingHabitAggregate`），见 §四.5 |
| Gap #12 话术 Tab 隐藏 / 保险箱明文降级 / `LXRECEIPT2:` 未过滤 / Whisper 未记账 / `48921` 无鉴权 | P2 | **已修**（前四项基线已修；回环无鉴权本轮修） | `ClipboardPanelView.swift:258` `.scripts` 已在 `visibleTabs`；`ProductivityVaultAndTemplates.swift:287-322` 保险箱不再明文降级、读失败中止而非误删；`ClipboardStore.swift:99-105` 已过滤 `LXRECEIPT2:`；`AIClient.swift:1063-1077` Whisper 已记账。**残留**：`BackgroundVoiceEngine` 的 `127.0.0.1:48921` 回环服务零鉴权 | 回环通道接入出网闸门 + 无鉴权请求一律拒绝（fail-closed），见 §四.3 |

### 1.2 功能矩阵其余行

| 行 | 主题 | 状态 | 说明 |
| --- | --- | --- | --- |
| 1 | 邮箱注册/登录 | 已修 | 默认 `analytics_opt_in = 0`；昵称已接 `PATCH /api/v1/me` |
| 2 | 改密码轮换 | 已修 | 见 Gap #1 |
| 3 / 4 | Passkey / Face ID 硬件登录 | 已修 | 见 Gap #3 |
| 5 | 合规导出与注销 | **已修** | 两端导出结构本轮对齐（Gap #11 残留项） |
| 6 | 端到端加密云同步 | **部分修** | 命名空间已补齐 `ai_usage` / `writing_library` / `fill_cards` / `touch_calibration`（本轮）；`ai_cognitive_memory.sqlite` 仍未同步，见 §五 |
| 7 | 分析与零明文承诺 | 已修 | 见 Gap #4 |
| 8 | 双后端对等与自托管 | 已修 | 见 Gap #11 |
| 9 | 加密本地备份 | 已修 | 见 Gap #9 |
| 10 | `LXBRIDGE1:` 配置交接 | 已修 | 见 Gap #2 |
| 11 | `LXRECEIPT2:` 回传 | 已修 | 见 Gap #12 |
| 12 | 跨屏接力 | 已修 | 见 Gap #5 |
| 13 | 局域网同步 | 已修 | 见 Gap #7 |
| 14 | 社区词库 | 已修 | 见 Gap #10 |
| 15 | 语音输入与实时翻译 | **已修** | Whisper 记账、剪贴板守卫已修；回环鉴权本轮补 |
| 16 | 截屏识图 | 已修 | 见 Gap #8 |
| 17 | Obsidian 双链记忆库 | 已修（文档漂移） | README 已不再称"本地加密 SQLite"；该库仍不入云同步与备份（UI 已如实披露） |
| 18 | 写作知识库 | 已修 | `makeFullSyncSource` 已含 `WritingLibrary.fileName` |
| 19-21 | 自适应 / 触控校准 / 位置词库 | 已修 | 第 20 行"触控校准不跨设备同步"本轮已修 |
| 22 | 安全保险箱 | 已修 | 见 Gap #12 |
| 23 | App Intents | 已修 | `AIRecentHistoryStore.record` 已由存储层无痕守卫覆盖；README 已改"7 项" |
| 24 | 全局无痕模式 | 已修 | 见 Gap #6 |
| 25-34、37 | 核心引擎各项 | 已修 | 未发现回归 |
| 35 | 划动命令 | 已修（文档漂移） | README 已改用真实 token，与 `KeyboardSwipeCommand` 一致 |
| 36 | 编辑面板 | 已修 | `.copy`/`.cut` 已加 `!isSecureField` 且传 `changeCount`；本轮另修划动粘贴的统计归因 |
| 38 | 话术 Tab | 已修 | 见 Gap #12 |
| 39 / 40 | 键盘 AI 闭环 / AI Studios | 已修 | 所有 `AIRecentHistoryStore.record` 调用点已由存储层守卫覆盖；8 处 `.topBarTrailing` 已清零 |

---

## 二、键盘扩展与共享层审计（`2026-12-02-keyboard-audit.md`）

| 条目 | 原严重度 | 状态 | 证据 | 本次改动 |
| --- | --- | --- | --- | --- |
| P0-1 截图 OCR 位图 3× 过采样（~130 MB） | P0 | 已修 | `ScreenshotOCRService.swift:64-91` 设 `format.scale = 1.0`、`opaque = true`、`maxSide = 1600`；`ScreenshotVisionPanelView.swift:465-471` 已切后台线程 + 768px 降采样且不再持有全分辨率原图；`KeyboardViewController.swift:715` `didReceiveMemoryWarning` 清 `pendingDetectedScreenshot` | 无 |
| P0-2 `SideloadConfigBridge` 主线程同步解码 ~20-26 MB | P0 | **部分修 → 本轮修** | 内存拷贝/4MB 预分配基线已修（64KB 流式 LZFSE + 零拷贝偏移）；工具栏/粘贴入口已异步化，但 `tryImportBridgeTokenFromPasteboardIfPresent`（被 `openAIPanel`、`toggleTranslateMode`、截图面板、QuickSettings 调用）仍同步走主线程 | 该兜底路径改为交给 `importBridgeTokenAsync`，删除已无调用方的同步 `importBridgeToken`，见 §四.6 |
| P0-3 `ThemeApplier` 壁纸位图 ~30 MB | P0 | 已修 | `ThemeApplier.swift:84-88` `maxDim = min(1024, max(dim*1.5, 640))`，`ImageDownsampler.defaultMaxPixelSize = 1024` 二次兜底 | 无 |
| P0-4 语音面板 eager prewarm WKWebView | P0 | 已修 | `VoiceInputPanelView.prepare` 不再 `prewarmIfNeeded()`；`WebKitAudioCaptureEngine.stopCapture` 先取副本再 `removeAll` | 无 |
| P0-5 跨线程静态缓存无锁（数据竞争 → 闪退） | P0 | 已修 | `LingxiSettings` / `KeyboardTheme` / `CustomWordStore` / `GeoLocationContext` 四处静态缓存均改 `NSLock` 保护，锁内取快照、`unlock()` 后再做 IO、再回锁写入；无裸访问 | 无 |
| P1-1 `LXRECEIPT2:` 未过滤剪贴板/工具栏粘贴 | P1 | 已修 | `ClipboardStore.swift:99-105` 与 `KeyboardViewController+CommitAndTranslate.swift:593` 均已拦截 | 无 |
| P1-2 `importBridgeToken` 读 `pb.string` 触发粘贴弹窗 | P1 | **部分修（保留，原因见下）** | 审计点名的缺陷（为判断是否仍持有同一口令而**冗余二次读** `pb.string`）已修：清空判断改成纯 `changeCount` 单调比对（`KeyboardViewController.swift:589-596`） | 审计的"零弹窗"前提已不成立：`UIPasteControl` 已在后续重构中被整体移除（改为原生胶囊按钮 + 主动读取），配置接收入口直接读 `pb.string` 是当前设计。要真正恢复零弹窗必须重新引入 `UIPasteControl`，而它此前正是因在键盘扩展里渲染为空白蓝块而被移除的——属产品决策冲突，不在本轮"最小改动"范围内，故保留部分修并如实记录 |
| P1-3 工具栏 T9 快捷切换卡 Wubi / 统计归因错误 / 不重算高度 | P1 | **部分修 → 本轮修** | `inputScheme` 重置与 `TypingStatsRecordingContext` 判定顺序基线已修；`toggleLayoutQuick` 与 `toggleChineseEnglish` 已调 `updatePreferredHeight()`，但 `shiftTap` / `shiftDoubleTap` / `adaptToHostTraits` 切换中英时仍不重算高度（T9 + 数字行下偏差 34pt） | 三处补 `updatePreferredHeight()`，见 §四.6 |
| P1-4 六处 live state-refresh 缺口 | P1 | 已修 | 壁纸改用 `AppGroup.fileStamp(of:)`；`LayoutSignature` 已含 `theme.customization` 与 `customSwipeUpMap/DownMap` 指纹；ElderCare 已更新 `toolbarHeightConstraint`；三个面板 `applyTheme` 均赋值 `self.theme` 并重建胶囊；AI-only 导入已清翻译错误横幅；`applyToolbarConfiguration` 已先移除旧 arrangedSubview 再重排 | 无 |
| P1-5 横屏 194pt 面板重叠 / WordActionBar 溢出 / 工具栏最小高度 | P1 | 已修 | 三个面板均加紧凑横屏分支且中段高度由 `contentBottom` 推导；历史抽屉打开时显式隐藏 `sourceLabel`；WordActionBar 已外包横向滚动；`candH = max(22, bounds.height - stripH - 1)` | 无 |
| P1-6 无痕模式七处泄漏 | P1 | **部分修 → 本轮修** | 七处泄漏基线已堵（存储层统一过 `PrivacyGate`、EditPad 加 `!isSecureField`、`learnFromUserEditDiff` / `RecentEmojiStore.record` / `recordAIUsage` 加判断、QuickSettings 打开无痕 dismiss 粘贴横幅）。**残留**：AI 历史卡片"复制"按钮仍 `changeCount: nil`（自触发粘贴横幅）；emoji 记录未判 `isSecureField` | 复制按钮传 `UIPasteboard.general.changeCount`；`RecentEmojiStore.record` 下沉 `PrivacyGate` 守卫（含 `isSecureField`），见 §四.6 |
| P1-7 统计归因（粘贴/撤销计入手打）/ 英文滑行与自动补全漏记 / Whisper 漏记账 | P1 | **部分修 → 本轮修** | `insertFinalText` 的 `recordTypingStats` 开关、英文滑行 `recordGlideWord`、英文自动补全按净增字符记账、Whisper `voice_stt` 记账基线已修。**残留**：编辑面板划动 `.paste` 分支仍用默认 `recordTypingStats: true` | 该分支改传 `recordTypingStats: false`，见 §四.6 |
| P1-8 AI 面板服务切换胶囊 streaming 后卡死变灰 | P1 | 已修 | 流式正常结束、catch 分支、`runThreeVariantsInKeyboard` 等路径均补 `rebuildActionButtons(theme:)` | 无 |
| P1-9 语音盲删字符 / 5s watchdog / 轮询重入 | P1 | **部分修 → 本轮修** | watchdog 绑定 `recordingSessionID`、`bridgePollTimer` 用 `isPollingBridge` 互斥基线已修。**残留**：`onReplaceBeforeCursor` 只传删除个数，控制器盲删 `deleteBackward()`，光标移动或有选中文本时会删错字符 | 契约改为传「期望原文」，控制器用 `InputStabilityGuard.safeEnglishReplacementDeleteLength` 校验宿主文本以该原文结尾后才删，不匹配则删 0 个（不删错），见 §四.6 |
| P1-10 截屏面板缺 generation gate / 重复按钮 / 展开图标 / `#paste` 溢出 | P1 | 已修 | `AIGenerationGate` 已接入；两个同功能按钮合并为一个；`setExpandedReadingHeight` 内同步更新图标；滑行宏改用 `keycapBadge` 且 `singleLabel` 开启 `adjustsFontSizeToFitWidth` | 无 |
| P2 #8（12-05）`UserLexicon.learn` 主线程 `queue.sync` / `lookup` 读路径 | P2 | 已修 | `learn` 改 `queue.sync` 串行落批；`lookup` 在读路径把内存待写批次叠加进结果（`matchingPending`），刚学入未落盘的词立即可见 | 无 |

---

## 三、App 全页面审计（`2026-12-02-app-screens-audit.md`）与 Batch 1/2 审计（`2026-12-02-batch2-review.md`）

两份报告共 33 条，逐条对照当前代码复核后**全部为「已修」**，未发现「部分修 / 未修 / 审计有误」。其中对隐私与稳定性最关键的几条证据：

| 条目 | 严重度 | 状态 | 关键证据 |
| --- | --- | --- | --- |
| App P0-1 8 处 iOS 17 `.topBarTrailing` | P0 | 已修 | 全仓库 `.swift` 中 `topBarTrailing`/`topBarLeading` **零命中**；`Tools/verify_swift_integrity.py:160-161` 已加静态守卫 |
| App P0-2 `WritingEditorView` 三按钮误触覆写 | P0 | 已修 | 三按钮均加 `.buttonStyle(.borderless)`，且正文非空时"粘贴"改为"追加粘贴" |
| App P0-3 `PipelineEditorSheet` 越界崩溃 | P0 | 已修 | 改 `ForEach($steps)` + 按 `id` 的 `removeAll` |
| App P1-7 配置交接脏状态漏刷 | P1 | 已修 | `AppState` 四个词条写入路径均补 `refreshConfigurationDeliveryStatus()` + `scheduleAutoSyncIfNeeded()`；`PersonalFillCardsSubView` 已注入 `appState` 并放置交接卡片；文案按 `AppGroup.isAvailable` 区分 |
| App P1-9 7 处 `addQuickPhrase` 假成功 | P1 | 已修 | 7 处均捕获返回值并按成败反馈 |
| App P1-10 暗黑模式明度反转 | P1 | 已修 | `Design.Palette` 新增 `page`（暗 `#000000`）/ `canvas`（暗 `#1C1C1E`）/ `surface`（暗 `#2C2C2E`），三层景深顺序正确；5 大 Tab 底色统一 |
| Batch2 P0 `TypingYearRecap: Equatable` | P0 | 已修 | `TypingStatsSchemeShare: Identifiable, Equatable`（`TypingStatsAnalytics.swift:84`） |
| Batch2 P0 `AIUsageLedgerEntry` 无上限钳制 | P0 | 已修 | 解码、合计、费用估算全链路 `min(maximum, ...)` 钳制 |
| Batch2 P1 `clear(at:)` 亚秒丢同秒记录 | P1 | 已修 | 新增 `timestampSeconds: Double?` 并用于 `date`，cutoff 两侧精度对齐 |
| Batch2 P1 `decodeOpenRouter` 误判 unlimited | P1 | 已修 | 要求至少含一个额度键、逐字段强制可解析、校验 `is_free_tier` |
| Batch2 P1 Gemini speech 归类 / OpenAI voice 轮换重计费 | P1 | 已修 | `AITaskRouter.tagTasks` 已含 `voice_audio_translate`；密钥轮换仅包住转写请求，下游翻译用原始 `config` |

---

## 四、本轮修复明细

### 4.1 密码与 E2EE 密钥轮换（12-05 P1 #4 / Gap #1）——完整两阶段提交

**问题**：基线实现只做到"轮换前用旧钥拉一次、轮换后清账本重推"，缺三件事：①不校验服务端是否真的用新密钥写入；②遇到解不开的密文不上报错误；③中途失败（含被杀进程）不可恢复，旧密钥可能已丢。

**修复**（`Shared/Services/CloudBackendClient.swift` + 新文件 `Shared/Services/CloudKeyRotationState.swift`）：

1. **旧钥全量拉取**：轮换前重置游标全量拉取；若 `pullReport.undecryptable > 0`，**直接中止**并说明"云端有 N 项记录本机当前密钥无法解密"，绝不带着隐患轮换。
2. **服务端提交**：`POST /api/v1/auth/password/change` + `rotateE2EESalt: true`，读 `newE2eeSalt ?? e2eeSalt`，派生新主密钥。
3. **状态持久化**：把 `previousSalt` / `previousMasterSecret` / `newSalt` / `newMasterSecret` 写入 App Group（`lingxi_cloud_key_rotation.json`，`completeUntilFirstUserAuthentication` 加密）。**确认成功前旧密钥绝不丢弃**，Keychain 里也仍然保留。
4. **新钥重加密推送**：`installRotationKey` 切到新密钥 → 清账本 → `reencryptAndPushAllNamespaces()` 全量重加密推送。
5. **回读校验**：`verifyRotationOnServer()` 只读回拉（不写账本、不改本地文件），统计服务端有多少条无法用新密钥解开。
6. **提交**：校验通过才 `CloudKeyRotationState.clear()`；任一步失败则**保留状态与新旧两套密钥**，抛出可读错误。
7. **重启恢复**：`resumeRotationIfNeeded()` 用已持久化的新密钥续跑（不需要用户重输新密码）；新密钥不可用时才回滚到旧密钥，且**仅当服务端盐尚未轮换**才回滚（服务端盐已变时回滚会让下次登录派生出不匹配的密钥，反而锁死账号）。
8. **启动接线**：`AppState.init()` 后台调用 `resumeRotationIfNeeded()`，失败时把原因写入 `globalErrorMessage`。

**"解不开就上报"**：`SyncPage` 新增 `undecryptable` 字段，`SyncEngine.syncNow()` 汇总进 `SyncRunReport.undecryptable`；`syncAllImportantDataAndHabits` 在 `undecryptable > 0` 时写入 `CloudBackendConfig.lastSyncWarning`（持久化）并抛错，`CloudAccountView` 在同步摘要上方以警示条展示。游标不推进的 fail-closed 逻辑基线已有，本轮补齐上报链路。

### 4.2 Passkey / Face ID 免密登录的 E2EE 保障（Gap #3 残留）

免密登录没有用户口令可派生主密钥，原本会静默走 `legacyE2EESyncKeyMaterial()` 分支，降级成服务端可解密的 LXE1。修复：新增 `ensureKeylessE2EEMasterSecret()`，在 Passkey 回调、Face ID 硬件登录成功路径与离线回退路径三处调用，本地生成随机 256 位主密钥并经 `CloudCredentialStore.saveKeylessE2EEMasterSecret` 写入钥匙串（`kSecAttrSynchronizable = true`，同步到 iCloud 钥匙串以便换机恢复），从而走真正的 LXE2 零知识加密。

### 4.3 真实出网拦截层（12-05 P2 #6 → 升级为机制性保证）

**问题**：基线的"零网络"只是 `NetworkAuditTracker` 计数器 + 各调用点自觉记账，新增调用点就会漏记，文案据此宣称"已证明零网络"是站不住的。

**修复**（新文件 `Shared/NetworkSessionGate.swift`）：

- **全仓库唯一 URLSession 工厂**：`makeSession(category:configuration:delegate:delegateQueue:)`，内部按分类缓存会话以复用 HTTP/2 与 TLS（不退化成每次重建），并记录授权状态指纹——授权状态变化后绝不复用旧会话。
- **无痕 / 未授权 fail-closed**：`authorize(category:isSecureField:)` 映射到 `PrivacyGate`（新增 `PrivacyAction.localVoiceLoopback`）。无痕下 `cloudSync` / `relay` 一律拒绝，`makeSession` 返回 `nil`，`data(for:)` / `bytes(for:)` 直接抛 `NetworkGateError.denied`，**一个字节都发不出去**。
- **分类映射的取舍**（已在代码注释与测试中固化）：
  - `ai` / `modelDiscovery` / `balance` → `.callAI`：用户主动发起的 AI 请求在无痕下仍放行（与 `PrivacyGate` 既有裁决一致），内容是否落历史由存储层门禁负责；
  - `cloudSync` / `relay` → `.syncToCloud`：数据离开本机，无痕下一律拒绝；
  - `voiceLocal`（127.0.0.1 回环）→ 新增 `.localVoiceLoopback`：**数据不离开设备，不属于外网出网，无痕下放行**（否则无痕模式下语音输入会整体不可用），但密码/安全输入框内一律拒绝。这是一处**有意的决策**，与 `NetworkAuditCategory.isExternal` 既有的"回环不计外网"口径一致。
- **绕开工厂的调用点全部收口**（共 6 处生产代码，均改为经工厂取会话，未授权时放弃出网而不是自建会话绕过）：

  | 文件 | 原直接建连 | 处置 |
  | --- | --- | --- |
  | `Shared/AIClient.swift` | `sharedSession` 静态会话 | 删除静态会话，两个出网点改走 `NetworkSessionGate.data/bytes` |
  | `Shared/AIServiceBalance.swift:150` | `URLSession(configuration:delegate:)` | 改经工厂（带 `RedirectBlocker` delegate，不入缓存，由调用方 invalidate） |
  | `Shared/Services/CloudBackendClient.swift:543` | `URLSession(configuration:)` | 改为存配置 + 计算属性取会话；并在 `requestJSON` **入口**加统一授权检查 |
  | `Shared/Services/CrossDeviceSyncAndRelay.swift:241,246,892` | 3 处 | `ClipboardRelayService` 的 `session`/`sseSession`、`CommunityLexiconService.remoteSession` 均改为经工厂取会话 |
  | `Shared/VoiceIPCBridge.swift:152` | `fastSession` 静态会话 | 改为经工厂取会话；被拒时不再尝试无鉴权回环通道 |

- **发现并堵住一处绕过**：`CloudBackendClient.requestJSON` 的通道 2 是 `ChinaDirectIPv4Transport`（走 Network.framework `NWConnection`，不经过 URLSession）。若只在 `tryURLSession` 处加守卫，无痕模式下通道 1 被拒后仍会从通道 2 把请求发出去。已在 `requestJSON` **入口**统一授权检查，三个通道（标准 URLSession、IPv4 优选直连、备用节点）一并放行或一并拦截。
- **门禁**：`Tools/ci_guardrails.py` 新增 `DIRECT_SESSION_FORBIDDEN`，禁止在 `Shared/NetworkSessionGate.swift` 之外直接 `URLSession(`（正则带词边界，避免 `tryURLSession(` 函数名误判；`Tests/` 豁免，间谍 session 需要自建以验证拦截行为）。

### 4.4 触控校准纳入云同步（Gap #9 残留）

新增 `SyncNamespace.touchCalibration`（`touch_calibration`），并在 `SyncEngine.makeFullSyncSource()` 加入 `TouchOffsetCalibrator.fileName`（把该常量从 `private` 改为 internal，避免文件名在同步、备份两处漂移）。

### 4.5 合规导出 schema 对齐（Gap #11 残留 / 矩阵第 5 行）

App 并不消费 `/api/v1/compliance/export`（仅契约测试与自托管端使用），但两端返回结构不一致。已让 Worker 补齐 Python 的核心字段 `account` / `syncVaultCiphertext` / `typingHabitAggregate`（`syncVaultCiphertext` 的查询也补上 `ciphertext_b64` / `schema_version`，与 Python 列对齐），原 Worker 字段保留为超集，契约测试不依赖旧结构，无破坏性。

### 4.6 键盘侧稳定性与吞字修复

| 修复 | 文件 | 说明 |
| --- | --- | --- |
| **候选提交竞态（吞字 / 错词上屏）** | `Keyboard/Engine/CandidateTapResolution.swift`（新）、`Keyboard/UI/CandidateBarView.swift`、`Keyboard/UI/TopToolbarView.swift`、`Keyboard/KeyboardViewController.swift`、`Keyboard/KeyboardViewController+InputAndCandidates.swift` | `selectCandidate(at:)` 原本先 `ensureCandidatesFreshBeforeCommit()` 同步重算候选（会改变 `currentCandidates` 的内容与顺序），**再用旧下标**取 `currentCandidates[index]` —— 上屏的可能是用户并未看到的那个词。改为候选栏回传**用户点到的那一个候选本身**（`CandidateTapResolution.resolve`，含越界丢弃），控制器刷新后按这份快照提交，排位统计用点击时的 `rank`。展开面板筛选态下也按原列表下标解析，不受影响 |
| 配置导入兜底路径异步化 | `Keyboard/KeyboardViewController.swift` | `tryImportBridgeTokenFromPasteboardIfPresent` 改走 `importBridgeTokenAsync`，主线程不再同步做 LZFSE 解码 + 8 层 Codable + 词库 SQLite 写；删除已无调用方的同步 `importBridgeToken` |
| 中英切换后重算键盘高度 | `Keyboard/KeyboardViewController+EventDispatch.swift`、`Keyboard/KeyboardViewController.swift` | `shiftTap` / `shiftDoubleTap` / `adaptToHostTraits` 补 `updatePreferredHeight()`，消除 T9 + 数字行下 34pt 的高度偏差 |
| AI 历史卡片复制自触发粘贴横幅 | `Keyboard/UI/AIAssistantPanelView+Auxiliary.swift` | 传 `UIPasteboard.general.changeCount` |
| 划动粘贴计入手打统计 | `Keyboard/KeyboardViewController+CommandsAndEditPad.swift` | `insertFinalText(..., recordTypingStats: false)` |
| 语音"替换上屏"盲删错字符 | `Keyboard/UI/VoiceInputPanelView.swift`、`Keyboard/KeyboardViewController+PanelWiring.swift` | `onReplaceBeforeCursor` 契约改为传「期望原文」，控制器用 `InputStabilityGuard.safeEnglishReplacementDeleteLength` 校验宿主文本以该原文结尾后才删；不匹配则删 0 个（宁可追加也不删错） |

### 4.7 新增测试

| 测试文件 | 覆盖 |
| --- | --- |
| `Tests/CandidateCommitTests.swift` | 候选点击解析到用户看到的那个词；刷新后列表变化时仍提交原词（复现并锁死原缺陷）；首/末位点击在重排后仍提交原词；越界点击丢弃；展开面板筛选态下按原列表下标解析 |
| `Tests/NetworkGateTests.swift` | 无痕下 `cloudSync`/`relay` 在工厂层与出网调用层都被拦截；无痕下云同步与接力推流抛 `NetworkGateError`；密码框内拒绝回环但无痕下放行；用户主动 AI 在已配置时无痕下放行；非无痕时云同步放行；**被拦截的出网不计入外网计数**（计数必须与实际发出的请求一致）；授权变化后不复用旧会话；轮换状态的存取、`isInProgress`、提交后清空 |
| `Tests/Storage/SyncCursorSafetyTests.swift` | 有读不懂的记录时**游标不推进**且条数上报；坏页终止分页（不会拉到熔断上限）；全部可解密时游标正常推进；第一轮失败后游标停在原处，第二轮从同一起点重拉 |
| `Tests/PrivacyGateTests.swift`（改） | 新增 `testLoopbackAndRecentEmojiRules`；`testDefaultContextDeniesEveryAction` 对 `.localVoiceLoopback` 做例外并说明理由（本机回环不离开设备） |
| `Tests/test_ci_guardrails.py`（改） | 新增 4 个门禁单测：工厂外直建 session 被检出、工厂自身放行、`Tests/` 放行、`tryURLSession(` 函数名不误判 |

---

## 五、仍未修 / 保留部分修的条目及原因

| 条目 | 严重度 | 状态 | 缺什么 | 为什么没修 |
| --- | --- | --- | --- | --- |
| 12-05 #1 线上后端仍是旧版且管理看板匿名可读 | P0 | **未修** | 两个生产域名的 `/api/v1/health` 仍是 5.1.4，`/api/v1/dashboard/overview` 匿名 200 | 源码已 fail-closed，但**需要部署**才能生效。本轮明确不部署后端、不改 CloudflareWorker 线上配置，属用户划定的禁区。已交付 `Tools/probe_backend.py`（只读探测）与 `docs/DEPLOY_CHECKLIST_2026-12-12.md`，部署动作留给 @backend-deploy |
| 12-05 #2 键盘控制器仍是"一个类、多个文件" | P1 | **未修** | `HostAdapter` / `InputPipeline` / `CandidateCoordinator` 尚未按报告拆分，尚未获得可测试边界 | 属结构性重构，与"不要大重构、改动最小化"直接冲突，且收益是编译与阅读而非用户可感知的稳定性。本轮只做根因级缺陷修复，不做架构拆分 |
| 12-05 #10 大测试文件（`FlagshipFeatureTests` 1622 行、`V5FeatureTests` 1194 行） | P2 | **未修** | 仍高于 400 行/Suite 的目标；`L10n` 仅 2 处调用 | 纯可维护性问题，不涉及隐私与稳定性；拆分测试文件属于重构，超出本轮范围 |
| Gap #9 残留：`ai_cognitive_memory.sqlite` 未纳入云同步 | P1 | **部分修** | 该 SQLite 库仍不同步到云端 | 它是二进制 SQLite 库，同步需要一个专门的、带 schema 迁移的 SQLite 快照源（现有 `SnapshotSyncSource` 只处理 JSON 文件），工程量与风险都远超"最小改动"；且 README 与 `BackupSettingsView` 已如实披露它不入备份，属已知的产品取舍。本轮已补齐同属该残留项的 `lingxi_touch_calibration.json`（JSON，一行即可） |
| Gap #10 残留：离线 `updateAllSubscribedPacks()` 死代码 | P1（子项） | **部分修** | 旧的离线更新方法已无调用方，若将来被误用会退化为只重导本地 TSV | 删除属清理而非缺陷修复，且会改动公共 API 面；已在代码中保留，风险由"零调用方"保证。如需彻底清理可后续单独提交 |
| Gap #5 残留：SSE 429 未读 `Retry-After` | P2 | **部分修** | 429 分支用固定 15s 退避 | 功能上已被固定退避覆盖（不再自旋），读响应头属优化项，收益低、需改响应解析，未做 |
| 键盘 P1-2 `pb.string` 直接读取触发粘贴弹窗 | P1 | **部分修** | 配置接收入口仍直接读 `pb.string`，iOS 16+ 的"允许粘贴"弹窗仍会被触发 | 审计的"零弹窗"前提是 `UIPasteControl`，而它已在后续重构中被**整体移除**（此前正是因在键盘扩展里渲染为空白蓝块而移除）。审计点名的**冗余二次读取**缺陷已修。要真正恢复零弹窗必须重新引入 `UIPasteControl`，与既有产品决策冲突，不在"最小改动"范围内 |
| 合规导出 `Retry-After` / 双后端其余字段差异 | — | — | Worker 导出保留了 Python 无对应结构的额外字段（`devices` / `syncRecordMetadata` / `typingProfile`）作为超集 | 有意保留：删字段属破坏性变更，保留超集可向前兼容，核心字段已对齐 |

---

## 六、改动文件清单

**本轮修改（21 个）**

```
App/ViewModels/AppState.swift                     启动时续跑未完成的密钥轮换
App/Views/CloudAccountView.swift                  同步页展示「解不开」告警
Keyboard/Engine/CandidateTapResolution.swift     【新】候选点击解析（纯逻辑，可单测）
Keyboard/KeyboardViewController.swift             候选回调签名；配置导入异步化；删死代码
Keyboard/KeyboardViewController+InputAndCandidates.swift    selectCandidate 按用户点到的候选提交
Keyboard/KeyboardViewController+EventDispatch.swift         中英切换补高度重算
Keyboard/KeyboardViewController+PanelWiring.swift           语音替换改为校验后删除
Keyboard/KeyboardViewController+CommandsAndEditPad.swift    划动粘贴不计手打
Keyboard/UI/CandidateBarView.swift                候选栏回传候选本身（含展开面板）
Keyboard/UI/TopToolbarView.swift                 回调签名透传
Keyboard/UI/AIAssistantPanelView+Auxiliary.swift 复制按钮传 changeCount
Keyboard/UI/VoiceInputPanelView.swift             语音替换契约改为传期望原文
Shared/NetworkSessionGate.swift                   【新】唯一 URLSession 工厂 + 出网闸门
Shared/Services/CloudKeyRotationState.swift       【新】轮换两阶段提交状态
Shared/Services/CloudBackendClient.swift          轮换完整流程；免密登录 E2EE 保障；云同步入口闸门；会话收口；undecryptable 上报
Shared/Services/CloudBackendConfig.swift          新增 lastSyncWarning；keyless 主密钥同步写入钥匙串
Shared/Services/SyncEngine.swift                  SyncRunReport.undecryptable；触控校准入同步源
Shared/Services/SyncProtocols.swift               SyncPage.undecryptable；touchCalibration 命名空间
Shared/Services/CrossDeviceSyncAndRelay.swift     三处会话收口
Shared/AIClient.swift                             会话收口；新增 makeEndpointURL 出网地址闸门
Shared/AI/AIClientTypes.swift                     新增 insecureEndpoint 错误
Shared/AIServiceBalance.swift                     会话收口
Shared/PrivacyGate.swift                          新增 localVoiceLoopback / recordRecentEmoji 两个动作与裁决
Shared/RecentEmojiStore.swift                     存储层无痕守卫
Shared/ProductivityVaultAndTemplates.swift        暴露触控校准文件名常量
Shared/VoiceIPCBridge.swift                       回环会话收口
CloudflareWorker/src/worker.js                   合规导出 schema 对齐（与 JWT/refresh 区域完全分离）
Tools/ci_guardrails.py                           禁止绕过工厂直建 URLSession
```

**本轮新增测试（5 个）**

```
Tests/CandidateCommitTests.swift
Tests/NetworkGateTests.swift
Tests/Storage/SyncCursorSafetyTests.swift
Tests/PrivacyGateTests.swift            （改）
Tests/test_ci_guardrails.py             （改）
```

**未触碰**：`Tools/eval/`、`Tests/Eval*`、`EvalCorpus/`、`.github/workflows/*.yml`（并行评测任务的路径）；未执行任何 `git commit` / `git push`，改动全部留在工作区。

**与 @backend-deploy 的协调**：动手前确认 `CloudflareWorker/src/worker.js` 与 `Shared/Services/CloudBackendClient.swift` 的工作区状态。我的 `worker.js` 改动集中在 `/api/v1/compliance/export`（约 1388-1401 行），与 JWT 轮换 / 401 refresh 所在的区域（约 416-575、1151-1172 行）**完全不重叠**，可独立合并。`CloudBackendClient.swift` 的改动集中在轮换流程、会话收口与授权入口，与认证刷新逻辑无交叠。

---

## 七、需要真机或 CI 才能验证的点

本轮所有改动都**未经 Swift 编译**（本机 Windows 无 Xcode / Swift 编译器），XCTest 全部待跑。以下各项必须在 macOS + Xcode 与 iPhone 真机上确认：

1. **编译与全量单测**（最高优先级，本轮改动面较大）
   ```bash
   xcodegen generate
   xcodebuild test -project Lingxi.xcodeproj -scheme Lingxi \
     -destination 'platform=iOS Simulator,name=iPhone 16'
   ```
   需重点确认：
   - `NetworkSessionGate` 在 **App / Keyboard / Tests 三个 target** 都能解析（`project.yml` 中三个 target 都包含 `Shared/**`，已确认；`Keyboard/Engine/CandidateTapResolution.swift` 由 `LingxiKeyboard` 与 `LingxiTests` 共享，`Lingxi` App target **不包含** `Keyboard/Engine/**`——该文件未被 App 引用，故无影响）；
   - `selectCandidate(_:rank:)` 的新签名在 `KeyboardViewController.swift`、`+InputAndCandidates.swift` 与三个 UI 文件间一致；
   - `onReplaceBeforeCursor` 的闭包类型在 `VoiceInputPanelView` 与 `KeyboardViewController+PanelWiring` 间一致；
   - `CloudBackendClient.urlSession` 由 `let` 存储属性改为计算属性后，`tryURLSession` 内层函数的 `guard let session = urlSession` 绑定正确；
   - `SyncPage` / `SyncRunReport` 新增字段后，`CrossDeviceSyncAndRelay`、`SideloadConfigBridge` 等处的构造调用仍能编译（均用了默认值）。
2. **新增 XCTest 全部待跑**：`CandidateCommitTests`、`NetworkGateTests`、`SyncCursorSafetyTests`，以及改过的 `PrivacyGateTests`。其中 `NetworkGateTests` 会真实读写 `LingxiSettings` / `AIConfig` / App Group 文件，需确认测试沙盒下 App Group 可用（不可用时 `CloudKeyRotationState.save` 会返回 `false`，断言会失败——若 CI 环境无 App Group，需要按既有 `TestDBHelper` 的方式提供测试隔离）。
3. **无痕模式下的真实出网验证**（这是本轮最核心的承诺）：真机开启无痕后，用 Instruments / 网络抓包确认云同步、跨屏接力、社区词库在线更新**零外网请求**；同时确认用户主动发起的 AI 请求仍能正常出网（分类映射的取舍需要真机确认没有把正常功能误拦）。
4. **密钥轮换真机演练**：准备两个设备或一个自托管后端，完整走一遍改密码 → 观察服务端密文被新密钥重加密 → 回读校验通过。并验证**中途杀进程**后重启，`resumeRotationIfNeeded()` 能正确续跑；以及服务端盐已轮换后**不会**错误回滚到旧盐导致锁死。
5. **免密登录的 E2EE 验证**：用 Face ID / Passkey 登录后，确认写云走的是 `LXE2` 信封（抓包或看服务端密文头），而不是 `LXE1`；并确认 iCloud 钥匙串同步在换机场景下能恢复主密钥。
6. **键盘扩展内存与稳定性**：`P0-1~P0-5` 基线已修，本轮未改动内存相关代码，但建议在真机复测一次截图识图与主题壁纸的内存峰值（Jetsam 红线 48-65 MB），确认无回归。
7. **语音替换的真机手感**：`onReplaceBeforeCursor` 改为校验后删除，需确认正常路径（宿主文本确实以口述原文结尾）下替换行为与之前一致，仅在光标移动/有选中文本时才退化为不删除。
8. **`ChinaDirectIPv4Transport` 通道**：12-05 #9 的 TLS verify block 基线已修，本轮新增了 `requestJSON` 入口的授权检查。需真机确认国内 4G/5G 场景下，非无痕时该兜底通道仍能正常工作（未被误拦）。
