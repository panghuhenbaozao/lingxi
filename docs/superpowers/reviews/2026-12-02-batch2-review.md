# Lingxi Batch 1 + Batch 2 Independent Code Audit

- **Date:** 2026-12-02
- **Scope:** All uncommitted Batch 1 (Account + AI Services + Task Routing) and Batch 2 (Typing Statistics + Recap + AI Usage Accounting + Official Balance + Keyboard Data Receipt) Swift files and XCTests in `D:\Lingxi`.
- **Target Constraints Verified (`project.yml`):**
  - Deployment target: `iOS 16.0`, `SWIFT_VERSION: "5.0"`
  - `Lingxi` (App): `App/**`, `Keyboard/Engine/PinyinSyllables.swift`, `Shared/**`
  - `LingxiKeyboard` (Extension, `APPLICATION_EXTENSION_API_ONLY=YES`): `Keyboard/**`, `Shared/**`
  - `LingxiTests` (Unit tests, no `TEST_HOST`): `Tests/**`, `Shared/**`, `Keyboard/Engine/**`
  - Distribution: personal Apple ID signing (isolated App/Keyboard sandboxes without shared App Group) AND paid App Group mode.
- **Static Check Run:** `python Tools/verify_swift_integrity.py` passed (`164 files, 3 Xcode targets, 0 conflicts, 0 unresolved members`), **but does not perform Swift type-checking or protocol synthesis checks**, which missed the P0 compile error below.

---

## Executive Summary

| Severity | Count | Summary |
| --- | ---: | --- |
| **P0 Compile** | 1 | `TypingYearRecap: Equatable` fails to compile across all 3 targets because `TypingStatsSchemeShare` does not conform to `Equatable`. |
| **P0 Runtime / Security** | 1 | Untrusted `AIUsageLedgerEntry` JSON in `LXRECEIPT2:` or legacy files lacks upper-bound clamping, allowing fatal integer overflow traps (`Fatal error: Arithmetic overflow`). |
| **P1 Logic / UI** | 8 | Simultaneous sheet+alert drops keyboard-service suggestion alert; sub-second `clear(at:)` drops same-second AI calls; OpenRouter malformed/empty JSON falsely reported as unlimited; `AIServiceEditorView` mutates `activateOnSave` on invalid tap & drops `.decimalPad` budget edits on iOS 16; local non-OpenAI proxies pass validation then fail with `missingAPIKey`; `AISettingsView` budget warnings & `AIHistoryAndUsageView` stay stale after in-app AI calls; keyboard AI panel switcher sticks open and never dims; Gemini speech usage misclassified as `.chat` & OpenAI voice key-rotation can double-bill Whisper and misroute translation. |
| **P2 Edge / Polish** | 8 | Xcode 15 `@MainActor` `ImageRenderer` friction; disabled-stats quick row sends data receipt instead of opening `typing-stats`; repeated UserDefaults JSON decode & whitespace hash mismatch in `AIServiceEditorView`/`AIServiceHealthStore`; self-failover label still shown in `AISettingsView`; `AIWorkbenchSheet` picker appears inert when custom skill has route; VoiceOver `.combine` swallowing button in `TypingMonthRecapCard`; >100% scheme share in `yearRecap`; missing `zh_CN` locale on relative formatters, short key suffix disclosure, unawaited `.refreshable`. |

### Verified Clean Checks (No Defect Found)
- **Target Membership & Extension API Safety:** Zero `UIApplication.shared` calls in `Shared/` or `Keyboard/`; zero App-only symbol references in `Shared/`, `Keyboard/`, or `Tests/`.
- **iOS 16.0 Deployment Compatibility:** Zero iOS 17-only `.onChange` overloads, `ContentUnavailableView`, `chartXSelection`, `symbolEffect`, `sensoryFeedback`, `@Observable`, `UnevenRoundedRectangle`, or SF Symbols 5 icons in audited files. `Charts`, `Compression`, `CryptoKit`, `ImageRenderer`, `ShareLink`, `PasteButton`, `NavigationStack`, `SpatialTapGesture`, and `ChartProxy.plotAreaFrame` are all iOS 16.0-compatible.
- **Balance Security Boundary:** `AIServiceBalance.endpoint(for:)` strictly restricts to `https` + exact hosts `api.deepseek.com` / `openrouter.ai` (port nil/443, no userinfo), uses hardcoded URLs, blocks HTTP redirects via `RedirectBlocker`, uses ephemeral cookie-less/cache-less `URLSession`, and hashes cache keys with SHA-256.
- **Privacy & Receipt Hygiene:** `KeyboardDataReceipt.Payload`, `TypingStatsStore`, `TypingStatsAnalytics.csv()`, and `TypingYearShareCard` contain only numeric counters, timestamps, and model/service/feature metadata—no typed text, clipboard body, API keys, email, or avatar. Compression bomb guard (`maxDecodedBytes + 1`) correctly rejects oversized LZFSE payloads.
- **XCTest Alignment:** Once Finding #1 (`TypingStatsSchemeShare: Equatable`) is fixed, all new tests (`TypingStatsAnalyticsTests`, `AIUsageAccountingTests`, `AIServiceBalanceTests`, `KeyboardDataReceiptTests`, `AIServicesTests`, `AppRedesignTests`) and existing tests in `Tests/LingxiTests.swift` align with the implementation.

---

## Confirmed High-Confidence Defects

### 1. [P0 Compile] `TypingYearRecap: Equatable` fails to compile because `TypingStatsSchemeShare` does not conform to `Equatable`

- **Location:**
  - `Shared/TypingStatsRecap.swift:22, 34`
  - `Shared/TypingStatsAnalytics.swift:73`
- **Details:**
  `TypingYearRecap` declares synthesized `Equatable` conformance and stores `let topScheme: TypingStatsSchemeShare?`:
  ```swift
  // Shared/TypingStatsRecap.swift:22, 34
  struct TypingYearRecap: Equatable {
      ...
      let topScheme: TypingStatsSchemeShare?
  ```
  However, `TypingStatsSchemeShare` only conforms to `Identifiable` (and has no `Equatable` extension anywhere in the repository):
  ```swift
  // Shared/TypingStatsAnalytics.swift:73
  struct TypingStatsSchemeShare: Identifiable {
      let id: String
      let chars: Int
      let share: Double
  ```
- **Failing Scenario:** Building any of the three Xcode targets (`Lingxi`, `LingxiKeyboard`, `LingxiTests`) fails immediately with `Type 'TypingYearRecap' does not conform to protocol 'Equatable'`.
- **Minimal Principled Fix:** Add `Equatable` to `TypingStatsSchemeShare` in `Shared/TypingStatsAnalytics.swift:73`:
  ```swift
  struct TypingStatsSchemeShare: Identifiable, Equatable {
  ```

---

### 2. [P0 Runtime / Security] Untrusted `AIUsageLedgerEntry` JSON can crash the app via Swift integer overflow

- **Location:**
  - `Shared/AIUsageLedger.swift:92-99` (`AIUsageLedgerEntry.init(from:)`)
  - `Shared/AIUsageLedger.swift:106` (`totalReportedTokens`)
  - `Shared/AIUsageLedger.swift:153-160` (`AIUsageTotals.add(_:)`)
  - `Shared/AIPrivacyShield.swift:397` (`AICostEstimator.estimateUSD(for:)`)
- **Details:**
  Unlike `TypingDailyStat.init(from:)` (`Shared/TypingStatsStore.swift:65-80`) and `AIUsageTotals.init(from:)` (`Shared/AIUsageLedger.swift:136-138`), `AIUsageLedgerEntry.init(from:)` clamps decoded integer fields with `max(0, ...)` but enforces **no upper bound**:
  ```swift
  // Shared/AIUsageLedger.swift:94-99
  inputChars = max(0, try c.decodeIfPresent(Int.self, forKey: .inputChars) ?? 0)
  outputChars = max(0, try c.decodeIfPresent(Int.self, forKey: .outputChars) ?? 0)
  thoughtChars = max(0, try c.decodeIfPresent(Int.self, forKey: .thoughtChars) ?? 0)
  promptTokens = try c.decodeIfPresent(Int.self, forKey: .promptTokens).map { max(0, $0) }
  completionTokens = try c.decodeIfPresent(Int.self, forKey: .completionTokens).map { max(0, $0) }
  reasoningTokens = try c.decodeIfPresent(Int.self, forKey: .reasoningTokens).map { max(0, $0) }
  ```
  Those decoded entries enter `App` directly through `KeyboardDataReceipt.decode(_:)` (from pasted `LXRECEIPT2:` tokens) and legacy file migration (`AIUsageSnapshot.migrating`), and are then summed with unchecked `+`:
  - `totalReportedTokens`: `(promptTokens ?? 0) + (completionTokens ?? 0)` (`Shared/AIUsageLedger.swift:106`)
  - `AIUsageTotals.add`: `lhs + max(0, rhs)`, `entry.outputChars + entry.thoughtChars`, `input + output` (`Shared/AIUsageLedger.swift:153, 159, 160`)
  - `AICostEstimator.estimateUSD`: `entry.outputChars + entry.thoughtChars` (`Shared/AIPrivacyShield.swift:397`)
- **Failing Scenario:** A crafted `LXRECEIPT2:` receipt containing a single `AIUsageLedgerEntry` with `"promptTokens": 9223372036854775807, "completionTokens": 1` (or `"outputChars": 9223372036854775807, "thoughtChars": 1`) passes `KeyboardDataReceipt.decode`, gets persisted by `AIUsageLedgerStore.merge`, and then causes `Fatal error: Arithmetic overflow` every time the user opens `AIHistoryAndUsageView` (via `totalReportedTokens`) or triggers legacy migration / cost estimation.
- **Minimal Principled Fix:** Clamp all decoded `AIUsageLedgerEntry` numeric fields in `Shared/AIUsageLedger.swift:92-99` using `min(AIUsageTotals.maximum, max(0, ...))` (or a per-entry cap such as `1_000_000_000`, matching `TypingDailyStat.maximumCount`), and use `min(Self.maximum, lhs + min(Self.maximum, max(0, rhs)))` in `AIUsageTotals.add`.

---

### 3. [P1 Logic / UI] Keyboard-service switch `.alert` is dropped by UIKit presentation conflict in every receipt import flow

- **Location:**
  - `App/LingxiApp.swift:30-37`
  - `App/Views/ContentView.swift:67-90`
  - `App/ViewModels/AppState.swift:703-706`
  - `App/Views/KeyboardDataImportView.swift:25-30`
  - `App/Views/TypingStatsView.swift:165-170`
  - `App/Views/KeyboardConfigurationTransferView.swift:95-100`
- **Details:**
  `ContentView` attaches `.sheet(isPresented: $appState.showKeyboardDataImport)`, `.sheet(isPresented: $appState.showTypingStats)`, `.sheet(isPresented: $appState.showConfigurationTransfer)`, and `.alert("键盘正在使用另一个 AI 服务", ...)` all to the same root `TabView`.
- **Failing Scenarios:**
  1. **Small receipt callback (`lingxi://keyboard-data?token=...`):** `LingxiApp.swift:31` calls `appState.importKeyboardText(token)`, which sets `appState.keyboardServiceSuggestion = ...` (`AppState.swift:704`), and `LingxiApp.swift:37` immediately sets `appState.showTypingStats = true` in the same update. UIKit presents the sheet and silently drops the simultaneous `UIAlertController` on the same root hosting controller.
  2. **Large receipt paste (`KeyboardDataImportView` sheet), `TypingStatsView` sheet, or `KeyboardConfigurationTransferView` sheet:** The sheet is already presented on top of `TabView` when `PasteButton` invokes `appState.importKeyboardText(text)` and sets `keyboardServiceSuggestion`. Presenting an `.alert` on the underlying `TabView` fails silently while the sheet is active.
- **Minimal Principled Fix:** Either render the service-switch prompt as an inline card/banner inside `TypingStatsView` / `KeyboardDataImportView`, or gate the `ContentView` alert so it only presents once `showTypingStats == false && showKeyboardDataImport == false && showConfigurationTransfer == false`.

---

### 4. [P1 Logic] Sub-second `AIUsageLedgerStore.clear(at:)` silently drops new AI calls logged in the same second

- **Location:**
  - `Shared/AIUsageLedger.swift:28, 109, 309, 328, 526, 544-558`
- **Details:**
  `AIUsageLedgerEntry.timestamp` truncates `Date().timeIntervalSince1970` to integer seconds (`Int`), so `entry.date` always has `.000` fractional seconds (`Shared/AIUsageLedger.swift:28, 109`). Meanwhile, `AIUsageLedgerStore.clear(at: now)` persists `clearedBefore = now` with full sub-second precision (e.g., `1764650000.85`). Both `AIUsageSnapshot.append` (`entry.date < cutoff`, line 309) and `AIUsageSnapshot.applyingClear` (`entries.filter { $0.date >= cutoff }`, line 328, invoked by `normalized()` on line 526) reject any entry whose integer-second `date` is strictly less than the fractional `cutoff`.
- **Failing Scenario:** User clears AI usage at `T = 1764650000.85`. An in-flight or immediate AI call finishes at `T = 1764650000.95` (0.10 s *after* the clear). Its `entry.date` is `1764650000.00 < 1764650000.85`, so `AIUsageLedgerStore.append` silently drops it from both `entries` and `daily`.
- **Minimal Principled Fix:** Preserve sub-second precision on new entries (e.g., an optional `timestampSeconds: TimeInterval?` decoded with fallback to `TimeInterval(timestamp)`, keeping `timestamp: Int` for backward compatibility) and use it for `entry.date`, or align `entry.date` and `cutoff` comparison semantics explicitly.

---

### 5. [P1 Logic] `AIServiceBalance.decodeOpenRouter` reports malformed `limit_remaining` or empty `{"data":{}}` as available / unlimited

- **Location:**
  - `Shared/AIServiceBalance.swift:30, 109-123`
  - `App/Services/AIServiceBalanceStore.swift:91-103`
- **Details:**
  `decodeOpenRouter` validates `body["limit"]` when present and non-null (line 117), but:
  1. Never validates `body["limit_remaining"]`, `body["usage"]`, or `body["usage_monthly"]` when present and non-null (e.g., a boolean or unparseable string silently decodes to `nil`).
  2. Never verifies that `body` contains any OpenRouter key-info key (`limit`, `limit_remaining`, `usage`, `usage_monthly`, or `is_free_tier`).
- **Failing Scenarios:**
  1. OpenRouter returns an unexpected/changed payload `{"data": {}}` (or `{"data": {"status": "ok"}}`): `limit == nil` and `limitRemaining == nil`, so `info.isUnlimited` (`Shared/AIServiceBalance.swift:30`) evaluates to `true` and UI falsely displays **"这个 Key 没有额度上限"** instead of `"余额未知：服务商返回的数据无法识别"`.
  2. Response `{"data": {"limit": 10, "limit_remaining": true}}` does not throw `.malformed`; `remaining` becomes `nil`, `isAvailable` defaults to `true`, and `describe(_:)` shows `"额度信息未返回"`.
- **Minimal Principled Fix:** In `decodeOpenRouter`, verify every present non-`NSNull` numeric field (`limit`, `limit_remaining`, `usage`, `usage_monthly`) parses via `decimal(...)` (else throw `.malformed`), and require `body.keys.contains("limit") || body.keys.contains("usage") || body.keys.contains("is_free_tier")` before treating `limit == nil` as unlimited.

---

### 6. [P1 Logic / UI] `AIServiceEditorView`: "保存并设为当前 AI" leaves `activateOnSave` stuck `true` on failed validation, and `.decimalPad` budget field loses edits on iOS 16

- **Location:**
  - `App/Views/AI/AIServiceEditorView.swift:72-73, 202-212, 220-222, 372-388`
- **Details:**
  1. **Sticky `activateOnSave` mutation (`AIServiceEditorView.swift:221`):**
     ```swift
     if appState.aiConfig.activeProfileID != draft.id {
         Button("保存并设为当前 AI") { activateOnSave = true; save() }
     }
     ```
     Unlike the toolbar "保存" button (line 73), this button lacks `.disabled(!validation.isEmpty)`. Tapping it while any field is invalid sets `activateOnSave = true` and then silently returns on `guard validation.isEmpty else { return }` (line 373). If the user later fixes the field and taps the normal toolbar **"保存"** button (intending not to switch active service), `activateOnSave` is still `true` and switches the active service anyway. The same happens if `appState.commitAIConfig(updated)` fails.
  2. **Lost budget edits on iOS 16 + broken VoiceOver (`AIServiceEditorView.swift:202-212`):**
     ```swift
     HStack {
         Text("每月预算")
         Spacer()
         TextField("不设", value: $draft.monthlyBudgetCNY, format: .number)
             .keyboardType(.decimalPad)
             ...
     }
     .accessibilityElement(children: .combine)
     .accessibilityLabel("每月预算，单位元，0 表示不设")
     ```
     On iOS 16, `TextField(value:format:)` commits parsed values to its `Double` binding only when editing ends / focus resigns. Because `.decimalPad` has no Return key and there is no Done button, typing `50` and tapping toolbar **"保存"** directly invokes `save()` with the stale `draft.monthlyBudgetCNY` (`0`), silently dropping the budget. Additionally, `.accessibilityElement(children: .combine)` + `.accessibilityLabel(...)` on the parent `HStack` overrides the `TextField`'s accessibility traits/value in VoiceOver.
- **Minimal Principled Fix:**
  - Change `save()` to `save(activate: Bool = activateOnSave)` and add `.disabled(!validation.isEmpty)` to `"保存并设为当前 AI"` (`Button("保存并设为当前 AI") { save(activate: true) }`).
  - Back the budget input with `@State private var budgetText: String` (empty when `0`, so the `"不设"` placeholder actually appears), parse it in `save()`, and attach `.accessibilityLabel("每月预算（元）")` directly to the `TextField` without `.combine` on the `HStack`.

---

### 7. [P1 Logic] Local custom Claude/Gemini proxies pass `AIServiceValidator` without a Key, then fail all requests with `missingAPIKey`

- **Location:**
  - `Shared/AIServices.swift:366-376` (`AIServiceValidator.issues`)
  - `Shared/AIConfig.swift:1493-1500` (`isLocalNoKeyEndpoint`, `isConfigured`)
  - `Shared/AIServicePresets.swift:57-59` (`custom-claude`, `custom-gemini`)
- **Details:**
  `AIServiceValidator.issues` exempts *any* local URL (`AIEndpointClassifier.isLocal(baseURL)`) from requiring an API key regardless of protocol. However, `AIConfig.isLocalNoKeyEndpoint` strictly checks `guard provider == .openAICompatible else { return false }`.
- **Failing Scenario:** User adds a local Claude or Gemini reverse proxy (`custom-claude` or `custom-gemini` at `http://192.168.1.5:8080`) with no API key. `AIServiceEditorView` shows zero validation issues and allows saving; immediately afterward, "测试连接" and every AI request fail with `AIClientError.missingAPIKey` because `config.isConfigured` is `false`.
- **Minimal Principled Fix:** Align the two checks—either pass `provider: AIProvider` into `AIServiceValidator.issues` so keyless local endpoints are permitted only for `.openAICompatible`, or generalize `isLocalNoKeyEndpoint` to `AIEndpointClassifier.isLocal(activeBaseURL)` and omit empty `x-api-key` / `x-goog-api-key` headers in `AIClient`.

---

### 8. [P1 Logic / UI] `AISettingsView` budget warnings and `AIHistoryAndUsageView` counters go stale after in-app AI calls

- **Location:**
  - `App/Views/AI/AISettingsView.swift:62-69, 84-92, 150-155, 234-248`
  - `App/Views/AI/AIHistoryAndUsageView.swift:105, 246-248`
  - `App/ViewModels/AppState.swift:291-307`
  - `Shared/AIUsageLedger.swift:519-527`
- **Details:**
  `AISettingsView.budgetWarning(for:)` and `AIHistoryAndUsageView` read `appState.aiUsage` / `appState.aiUsageLedger`. However:
  - `AIUsageLedgerStore.append` writes to disk without notifying `AppState`.
  - `AppState.reloadSharedThemeAndSettingsIfNeeded()` (called on tab switch) reloads settings, theme, AI config, and typing stats, but **never reloads `aiUsage`**.
  - `AISettingsView.onAppear` and its `.sheet(item: $sheet)` dismissal do not reload `aiUsage`.
  - `AIHistoryAndUsageView.onAppear` only reloads `recentHistory`, not `appState.aiUsage` / `appState.aiUsageLedger`.
- **Failing Scenario:** User sets a monthly budget (e.g., ¥15), opens `AIWorkbenchSheet` from `AISettingsView`, makes AI calls crossing 80% or 100% of the budget, and dismisses the sheet. The current AI card on `AISettingsView` shows no budget warning, and pushing `AIHistoryAndUsageView` shows stale call count, cost, and ledger entries until the user pulls to refresh or backgrounds/foregrounds the app.
- **Minimal Principled Fix:** Add a lightweight `reloadAIUsage()` helper on `AppState` and call it in `reloadSharedThemeAndSettingsIfNeeded()`, `AISettingsView.onAppear`, `AISettingsView`'s `.sheet(item:onDismiss:)`, and `AIHistoryAndUsageView.onAppear` (and optionally post a Darwin notification in `AIUsageLedgerStore.append` for shared App Group updates).

---

### 9. [P1 Logic / UI] Keyboard `AIAssistantPanelView` service/model switcher stays stuck open on Send/Retry and busy dimming never applies

- **Location:**
  - `Keyboard/UI/AIAssistantPanelView.swift:1051-1086, 1784-1792, 1809-1815, 1856, 1950, 1958`
- **Details:**
  `rebuildActionButtons(theme:)` computes `let busy = stopOrRetryButton.title(for: .normal) == "停止"` to dim/disable the `⇄ service · model` pill (lines 1084-1085) and renders the inline service/model picker when `choosingService || choosingModelFor != nil` (lines 1052-1076). However, neither `streamPrompt` (which sets `choosingService = false; choosingModelFor = nil` and changes `stopOrRetryButton` to `"停止"`), nor `cancelGeneration`, nor stream finish/failure handlers ever call `rebuildActionButtons(theme:)`.
- **Failing Scenario:**
  1. User taps `⇄` to open the service picker (`choosingService = true`), then taps Send or Retry. `choosingService` is reset to `false`, but `actionsStack` is not rebuilt, leaving the action bar visually stuck showing `"取消切换"` and service pills throughout and after generation.
  2. During normal generation, `rebuildActionButtons` is never called when entering/leaving `"停止"`, so the `⇄` pill stays at `alpha = 1.0` instead of dimming to `0.45`.
- **Minimal Principled Fix:** Call `if let theme { rebuildActionButtons(theme: theme) }` inside `cancelGeneration()`, after `stopOrRetryButton.setTitle("停止", ...)` in `streamPrompt`, and after resetting `stopOrRetryButton.setTitle("重试", ...)` on stream completion/error.

---

### 10. [P1 Logic] Gemini speech usage is misclassified as `.chat`, and OpenAI voice key rotation can re-bill Whisper and misroute translation

- **Location:**
  - `Shared/AIClient.swift:1533-1550, 1645-1662, 1718-1728`
  - `Shared/AITaskRouting.swift:102`
- **Details:**
  1. **Task misclassification (`AIClient.swift:1649`, `AITaskRouting.swift:102`):** Gemini audio transcription logs `feature: "voice_audio_translate"`, while `AITaskRouter.tagTasks` only registers `"in_keyboard_voice_audio_translate"` under `.speech`. Consequently, `AIUsageGrouping.taskKey(forFeature: "voice_audio_translate")` falls back to `.chat` ("对话") instead of `.speech` ("语音转写") in `AIUsageDashboardView`.
  2. **Key-rotation retry re-transcribes audio & misroutes translation (`AIClient.swift:1538-1548, 1718-1728`):** For `.openAICompatible` with `mode.isTranslationMode == true`, the key-rotation loop wraps *both* `/audio/transcriptions` and the downstream `streamText(..., config: config, featureTag: "in_keyboard_voice_translate")`.
     - If `/audio/transcriptions` succeeds with Key 1, and the downstream `streamText` fails with 401/402/403/429 (even on a separate `.translate`-routed service), the loop catches the error and re-uploads/re-bills `/audio/transcriptions` with Key 2.
     - Passing the `.speech`-routed `config` into `streamText` means that when no explicit `.translate` task route exists, translation runs against the `.speech` service (which may be a Whisper-only endpoint) instead of the user's active AI service.
- **Minimal Principled Fix:** Add `"voice_audio_translate"` to `AITaskRouter.tagTasks` under `.speech`; restrict the key-rotation loop in `transcribeAndTranslateAudio` to the transcription request itself, and pass the original un-routed `config` into `streamText(..., featureTag: "in_keyboard_voice_translate")`.

---

## P2 Edge Cases & High-Impact Polish

1. **Xcode 15 `@MainActor` isolation on `TypingYearRecapView.renderShareImage` (`App/Views/Statistics/TypingYearRecapView.swift:78, 116`):**
   `renderShareImage` is annotated `@MainActor` and called synchronously inside `Button { shareImage = renderShareImage(recap) }`. While Xcode 16 (`macos-15-intel` CI) implicitly isolates `protocol View` to `@MainActor`, Xcode 15 (Swift 5.9/5.10) does not isolate the full `View` struct, risking a compile error for local Xcode 15 builds. Mark `TypingYearRecapView` `@MainActor` (or wrap the call cleanly).
2. **Disabled typing stats row in keyboard still sends a full data receipt (`Keyboard/UI/QuickSettingsSheetView.swift:667-703`, `Keyboard/KeyboardViewController.swift:1734-1777`):**
   When `settings.typingStatsEnabled == false`, `!AppGroup.isAvailable`, and `hasFullAccess == true`, the row displays `"打字统计已关闭 / 在灵犀 App 的统计页可以重新开启"`, yet tapping it runs `returnStatisticsToApp`, encoding and transferring a full `LXRECEIPT2:` receipt (and if >8 KB, copying to clipboard and opening `KeyboardDataImportView` instead of `TypingStatsView`). When `!settings.typingStatsEnabled`, jump directly to `lingxi://typing-stats` instead of sending a receipt; also align subtitle color/copy when Full Access is off.
3. **`AIServiceEditorView` decodes UserDefaults JSON per keystroke & whitespace breaks health match (`App/Views/AI/AIServiceEditorView.swift:256-261, 352, 376-378`, `App/Services/AIServiceHealthStore.swift:31-39, 46-50`):**
   - `AIServiceHealthStore.lookup` reads and JSON-decodes `UserDefaults` inside `ForEach` on every keystroke instead of reading `appState.aiServiceHealth`.
   - `lookup` hashes raw untrimmed `key`, whereas `testAllKeys` records trimmed `key`; and `connectionID` hashes untrimmed `baseURL`/`model`, whereas `save()` trims them—causing a freshly tested service with pasted whitespace to display `"未测试"` right after saving. Also `checkPastedKey()` (lines 285-314) omits `balances.refresh`, unlike `testAllKeys()` (line 368).
4. **Failover menu still displays backup name after switching active service to that backup (`App/Views/AI/AISettingsView.swift:211-219`):**
   If Service B is selected as failover and the user later switches active AI to Service B, `Menu` filters Service B out of the choices, but the row value still displays Service B's name even though `resolvedFailoverConfig()` refuses self-failover. Filter `failoverProfileID != activeProfileID` when rendering `value` (or clear `failoverProfileID` on activation).
5. **`AIWorkbenchSheet` model switcher button appears inert when active custom skill defines its own route (`App/Views/AI/AIWorkbenchSheet.swift:211-217, 408-416`):**
   The button label shows `activeSkillRoute ?? activeThreadRoute`, while tapping it edits `threads[index].route` (`activeThreadRoute`). When a custom skill with an explicit `route` is selected, picking another model in the sheet updates `activeThreadRoute` underneath while the button label and outgoing request continue using `activeSkillRoute`. Show an indicator that the selected skill overrides the thread model (or disable thread model selection while a routed skill is active).
6. **VoiceOver `.combine` swallows dismiss button in `TypingMonthRecapCard` (`App/Views/Statistics/TypingStatsComponents.swift:415-443`):**
   Applying `.accessibilityElement(children: .combine)` to the outer `VStack` merges `Button("关闭")` into the whole card container; move `.combine` onto the metric content `VStack` while keeping the header/close button independently focusable.
7. **`TypingYearRecap.topScheme.share` can exceed 100% after daily merges (`Shared/TypingStatsRecap.swift:96-98, 115-116`):**
   `TypingStatsAnalytics.schemes` guards with `let total = max(totalChars, classified)` (`TypingStatsAnalytics.swift:234`), whereas `yearRecap` divides `$0.value` by `total` (`rows.reduce(0) { $0 + $1.stat.chars }`). If merged `schemeChars` slightly exceed `chars`, `yearRecap` displays >100%. Use `max(total, classified)` in `yearRecap` as well.
8. **Locale / Privacy / Refresh polish:**
   - `App/Views/TypingStatsView.swift:154` & `App/Views/AI/AIUsageDashboardView.swift:128`: `RelativeDateTimeFormatter()` does not set `.locale = Locale(identifier: "zh_CN")` (unlike `AccountSummaryText.swift:22`), producing mixed-language strings on non-Chinese iOS locales.
   - `App/Views/AI/AIUsageDashboardView.swift:287`: `"••••" + String(key.suffix(4))` exposes the full string for keys with `<= 4` chars; show suffix only when `key.count >= 8`.
   - `App/Views/AI/AIUsageDashboardView.swift:113-116` & `App/Services/AIServiceBalanceStore.swift:5, 28`: `.refreshable` returns immediately without awaiting in-flight balance requests, and `AIServiceBalanceStore` is not `@MainActor`-annotated (relying only on a doc comment).
   - `App/Views/KeyboardConfigurationTransferView.swift:98-99`: Discards `result.message` from `appState.importKeyboardText(text)` on error, hiding the specific expired-`LXRECEIPT2:` guidance.
   - `App/Views/AI/AIServiceModelBrowser.swift:64, 73-81`: Clearing an alias stores `""` instead of calling `removeValue(forKey:)`, and the default model's `Toggle` isn't `.disabled(service.model == model.id)` so toggling it off silently bounces back.
