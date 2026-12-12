# README 宣称 ↔ 证据对照表（2026-12-13）

质量计划阶段 3-1：把 README 里的强宣称逐条对应到测试名或真机记录，暂无证据的改用保守措辞。

**结论：隐私类宣称大多有测试支撑，且是真实断言不是计数器摆设；性能类「0ms」宣称完全没有证据。**

本机是 Windows，无 Swift 编译器、无 XCTest、无真机。下表的「测试」一栏指的是测试**确实存在且断言了对应行为**（经阅读测试代码确认，非仅看文件名）。但**这些测试从未在本机运行过**，真正跑通要等有 Mac 时。

## 一、有证据的宣称

| README 宣称 | 证据 | 判定 |
|---|---|---|
| 未开启完全访问 / 离线输入 / 全局无痕时**零网络请求** | `Tests/PrivacyZeroNetworkTests.swift` → `testIncognitoAndOfflinePathsEmitZeroNetworkRequestsAndEnforcePrivacyGate`。用 `ZeroNetworkSpyURLProtocol`（`URLProtocol` 子类）做真实拦截，末尾硬断言 `capturedCount == 0` 与 `NetworkAuditTracker.snapshot().totalExternalCount == 0`。同时验证 `PrivacyGate.allows(.syncToCloud / .recordTypingStats / .learnWord)` 在无完全访问上下文下均为 false | **成立**，证据扎实 |
| 无痕时**零词库学习、零剪贴板落盘、零打字统计** | 同一测试内断言：`DraftRecoveryStore.shouldCapture(...)` 返回 false、`ClipboardStore.record(...)` 返回 nil、`TypingStatsRecordingContext(...).allowsRecording` 为 false | **成立** |
| 云同步端侧零知识加密 `LXE2`（PBKDF2 + AES-256-GCM），**服务器在数学上读不到词库** | `Tests/Storage/SyncAndBackupTests.swift` → `testBackupEncryptDecryptRoundtrip`、`testBackupWrongPasswordAndTamperDetection`、`testBackupPeekMetadataWithoutDecrypting`（直接验证元数据可读而内容不可读，正是"读不到"的证据） | **基本成立**。「数学上」措辞略强，建议改为「端侧加密，服务器无法解密」更贴合证据 |
| 本地保险箱 `LXV1` + Keychain 随机密钥静态加密 | 同上 `testBackupEncryptDecryptRoundtrip` / `testBackupWrongPasswordAndTamperDetection` | **成立** |
| 端侧 `AIPrivacyShield` 自动脱敏还原 | `Tests/Lingxi80BreakthroughTests.swift` → `testSemanticPrivacyShield20AndGlassBoxAuditTrail`；`Tests/RedactorTests.swift` → `testRedactsBearerTokensAndAPIKeys`、`testRedactsSensitiveURLQueryParamsAndUserInfo`、`testRedactsPersonalIdentifiersWhilePreservingRegularText` | **成立** |
| `ConcealedType` 严防机密外泄进 AI 提示词 | `Tests/Product/FlagshipFeatureTests.swift`（引用了 `ConcealedType`） | **有测试**，建议补一句测试名说明具体验证了什么 |
| 跨屏剪贴板接力 `LXRL1:` 端到端加密（WebCrypto 互通） | `Tests/Product/FlagshipFeatureTests.swift`、`Tests/WritingLibraryTests.swift`（引用了 `LXRL1`） | **有测试**。浏览器端 WebCrypto 互通部分仅测试覆盖，未见真机浏览器验证记录 |
| 离线斜杠宏 `/cleanurl`、`/checkpost` | `Tests/Product/FlagshipFeatureTests.swift` 覆盖 `LinkPrivacyCleaner` / `OfflineTextLinter` / `VoiceTranscriptCleaner` | **有测试** |

## 二、无证据，建议改保守措辞

| README 宣称 | 现状 | 建议 |
|---|---|---|
| 章节标题「（**0ms** · 零联网 · 0 Token）」及正文 5 处 **`0ms`** | **零证据。** `Tests/PerfTests.swift` 只测百分位计算与环形缓冲（`testComputesPercentilesAndCapsRingBuffer`、`testIgnoresInvalidDurationsAndRecordsBeginEnd`），**没有任何性能阈值测试**；`.github/workflows/*.yml` 中**没有 perf / signpost / 性能基线相关配置**。质量计划阶段 2-2 的键盘性能基线也尚未实施。6 处 `0ms` 分别在：第 52 行（章节标题）、54、56、57、62、63 行 | **全部删除或改为「即时 · 端侧离线」**。「0ms」是精确数值宣称，没有测量数据支撑就是虚假宣传风险 —— 隐私是产品卖点，文案比代码更容易出事。等阶段 2-2 性能基线落地、有实测数据后，再按实测值改写 |
| 「0 Token」 | 同上，无量化证据 | 改为「不产生云端推理消耗」之类非精确表述，或删除 |

## 三、尚未有证据、需补的项

- **真机回归记录缺失**：质量计划阶段 2-4 的真机清单尚未做，因此所有涉及 UI 表现、剪贴板接力、横竖屏、ChinaDirect 通道的宣称都只有单测级证据，没有真机记录。
- **`testBackupPeekMetadataWithoutDecrypting` 已部分支撑「读不到」，但「服务器」一词的边界**：测试验证的是加密层不可解密，未验证服务端日志/链路是否也不留明文。若要保留「服务器在数学上读不到」这种绝对表述，建议补一条针对服务端日志的验证或测试。

## 四、待办

1. 改 README：删除/改写 6 处 `0ms` 与 `0 Token`（本项唯一明确需要落地的文案修改）。
2. 「数学上读不到」改为「端侧加密，服务器无法解密」。
3. 其余宣称暂保留，等有 Mac 跑通 XCTest、并补完阶段 2-2 性能基线与阶段 2-4 真机清单后，再回填实测证据。

> 依据：`D:\Lingxi\README.md`、`Tests/PrivacyZeroNetworkTests.swift`、`Tests/Storage/SyncAndBackupTests.swift`、`Tests/RedactorTests.swift`、`Tests/PerfTests.swift`、`Tests/Lingxi80BreakthroughTests.swift`、`.github/workflows/`。
> 未做：未编译 Swift、未运行任何 XCTest（本机为 Windows）。
