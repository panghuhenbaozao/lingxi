# Lingxi iOS Keyboard Extension & Shared Layer Audit

- **Audit Date**: 2026-12-02
- **Target Scope**: `Keyboard/**`, `Shared/**`, target build configuration in `project.yml`, and cross-boundary contracts with `App/LingxiApp.swift`
- **Target Constraints**:
  - `LingxiKeyboard`: `APPLICATION_EXTENSION_API_ONLY: YES`, iOS `16.0`, Swift `5.0`, `TARGETED_DEVICE_FAMILY: "1,2"` (iPhone + iPad), Jetsam RAM ceiling ~48–65 MB
  - Personal-signing isolated sandbox (`AppGroup.isAvailable == false`) relying on `LXBRIDGE1:` (App -> Keyboard) and `LXRECEIPT2:` (Keyboard -> App)

---

## Executive Summary

| Category | Count | Highlights |
| --- | :---: | --- |
| **Compile / Extension API / iOS 16 Violations** | **0** | No hard `APPLICATION_EXTENSION_API_ONLY` or iOS 17-only compile errors found in `Keyboard/**` or `Shared/**`. |
| **P0 — Confirmed Jetsam Crashes & Data Races** | **5** | 3x-oversampled rotated OCR bitmap (~130 MB), synchronous ~20–26 MB `LXBRIDGE1:` decode on main thread, iPad wallpaper bitmap (~30 MB), eager `WKWebView` prewarm on voice open, unsynchronized mutable static caches across threads. |
| **P1 — Confirmed Functional, State, Privacy, Layout & Stats Defects** | **10** | `LXRECEIPT2:` not filtered from paste/clipboard, redundant `pb.string` read breaking zero-popup `UIPasteControl`, toolbar T9 toggle broken on Wubi + wrong stats attribution + missing height recalc, 6 live state-refresh gaps, severe landscape overlaps in Voice/AI/Screenshot panels + WordActionBar overflow, 7 privacy leaks in Incognito/secure fields, stats/ledger attribution & omission bugs, broken UI controls/races. |
| **P2 — Confirmed Performance, Contrast, Edge-Case & Dead-Code Defects** | **6** | Double-save/double-rebuild & synchronous SQLite/regex jank, `keyboardAppearance == .dark` ignored + low-contrast custom themes/hints + stale dark counterpart IDs, offline inline macros blocked when Open Access off + misleading copy feedback + placeholder location insert, dead toolbar subviews & uncancelled timers in `deinit`. |
| **High-Leverage Keyboard UX Polish** | **7** | Proactive zero-popup `UIPasteControl` config-ready banner, replacing raw pasteboard reads in AI/Screenshot panels with `UIPasteControl`, avoiding unsolicited Local Network probes, scroll-position preservation & active AI summary in QuickSettings, T9 long-press feedback, hit-target & iPad Floating Keyboard polish, decoupling `SwiftUI` from `LingxiKeyboard`. |

### Static Compile, Extension API & iOS 16.0 Verdict

All `.swift` files compiled into `LingxiKeyboard` (`Keyboard/**` excluding `Info.plist`, `*.entitlements`, `Resources/**`, plus `Shared/**` per `project.yml:87-146`) were audited against:

1. **`APPLICATION_EXTENSION_API_ONLY=YES`**: **PASS (0 compile errors)**.
   - `Keyboard/KeyboardViewController.swift:541-575` avoids `UIApplication.shared` by traversing the responder chain (`if current is UIApplication`), resolving `openURL:options:completionHandler:` via `method(for:)`, and casting to `@convention(c)` IMP, with `extensionContext?.open(_:completionHandler:)` fallback. (`UIApplication` as a type compiles under extension-only mode; only `.shared` and specific instance APIs carry `NS_EXTENSION_UNAVAILABLE_IOS`.)
   - No `UIApplication.shared`, `connectedScenes`, `beginBackgroundTask`, `idleTimerDisabled`, or `UIScreen.main`-incompatible extension calls exist in `Keyboard/**` or `Shared/**`.
   - *Note*: `Shared/DesignTokens.swift:1` imports `SwiftUI` and is compiled into `LingxiKeyboard` even though only the App target uses `Design`. It compiles cleanly on iOS 16+, but unnecessarily links `SwiftUI` into the keyboard extension binary (see Polish #7).
2. **iOS 16.0 Deployment Target & Swift 5.0**: **PASS (0 compile errors)**.
   - No iOS 17-only APIs (`AVAudioApplication`, `registerForTraitChanges`, `ContentUnavailableView`, `.symbolEffect`, `.sensoryFeedback`, two-parameter `onChange`, `@Observable`, `UIFeedbackGenerator(view:)`, `OSAllocatedUnfairLock`, `Task.sleep(for:)`, `URL.documentsDirectory`, etc.) are called in `Keyboard/**` or `Shared/**`.
   - `UIPasteControl` (`QuickSettingsSheetView.swift:222-230`, `TopToolbarView.swift`), `VNRecognizeTextRequest`, `Compression` LZFSE, and all SF Symbols used in `Keyboard/**` and `Shared/**` are iOS 16.0-compatible.
3. **Deep-Link Parity (`lingxi://`)**: **PASS**.
   - All 8 URL hosts invoked from `Keyboard/**` and `Shared/**` (`keyboard-receipt`, `keyboard-data`, `typing-stats`, `ai-settings`, `permissions`, `voice-warmup`, `voice-translate`, `screenshot-ai`) are handled in `App/LingxiApp.swift`.

---

## Section 1: CONFIRMED DEFECTS — P0 (Jetsam Crashes & Data Races)

### [P0-1] Rotated Screenshot OCR Multiplies Pixels by 3× Screen Scale (~130 MB) & Retains Full-Resolution Pasteboard Image

- **Locations**:
  - `Shared/ScreenshotOCRService.swift:64-73` (`normalizedCGImage(from:)`)
  - `Keyboard/UI/ScreenshotVisionPanelView.swift:448-452, 518, 572, 606`
  - `Keyboard/KeyboardViewController.swift:1140-1149, 1195, 635-646`
- **Root Cause & Memory Math**:
  1. `ScreenshotOCRService.normalizedCGImage(from:)` (`ScreenshotOCRService.swift:68-72`) creates `UIGraphicsImageRenderer(size: image.size)` **without setting `format.scale = 1.0`**. On 3× Pro iPhones, `UIGraphicsImageRendererFormat.default()` defaults `scale` to `3.0`. When a screenshot has `image.imageOrientation != .up` (e.g., landscape or rotated photo, where `image.size` is already in pixels if `image.scale == 1.0`, e.g., `2796 × 1290`), the renderer allocates an `8388 × 3870 × 4 ≈ 130 MB` RGBA backing buffer — **instant Jetsam termination** inside the ~48–65 MB keyboard extension.
  2. In `ScreenshotVisionPanelView.scanLatestScreenshot` (`448-452`) and `KeyboardViewController.checkPasteboardForScreenshotIfNeeded` (`1140-1149`), the code downscales `jpeg` to 768px (`ScreenshotImageHelper.prepareJPEGData`), **yet stores the original uncompressed `UIPasteboard.general.image` (`~14 MB` RGBA at 1290×2796) into `capturedImage`** and feeds that full-resolution `UIImage` directly into `VNRecognizeTextRequest` (`.accurate`, ~30–40 MB transient Vision memory).
  3. `ScreenshotVisionPanelView.swift:448-451` decodes `UIPasteboard.general.image` and runs `prepareJPEGData` **synchronously on the main thread**; furthermore, `PHImageManager.default().requestImage(..., isSynchronous: false)` invokes its result handler on the **main thread**, so `prepareJPEGData` at `ScreenshotVisionPanelView.swift:518` and `KeyboardViewController.swift:1195` also blocks the main thread.
  4. `KeyboardViewController.didReceiveMemoryWarning()` (`635-646`) releases `screenshotPanel` memory but **never clears `pendingDetectedScreenshot`**, keeping an uncommitted `UIImage` + `Data` pinned in RAM during memory pressure.
- **Concrete Fix**:
  - In `ScreenshotOCRService.normalizedCGImage`, downsample via `CGImageSourceCreateThumbnailAtIndex` or configure `UIGraphicsImageRendererFormat()` with `format.scale = 1.0`, `format.opaque = true`, capping max pixel dimension to `1600px` (more than sufficient for accurate Chinese/English OCR).
  - Reconstruct `capturedImage` from the already-downscaled `jpeg` (or a `<= 1280px` ImageIO thumbnail) so the full-resolution pasteboard bitmap is freed immediately inside an `autoreleasepool`.
  - Dispatch `UIPasteboard.general.image` + `prepareJPEGData` off the main thread in both `scanLatestScreenshot` and `PHImageManager` callbacks.
  - Set `pendingDetectedScreenshot = nil` inside `didReceiveMemoryWarning()`.

---

### [P0-2] `SideloadConfigBridge.decodePayload` & `importPairingToken` Allocate ~20–26 MB Synchronously on the Main Thread

- **Locations**:
  - `Shared/Services/SideloadConfigBridge.swift:11-12, 267-295, 310-487`
  - `Keyboard/KeyboardViewController.swift:504-507`
- **Root Cause & Memory Math**:
  - `importBridgeToken` (`KeyboardViewController.swift:507`) calls `SideloadConfigBridge.importPairingToken(text)` **synchronously on the main thread**.
  - Inside `decodePayload(_:)` (`SideloadConfigBridge.swift:267-295`):
    - `maxTokenBytes = 6 MB`, `maxDecodedBytes = 4 MB`.
    - Simultaneously keeps live: `trimmed` (up to 6 MB), `b64` (up to 6 MB), `rawWire` (up to 4 MB), `source = Data(rawWire.dropFirst(4))` (copy of up to 4 MB instead of `rawWire.withUnsafeBytes` offset +4), `output = Data(count: maxDecodedBytes + 1)` (unconditional **4 MB** contiguous allocation even for a 2 KB payload!), and `jsonData = Data(output.prefix(decodedCount))` (another up to 4 MB copy while `output` is still in scope).
  - Immediately afterward (still synchronously on the main thread), `importPairingToken` decodes 8 nested Codable payloads, calls `CGImageSourceCreateWithData` on up to 2 MB `backgroundImageData`, runs up to 512 `UserLexicon` SQLite writes, and performs up to 40 `AICognitiveMemoryDB` SQLite upserts.
  - When a personal-signing user imports a payload containing a custom wallpaper (~1.5–2 MB base64-encoded inside JSON) plus vault notes/lexicon, peak memory easily spikes by 20–26 MB on top of the active Pinyin SQLite engine + UIKit views, triggering Jetsam or a multi-second watchdog freeze.
- **Concrete Fix**:
  - Avoid redundant copies: strip `"LZFS"` by offsetting `input.baseAddress!.advanced(by: 4)` instead of `Data(rawWire.dropFirst(4))`; size LZFSE output dynamically (or stream with `compression_stream_process` in 64 KB chunks) instead of unconditionally allocating 4 MB + copying via `Data(output.prefix(...))`.
  - Wrap base64/LZFSE/JSON decode in `autoreleasepool` and run `importPairingToken` on a `.userInitiated` background queue (showing a brief `"正在接收配置…"` status in QuickSettings), dispatching only UI/state reload back to `@MainActor`.

---

### [P0-3] `ResolvedTheme.loadDownsampledImage` Allocates up to ~30 MB RGBA Bitmap on iPad Landscape

- **Location**: `Keyboard/UI/ThemeApplier.swift:85-101`
- **Root Cause**:
  ```swift
  let maxDim = max(max(targetPointSize.width, targetPointSize.height) * 2.0, 720.0)
  ```
  with `kCGImageSourceShouldCacheImmediately: true`. The comment claims `"将内存控制在 ~1.5MB 以内"`, but on a 12.9"/13" iPad Pro in landscape (`targetPointSize.width == 1366`), `maxDim = 2732`. For a square or portrait source photo (`2732 × 2732`), `CGImageSourceCreateThumbnailAtIndex` decodes a **29.8 MB** uncompressed RGBA bitmap (`2732 × 2732 × 4`), nearly exhausting the entire extension Jetsam budget for the wallpaper alone. Even on iPhone 16 Pro Max landscape (`932pt`), `maxDim = 1864` (~13.9 MB for a square image).
- **Concrete Fix**:
  - Cap `maxDim` strictly (e.g., `min(1024.0, max(targetPointSize.width, targetPointSize.height) * 1.5)`), or crop/scale to the actual keyboard aspect ratio (`width × height`) rather than scaling the long edge of an uncropped portrait/square photo.

---

### [P0-4] `VoiceInputPanelView.prepare` Eagerly Prewarms `WKWebView` Inside Extension Process

- **Locations**:
  - `Keyboard/UI/VoiceInputPanelView.swift:297-300`
  - `Keyboard/Engine/WebKitAudioCaptureEngine.swift:49-71`
- **Root Cause**:
  - Opening the Voice panel immediately executes `ensureWebCaptureEngine().prewarmIfNeeded()` under the comment `"提前在后台预热隐藏 WKWebView（几乎 0 内存）"`.
  - That assumption is factually false on iOS: instantiating `WKWebView` + `WKWebViewConfiguration` loads WebKit/JavaScriptCore/IPC client state into the keyboard extension process (~8–15 MB dirty memory), even if the user only opened the Voice panel to tap `"译框内听写"` or `"离线去口水"`.
  - Compounding this, `WebKitAudioCaptureEngine.recordedPCM16` retains up to 1.92 MB (60s @ 16kHz Int16), `AudioWAVEncoder.encodePCM16MonoToWAV` allocates a second ~1.92 MB buffer, and Gemini audio upload Base64-encodes it into another ~2.56 MB string (~6.4 MB transient peak on top of WebKit).
- **Concrete Fix**:
  - Do **not** eagerly construct `WKWebView` in `prepare(theme:hasFullAccess:)`; instantiate it lazily when the user actually taps `"🎙️ 开始说话"` and host bridge is offline.
  - Release `recordedPCM16` immediately after encoding `wavData` (before Base64/network upload).

---

### [P0-5] Unsynchronized Mutable Static Caches Accessed Concurrently Across Main & Background Threads (Data Race / Crash)

- **Locations**:
  - `Shared/LingxiSettings.swift:542-575` (`cachedValue`, `cachedStamp`, `lastStampCheckTime`)
  - `Shared/KeyboardTheme.swift:425-426, 569-589` (`cachedValue`, `cachedStamp`, `lastStampCheckTime`)
  - `Shared/CustomWordStore.swift:29-31, 39-65`
  - `Shared/GeoLocationContext.swift:45-47, 90-105`
- **Root Cause**:
  - `LingxiSettings.load()` and `save()` read and write unprotected `private static var cachedValue: LingxiSettings?`, `cachedStamp`, and `lastStampCheckTime` with **no lock/queue**.
  - `LingxiSettings` is a large Swift `struct` containing ARC-managed reference buffers (`[String]`, `[String: String]`, `[ToolbarButtonConfig]`). It is read/mutated on the main thread throughout `KeyboardViewController` and concurrently read on Swift Concurrency / URLSession background executors (`Shared/AIClient.swift:931, 1388, 1633` and background tasks in `KeyboardViewController`).
  - Under Swift's memory model, concurrent unsynchronized read/write of a multi-word struct containing ARC objects causes non-atomic tear, double-release, or `EXC_BAD_ACCESS` crashes.
- **Concrete Fix**:
  - Protect each static cache (`LingxiSettings`, `ThemeCustomization`, `CustomWordStore`, `GeoLocationContext`) with an `NSLock` (iOS 16.0-compatible; avoid iOS 17-only `OSAllocatedUnfairLock` or `os_unfair_lock` misuse in Swift) or a dedicated serial `DispatchQueue`.

---

## Section 2: CONFIRMED DEFECTS — P1 (Functional, State Consistency, Privacy, Layout & Stats)

### [P1-1] `LXRECEIPT2:` Stats Receipts Are NOT Filtered from Clipboard History or Toolbar Paste (Raw Token Leaks Into Host Text Field)

- **Locations**:
  - `Shared/ClipboardStore.swift:79-82` (`ClipboardClassifier.isSensitiveContent`)
  - `Keyboard/KeyboardViewController.swift:4172-4188` (`handleCapturedPasteFromToolbar`)
- **Root Cause**:
  - `ClipboardClassifier.isSensitiveContent` (`ClipboardStore.swift:81`) blocks `SideloadConfigBridge.tokenPrefix` (`LXBRIDGE1:`) and `KeyboardConfigTransfer.receiptPrefix` (`LXRECEIPT1:`), **omitting `KeyboardDataReceipt.prefix` (`LXRECEIPT2:`)**.
  - `handleCapturedPasteFromToolbar` (`KeyboardViewController.swift:4179`) guards `trimmed.hasPrefix(KeyboardConfigTransfer.receiptPrefix)`, **omitting `KeyboardDataReceipt.prefix`**.
  - When a personal-signing user taps `"今天 X 字 · 点按带回 App"` and the receipt falls back to clipboard (`KeyboardViewController.swift:1765, 1769`), tapping paste in the keyboard toolbar inserts the raw multi-kilobyte `LXRECEIPT2:...` Base64 string straight into WeChat/Notes!
- **Concrete Fix**:
  - Add `trimmed.contains(KeyboardDataReceipt.prefix)` to `ClipboardClassifier.isSensitiveContent` and `if trimmed.hasPrefix(KeyboardDataReceipt.prefix) { return }` (with a subtle status hint) to `handleCapturedPasteFromToolbar`.

---

### [P1-2] `importBridgeToken` Reads `UIPasteboard.general.string` Directly After `UIPasteControl`, Re-Triggering iOS 16+ "Allow Paste" Alert

- **Locations**:
  - `Keyboard/KeyboardViewController.swift:513-516` (`importBridgeToken`)
  - Callers via `UIPasteControl`: `KeyboardViewController.swift:1703`, `4176`
- **Root Cause**:
  ```swift
  if pb.changeCount == pasteboardChangeCount,
     pb.string?.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines) {
      pb.items = []
  }
  ```
  - QuickSettings (`QuickSettingsSheetView.swift:222-230`) and Toolbar (`TopToolbarView`) carefully use iOS 16 `UIPasteControl` to obtain `text` with **zero system paste prompt**.
  - However, `importBridgeToken` then directly accesses `pb.string` on line 514 solely to check whether the clipboard still holds the same token before clearing `pb.items = []`. Reading `pb.string` outside the `itemProviders` grant triggers iOS 16+'s `"Paste from Lingxi"` modal dialog!
  - Moreover, `pb.changeCount == pasteboardChangeCount` is **already** an exact, zero-popup monotonicity check guaranteeing the user hasn't copied anything new since the paste began.
- **Concrete Fix**:
  - Remove the `pb.string` comparison on line 514 and check only `if pb.changeCount == pasteboardChangeCount { pb.items = [] }`.

---

### [P1-3] Toolbar T9/26-Key Quick Toggle Breaks When Wubi86 Is Active, Corrupts TypingStats Attribution, & Skips Height Recalculation

- **Locations**:
  - `Keyboard/KeyboardViewController.swift:2200-2204` (`handleToolbarAction(.toggleLayoutQuick)`)
  - `Keyboard/KeyboardViewController.swift:923-925` (`isUsingT9Layout`)
  - `Shared/TypingStatsStore.swift:19-30` (`TypingStatsRecordingContext.init`)
  - `Keyboard/KeyboardViewController.swift:2086-2095, 2454-2458, 1799-1816, 998-1028`
- **Root Cause**:
  1. `QuickSettingsSheetView.swift:265-268` resets `inputScheme` from `.wubi86` to `.quanpin` when switching to `.t9Nine`. However, the toolbar quick toggle (`KeyboardViewController.swift:2200-2204`) mutates `settings.layoutMode = .t9Nine` **without resetting `settings.inputScheme`**.
  2. Because `isUsingT9Layout` (`924`) checks `!settings.inputScheme.isWubi`, the visible keyboard **stays stuck on 26-key Wubi**, while the toolbar button flips to `"26键"`.
  3. Worse, `TypingStatsRecordingContext.init` (`TypingStatsStore.swift:23-24`) tests `settings.layoutMode == .t9Nine` **before** checking `settings.inputScheme`, so all subsequent Wubi86 typing is permanently misattributed to `"t9"`!
  4. None of `toggleLayoutQuick` (`2200`), `toggleChineseEnglish` (`2086`), `executeSwipeCommand(.toggleLang)` (`2454`), `shiftTap`/`shiftDoubleTap` (`1799`), or `adaptToHostTraits` (`998`) call `updatePreferredHeight()`. When `layoutMode == .t9Nine && showNumberRow == true`, Chinese mode has `numRowExtra = 0` (T9 hides the number row) while English mode switches to 26-key with `numRowExtra = 34` — leaving keyboard height off by **34pt** until another event forces a resize.
- **Concrete Fix**:
  - In `toggleLayoutQuick`, mirror QuickSettings: if switching to `.t9Nine && settings.inputScheme.isWubi`, switch `settings.inputScheme = .quanpin`.
  - In `TypingStatsRecordingContext.init`, check `else if settings.layoutMode == .t9Nine && !settings.inputScheme.isWubi`.
  - Call `updatePreferredHeight()` whenever `isUsingT9Layout` changes (language toggle, layout toggle, host trait change).

---

### [P1-4] Six Live State-Refresh Gaps Between `Shared` and `Keyboard`

- **Locations**:
  1. **Custom background wallpaper never live-reloads**: `Shared/Services/SideloadConfigBridge.swift:387-388` always writes `ThemeCustomization.customBackgroundImageName` (`"custom_keyboard_bg.jpg"`). Because the filename string is unchanged, `newTheme != themeCustomization` in `KeyboardViewController.swift:887` evaluates to `false`, skipping `ResolvedTheme.resolve(...)`! Same bug occurs via App Group Darwin `themeChanged` when the user picks a new photo with identical settings.
  2. **Scene Layout Pack swipe maps don't take effect until resize**: `KeyboardCanvasView.LayoutSignature` (`Keyboard/UI/KeyboardCanvasView.swift:84-97`) omits `customSwipeUpMap`, `customSwipeDownMap`, and `theme.customization`. Switching packs in QuickSettings that share `showNumberRow` (e.g., `standard` -> `hamster_pro` or `creator`) yields `geometryChanged == false` (`304, 341`), skipping `buildKeyModels()`, so the old swipe-up/down mappings remain active! One-handed side rails (`KeyboardCanvasView.swift:333`, `T9KeyboardCanvasView.swift:73-80, 236`) also skip refreshing when only custom colors change.
  3. **Elder-Care mode toolbar height desync**: `QuickSettingsSheetView.swift:481` calls `setElderCareMode(...)` (changing `candidateBarHeight` 50 -> 60pt in `LingxiSettings.swift:381`), but `KeyboardViewController.wireQuickSettingsPanel` (`1643-1673`) never updates `toolbarHeightConstraint?.constant = effectiveToolbarHeight` (unlike `reloadConfigurationIfNeeded` line 900). Total keyboard height grows 10pt, giving all 10pt to `bodyContainer` while trapping the toolbar at 50pt and clipping the 22pt elder-care candidates.
  4. **Open panels keep stale theme pills (`AIAssistantPanelView`, `ScreenshotVisionPanelView`, `VoiceInputPanelView`)**:
     - `AIAssistantPanelView.applyTheme(_:)` (`AIAssistantPanelView.swift:665-721`) **never assigns `self.theme = theme`** and never calls `rebuildActionButtons(theme:)`! Any subsequent pill rebuild silently reverts to the *previous* theme.
     - `ScreenshotVisionPanelView.applyTheme(_:)` (`339-377`) and `VoiceInputPanelView.applyTheme(_:)` (`315-349`) never rebuild their preset/mode pills when theme changes while open.
  5. **AI-only `LXBRIDGE1:` import skips panel/translate refresh**: In `KeyboardViewController.swift:519-528`, if a bridge payload updates *only* AI keys/services (no settings/theme diff), `reloadConfigurationIfNeeded()` skips `applyThemeAndSettings()`, `aiPanel.refreshAfterConfigChange` only fires if `activePanel == .ai`, and `aiConfigDarwinObserver` (`358-369`) doesn't clear live-translate's cached `"请先在 App 中填写 AI Key"` error banner.
  6. **Toolbar custom button reordering is a complete no-op**: `TopToolbarView.applyToolbarConfiguration()` (`TopToolbarView.swift:617-633`) calls `addArrangedSubview(btn)` on buttons already inserted during `setupViews()` (`322-329`) without removing them first. In UIKit `UIStackView`, calling `addArrangedSubview` on an already-arranged subview does **not** move its index — user-customized toolbar ordering from the Main App is completely ignored.
- **Concrete Fix**:
  - Track background image file stamp (`AppGroup.fileStamp(of: customBackgroundFileName)`) in `reloadConfigurationIfNeeded()` alongside `newTheme != themeCustomization`.
  - Include `customSwipeUpMap`, `customSwipeDownMap`, and `theme?.customization` (or color signature) in `KeyboardCanvasView.LayoutSignature` and rebuild side rails on theme changes.
  - Add `self.toolbarHeightConstraint?.constant = self.effectiveToolbarHeight` inside `wireQuickSettingsPanel`'s `onSettingsChanged`.
  - Assign `self.theme = theme` + rebuild pills in `AIAssistantPanelView.applyTheme`, `ScreenshotVisionPanelView.applyTheme`, and `VoiceInputPanelView.applyTheme`.
  - In `TopToolbarView.applyToolbarConfiguration()`, remove existing arranged subviews from `leftClusterStack` / `rightClusterStack` (preserving `incognitoPillButton` / `dismissKeyboardButton` placement) before re-adding in `sorted` order.

---

### [P1-5] Severe Landscape (`bodyH = 194pt`) UI Overlaps in Voice, AI & Screenshot Panels + WordActionBar Horizontal Overflow

- **Locations**:
  - `Keyboard/UI/VoiceInputPanelView.swift:237-278`
  - `Keyboard/UI/AIAssistantPanelView.swift:387-478, 725-745`
  - `Keyboard/UI/ScreenshotVisionPanelView.swift:238-283`
  - `Keyboard/UI/TopToolbarView.swift:653, 677, 1000-1065`
- **Root Cause & Exact Geometry**:
  1. **VoiceInputPanelView (landscape `194pt`)**: `topY(7)+topH(30)+5+16+3+5+5+srcH(34)+5` -> `resY = 110`. From bottom: `bottomBar.minY = 194 - 38 - 7 = 149`, `utilityBar.minY = 149 - 32 - 6 = 111`. Line 276 clamps `availH = max(24, 111 - 110 - 5) = 24`, placing `resultTextView` at **`y = 110..134` directly on top of `utilityBar` (`y = 111..143`)**!
  2. **AIAssistantPanelView (landscape `194pt`)**: When `thoughtToggleButton` (22+3) + `draftBar` (24+4) + `refineScroll` (26+5) + `sourceLabel` (18) are active, `contentY = 136`, `contentBottom = 100`. Line 475 clamps `height = max(48, 100 - 136 - 6) = 48`, rendering `outputTextView` at **`y = 136..184` directly over `refineScroll` and `bottomBar` (`y = 151..187`)**! Additionally, toggling history (`725-745`) never hides `sourceLabel` (line 446 only skips laying it out while `showingHistory == true`), leaving `sourceLabel` frozen on top of `historyScroll`.
  3. **ScreenshotVisionPanelView (landscape `194pt`)**: When `actionNoticeBar` is visible, `outY = 85`, `contentBottom = 194 - 36 - 7 - 32 - 6 = 113`. Line 282 clamps `height = max(54, 113 - 85 - 6) = 54`, rendering `outputTextView` at **`y = 85..139` overlapping `actionNoticeBar` (`y = 113..145`)**!
  4. **TopToolbarView `showWordActionBar` (`1000-1065`)**: Places `title` + up to 7 `.required` compression-resistance capsule buttons (`首「X」`, `尾「Y」`, `✨换说法`, `+短语`, `置顶`, `遗忘`, `取消`, totaling ~429pt) in a **non-scrollable** horizontal `UIStackView`. On 375–390pt iPhones and 320pt iPad Floating Keyboards, buttons overflow off the right edge.
  5. **TopToolbarView minimum toolbar height (`653, 677`)**: At `candidateBarHeight = 44` (minimum setting), `stripH (18) + 1 + max(28, 44 - 19) = 47pt > 44pt`, overflowing `candidateBar` 3pt past toolbar bottom.
- **Concrete Fix**:
  - In Voice / AI / Screenshot `layoutSubviews()`, adopt a compact landscape mode (`bounds.height < 220`): reduce padding/bar heights, collapse `sourceCard`/`utilityBar` or move `utilityBar` inline, and never clamp a middle view's height larger than `max(0, contentBottom - contentY - gap)` (or let the panel expand/scroll vertically).
  - Hide `sourceLabel` explicitly when `showingHistory == true` in `AIAssistantPanelView`.
  - Wrap `wordActionContainer`'s stack inside a horizontal `LingxiScrollView`.
  - In `TopToolbarView.layoutSubviews()`, size `candH = max(22, bounds.height - stripH - 1)` when `bounds.height < 48`.

---

### [P1-6] Seven Privacy Leaks in Incognito Mode & Secure Password Fields

- **Locations**:
  1. `Keyboard/KeyboardViewController.swift:4655-4666` (`TextEditingPadView` `.copy` / `.cut`): calls `ClipboardStore.record(sel)` without checking `settings.incognitoModeEnabled` or `isSecureField`.
  2. `Keyboard/KeyboardViewController.swift:4120` (`commitTranslatedOutput`), `Keyboard/UI/AIAssistantPanelView.swift:1289` (`runNegotiationStrategist`), `1622` (`runThreeVariantsInKeyboard`), `Keyboard/UI/ScreenshotVisionPanelView.swift:618, 769`: all call `AIRecentHistoryStore.record(...)` **without checking `incognitoModeEnabled`** (only `AIAssistantPanelView.streamPrompt` line 1942 checks it).
  3. `Keyboard/UI/AIAssistantPanelView.swift:822, 1984`, `Keyboard/UI/ScreenshotVisionPanelView.swift:906`, `Keyboard/UI/VoiceInputPanelView.swift:1022`: all call `ClipboardStore.record(...)` without checking `incognitoModeEnabled` (and pass `changeCount: nil`, which causes `ClipboardStore` to immediately trigger the toolbar clipboard-paste banner for text the user *just* copied inside the keyboard!).
  4. `Keyboard/KeyboardViewController.swift:3405` & `Keyboard/UI/EmojiSymbolPanelView.swift:469`: call `RecentEmojiStore.record(...)` without checking `settings.incognitoModeEnabled` or `isSecureField`.
  5. `Keyboard/KeyboardViewController.swift:2781-2789`: `AIAutoInsightService.learnFromUserEditDiff(...)` executes on `Return` without checking `settings.incognitoModeEnabled` or `isSecureField`.
  6. `Shared/AIClient.swift:932, 1389, 1634`: calls `TypingHabitTracker.shared.recordAIUsage(...)` without checking `settings.incognitoModeEnabled`.
  7. `Keyboard/UI/QuickSettingsSheetView.swift:467`: toggling `incognitoModeEnabled` ON in QuickSettings does not dismiss an active toolbar clipboard banner (unlike `KeyboardViewController.swift:2526` which calls `pasteMonitor.dismissCurrent()`).
- **Concrete Fix**:
  - Centralize an `allowsHistoryPersistence` guard (`!settings.incognitoModeEnabled && !isSecureField`) across `ClipboardStore.record`, `AIRecentHistoryStore.record`, `RecentEmojiStore.record`, `AIAutoInsightService.learnFromUserEditDiff`, and `TypingHabitTracker.recordAIUsage`.
  - Pass `UIPasteboard.general.changeCount` (and `markChangeCountHandled`) when copying AI/OCR/Voice outputs to avoid self-triggering the paste banner.
  - Dismiss `pasteMonitor` in `wireQuickSettingsPanel` whenever `updated.incognitoModeEnabled` transitions to `true`.

---

### [P1-7] `TypingStatsStore` Corrupts WPM/Scheme Totals on Paste/Undo & Misses English Glide/Autocomplete; `AIUsageLedger` Omits OpenAI Whisper STT

- **Locations**:
  - `Keyboard/KeyboardViewController.swift:1422, 2208, 2212, 2429, 2509, 2515, 4238` (`insertFinalText` callers)
  - `Keyboard/KeyboardViewController.swift:1918-1931` (English glide typing)
  - `Keyboard/KeyboardViewController.swift:3298-3348` (English autocomplete replacement)
  - `Shared/AIClient.swift:1668-1729` (OpenAI-compatible `/audio/transcriptions`)
- **Root Cause**:
  1. **Paste/Phrase/OTP/Undo misattribution & WPM inflation**: `insertFinalText(_:checkPairing:)` defaults to `recordTypingStat: true` (passing `typed: true` into `TypingStatsStore.shared.recordCommit`). Inserting a 400-character clipboard item (`2212`), quick phrase (`1422`), OTP (`2208`), or restoring deleted text via Undo (`4238` `restoreUndoBuffer`) records all characters as manually typed under the active scheme (`quanpin`/`wubi86`/`t9`), corrupting `fastestMinuteChars` ("最快一分钟") and double-counting undone text.
  2. **Missing English glide stat**: `KeyboardViewController.swift:1918-1931` commits English glide words via `insertFinalText` without calling `TypingStatsStore.shared.recordGlideWord(...)` (only Chinese glide at line 3384 calls it).
  3. **Missing English autocomplete stat**: `KeyboardViewController.swift:3298-3348` replaces an English prefix directly via `textDocumentProxy.insertText(replacement)` and returns early — never recording the completed net-new characters into `TypingStatsStore` (and never updating `hostSnapshot.beforeInput`).
  4. **Missing Whisper STT ledger entry**: `Shared/AIClient.swift:1668-1729` calls `POST /audio/transcriptions` and returns immediately on line 1716 in dictation mode — **never calling `AIUsageLedgerStore.append(...)`**. In translation mode (lines 1718-1728), only the downstream chat translation call is logged, silently under-reporting STT API cost/usage.
- **Concrete Fix**:
  - Add `recordTypingStats: Bool = true` to `insertFinalText` and pass `false` for clipboard paste, OTP, phrase/template/snippet insertion, AI/OCR/Voice output insertion, and `restoreUndoBuffer`.
  - Call `TypingStatsStore.shared.recordGlideWord(context: typingStatsContext())` in the English glide branch (`1918`).
  - Record net completed characters (`max(0, replacement.count - safeDeleteLen)`) in `TypingStatsStore` and invalidate `hostSnapshot` in English autocomplete (`3335`).
  - Call `AIUsageLedgerStore.append(...)` right after `/audio/transcriptions` succeeds in `AIClient.swift:1713` with model `whisperModel`, `feature: "voice_stt"`.

---

### [P1-8] `AIAssistantPanelView` Service Switcher Pill Gets Permanently Dimmed & Unclickable After Streaming

- **Locations**: `Keyboard/UI/AIAssistantPanelView.swift:1051, 1084-1085, 1856, 1950, 1958, 1993`
- **Root Cause**:
  - `rebuildActionButtons(theme:)` (`1051, 1084-1085`) determines busy state by checking `stopOrRetryButton.title(for: .normal) == "停止"` and sets `isUserInteractionEnabled = false; alpha = 0.45` on the service/model switcher pill.
  - If `rebuildActionButtons` executes while a stream is running (e.g., on theme refresh, config refresh, or panel state update), the pill is disabled — and when streaming finishes/cancels/errors (`1950, 1958, 1993`), `stopOrRetryButton` resets its title to `"重试"`, **but `rebuildActionButtons` is never called**, leaving the switcher pill permanently greyed out and unclickable until the panel is closed and reopened!
- **Concrete Fix**:
  - Store a direct reference (`serviceSwitchButton`) and update its `isUserInteractionEnabled` / `alpha` in a single `setStreamingState(_ isStreaming: Bool)` helper called on stream start, completion, cancellation, and error.

---

### [P1-9] `VoiceInputPanelView` Unsafe Blind `deleteBackward()` Replacement + 5s Watchdog & 200ms Polling Races

- **Locations**:
  - `Keyboard/UI/VoiceInputPanelView.swift:500-508, 819-830, 876-880, 994-996`
  - `Keyboard/KeyboardViewController.swift:1568-1581`
- **Root Cause**:
  1. **Unsafe text replacement**: `VoiceInputPanelView` (`876-880, 994-996`) trims trailing whitespace/newlines before measuring `.count` and calls `onReplaceBeforeCursor?(count, result)` -> `KeyboardViewController.swift:1568-1581`, which executes a blind `for _ in 0..<count { deleteBackward() }` **without using `HostTextReplacementContext`**. If the user had trailing whitespace, moved the cursor, or had selected text while dictation ran, it deletes the wrong characters in the host document.
  2. **Stale 5-second watchdog kills restarted session (`500-508`)**: `DispatchQueue.main.asyncAfter(deadline: .now() + 5.0)` captures only `self` (no session/generation token). If the user stops and restarts recording within 5 seconds, the old timer fires and aborts the newly started recording!
  3. **Overlapping `bridgePollTimer` tasks (`819-830`)**: A 200ms `Timer` unconditionally spawns a new `Task` calling `VoiceIPCBridge.probeHostEngine()` (which has a 750ms HTTP timeout), piling up concurrent requests and out-of-order state mutations when the host engine is unreachable.
- **Concrete Fix**:
  - Route voice replacements through `HostTextReplacementContext.safeReplace(expectedSuffix:beforeInput:...)`.
  - Attach a monotonically incrementing `recordingSessionID: UInt64` to the watchdog `DispatchWorkItem` (and cancel it in `stopAllRecording`).
  - Guard `bridgePollTimer` with an `isPollingBridge` flag (or replace `Timer` with a structured `Task` loop with `Task.sleep`).

---

### [P1-10] `ScreenshotVisionPanelView` Missing Generation Gate, Duplicate Header Buttons, & Stuck Expand Icon; Raw `#paste` Commands Overflow `KeyPopupView`

- **Locations**:
  - `Keyboard/UI/ScreenshotVisionPanelView.swift:107-125, 232-236, 592-775`
  - `Keyboard/UI/KeyboardCanvasView.swift:739, 748`
  - `Keyboard/UI/KeyPopupView.swift:127-137`
- **Root Cause**:
  1. `ScreenshotVisionPanelView.startVisionRecognition()` (`592-775`) has no `AIGenerationGate` token and never rechecks `Task.isCancelled` inside `MainActor.run { ... }` blocks, allowing an older OCR/AI request to overwrite a newer preset's output if the user taps presets rapidly.
  2. `autoShotButton` (`107-115`) and `refreshButton` (`117-125`) are two adjacent top-bar buttons wired to the **exact same action** `scanLatestScreenshot(autoAnalyze: true)`, wasting 54pt of prime top-bar width (and compressing `sourceTitleLabel` to 50pt on small screens).
  3. `setExpandedReadingHeight(_:)` (`232-236`) updates `isExpandedReadingHeight` and notifies the controller, but **never updates `heightToggleButton`'s icon** (expand vs collapse arrow stays stuck).
  4. In `KeyboardCanvasView.swift:739, 748`, swiping up/down on keys bound to Scene Pack macro commands (`#paste`, `#ai3v`, `#undo`, `#copy`) passes the raw `#...` protocol string to `popupView.showSingle(text:)` instead of `KeyboardSwipeCommand.keycapBadge(for:)`. `KeyPopupView.singleLabel` uses 26pt font with no `adjustsFontSizeToFitWidth`, visibly truncating/clipping raw `#paste` inside the keycap bubble.
- **Concrete Fix**:
  - Add a `generation: UInt64` guard in `startVisionRecognition` checked inside every `MainActor.run` block; update `heightToggleButton` image inside `setExpandedReadingHeight`; consolidate `autoShotButton`/`refreshButton` (or make `autoShotButton` open the Shortcuts/photo picker distinct from refresh).
  - Pass `KeyboardSwipeCommand.keycapBadge(for: sec) ?? sec` (and `down`) into `popupView.showSingle`, and enable `adjustsFontSizeToFitWidth = true` + `minimumScaleFactor = 0.55` on `KeyPopupView.singleLabel`.

---

## Section 3: CONFIRMED DEFECTS — P2 (Performance, Contrast, Open Access Edge Cases, Dead Code)

### [P2-1] Synchronous Main-Thread DB/Disk Work & Double-Save / Double-Rebuild Thrashing

- **Locations**:
  - `Keyboard/UI/QuickSettingsSheetView.swift:162-165, 269-271, 304-306, 348-350, 468-470, 482-484, 504-506, ...`
  - `Keyboard/KeyboardViewController.swift:1656-1671, 1749-1761`
  - `Keyboard/UI/AIAssistantPanelView.swift:1089`
  - `Keyboard/UI/ClipboardPanelView.swift:381-383, 620`
- **Root Cause**:
  1. Every toggle chip in `QuickSettingsSheetView` executes:
     `self.settings.save()` -> `onSettingsChanged?(self.settings)` (which calls `manualSettings.save()` a **second** time in `KeyboardViewController.swift:1656`, posting a duplicate Darwin notification and calling `applyThemeAndSettings() -> quickSettingsPanel.updateTheme() -> rebuild()`) -> and then calls `self.rebuild()` a **second** time!
  2. Each `QuickSettingsSheetView.rebuild()` synchronously queries `TypingStatsStore`, `TouchOffsetCalibrator`, `TypingHabitTracker`, `AICognitiveMemoryDB` (`getMeta` × N + `fetchDecisions(limit: 40)`), and `SideloadConfigBridge.loadState()`, destroys and recreates ~45 UIViews, and resets horizontal scroll offsets of the scheme, pack, and skin strips.
  3. `AIAssistantPanelView.rebuildActionButtons()` (`1089`) synchronously runs `AICognitiveMemoryDB.shared.fetchVaultNotes(limit: 12)` on the main thread.
  4. `ClipboardPanelView.makeItemCard` (`381-383`) runs regex-heavy `analyzeScam` + `SmartInfoParser.parse` + `LinkPrivacyCleaner.clean` synchronously for **every** clipboard row on every reload, and line `620` allocates a fresh `DateFormatter()` per draft card.
  5. `KeyboardViewController.returnStatisticsToApp` (`1749-1761`) synchronously JSON-encodes and LZFSE-compresses up to 2 MB of stats/ledger data on the main thread during button tap.
- **Concrete Fix**:
  - Let `KeyboardViewController` be the single owner of `settings.save()` and `rebuild()`, removing redundant saves and duplicate `rebuild()` calls in `QuickSettingsSheetView`.
  - Reuse a single `static let draftDateFormatter` in `ClipboardPanelView`, cache parsed clipboard metadata by item `id`, and move `fetchVaultNotes` / `KeyboardDataReceipt.encode` off the main thread.

---

### [P2-2] Dark-Mode Host Override Ignored, Unchecked Custom Theme Contrast, Low-Contrast Key Hints & Stale Dark Counterpart IDs

- **Locations**:
  - `Keyboard/KeyboardViewController.swift:906-921` (`isDarkInterface`)
  - `Shared/KeyboardTheme.swift:499-505, 704-706, 726`
  - `Keyboard/UI/KeyboardCanvasView.swift:1335, 1342`
- **Root Cause**:
  1. `isDarkInterface` (`906-921`) switches on `traitCollection.userInterfaceStyle` first and only consults `textDocumentProxy.keyboardAppearance` inside `.unspecified`. When iOS is in Light Mode and the user types in a dark-only host app (e.g., Douyin / Bilibili dark comments requesting `keyboardAppearance == .dark`), Lingxi renders a blindingly bright light keyboard!
  2. `ThemeCustomization.resolvedPreset` (`KeyboardTheme.swift:726`) sets `candidateHighlight: accent` directly without checking contrast against `toolbarBackground` / `keyFill`. A user picking a pastel accent on a light theme or dark accent on a dark theme gets unreadable highlighted candidates and active badges.
  3. `KeyboardCanvasView.swift:1335, 1342` renders swipe-up/down hints with `theme.keyHintText.withAlphaComponent(0.44)` / `0.48`, dropping contrast well below 2:1 on light themes (`lingxi_pure`, `sakura_mist`).
  4. `ThemeCustomization.matchingDarkCounterpart(forLightID:)` (`KeyboardTheme.swift:499-505`) checks obsolete preset IDs `"sky_mist"` and `"mint_breeze"` instead of current preset IDs `"lingxi_light"` and `"morandi_sage"`, so those presets always fall back to `"midnight_geek"`.
- **Concrete Fix**:
  - Check `textDocumentProxy.keyboardAppearance == .dark` (return `true`) and `.light` (return `false`) **before** falling back to `traitCollection.userInterfaceStyle`.
  - Enforce minimum WCAG contrast ratio (≥ 4.5:1) for `candidateHighlight` against `toolbarBackground` in `resolvedPreset`, raise key hint alpha to `0.68–0.75`, and update `matchingDarkCounterpart` IDs to match actual `KeyboardThemePreset.presets`.

---

### [P2-3] Offline Inline Macros Blocked When Open Access Is Off + Misleading "Copied" Toast & Broken Location Button

- **Locations**:
  - `Keyboard/UI/TopToolbarView.swift:929`
  - `Keyboard/KeyboardViewController.swift:2262-2295`
  - `Keyboard/UI/AIAssistantPanelView.swift:1983`, `ScreenshotVisionPanelView.swift:905`, `VoiceInputPanelView.swift:1021`
  - `Keyboard/UI/ClipboardPanelView.swift:752-756`
- **Root Cause**:
  1. `TopToolbarView.swift:929` gates `hasInlineCommand: inlineAICommand != nil && hasFullAccess`, blocking all 5 **100% offline** inline macros (`lintFix`, `privacyMask`, `toggleTraditional`, `cleanURL`, `platformSafe` at `KeyboardViewController.swift:2262-2295`) whenever Open Access is disabled.
  2. Writing `UIPasteboard.general.string = text` silently fails in an iOS keyboard extension when `hasFullAccess == false`, yet `AIAssistantPanelView:1983`, `ScreenshotVisionPanelView:905`, and `VoiceInputPanelView:1021` still flash `"✓已复制"` / `"✓已复"`.
  3. In `ClipboardPanelView.swift:752-756`, tapping `"📍 位置"` when `GeoLocationContext` is empty literally inserts the placeholder string `"我的位置"` into the user's text field instead of showing an explanation.
- **Concrete Fix**:
  - Change line 929 to `hasInlineCommand: inlineAICommand != nil && (hasFullAccess || inlineAICommand?.offlineMacro != nil)`.
  - Guard pasteboard copy actions with `hasFullAccess` (showing `"需完全访问"` or falling back to local `ClipboardStore` with accurate feedback).
  - Disable or prompt `"请先在 App 刷新位置"` instead of inserting `"我的位置"`.

---

### [P2-4] Live-Translate Error Banner Deep-Links to `ai-settings` for Non-Config Errors & Swallows `openURL` Failures

- **Locations**:
  - `Keyboard/UI/LiveInputDockView.swift:310`
  - `Keyboard/KeyboardViewController.swift:1238, 1376-1383, 1629`
- **Root Cause**:
  - `LiveInputDockView.swift:310` unconditionally appends `"（点此一键修复）"` and `KeyboardViewController.swift:1376-1383` unconditionally opens `lingxi://ai-settings` for *any* translate error — even `"剪贴板为空，请先复制要翻译的内容"` or transient network timeouts.
  - Four call sites (`1238, 1379, 1382, 1629`) call `openURLFromExtension(...) { _ in }`, silently discarding `false` when the host app blocks URL launching, leaving the user thinking the tap did nothing.
- **Concrete Fix**:
  - Only show `"（点此一键修复）"` / open `lingxi://ai-settings` for missing-key / auth / Full-Access errors.
  - Surface a brief inline banner/status when `openURLFromExtension` returns `false`.

---

### [P2-5] Uncancelled Timers/Tasks in `deinit`, Inconsistent Selected-Text Replacement, & Non-Scrollable Clipboard Card Action Row

- **Locations**:
  - `Keyboard/KeyboardViewController.swift:324-328, 4551, 4707`
  - `Keyboard/UI/ClipboardPanelView.swift:422-440`
  - `Keyboard/UI/EmojiSymbolPanelView.swift:249`
- **Root Cause**:
  1. `KeyboardViewController.deinit` (`324-328`) cancels `deleteTimer` / `deleteRepeatTimer`, but omits `undoHideTimer`, `postAppearWorkItem`, `translateDebounceWorkItem`, and `translateTask`.
  2. `KeyboardViewController.swift:4551, 4707` executes `deleteBackward()` before `insertText(out)` when `selectedText` is non-empty, inconsistent with `2257` and `1467` (which rely on `insertText` atomically replacing the active selection; in several UIKit/WebKit editors, calling `deleteBackward()` then `insertText()` asynchronously can double-delete or race).
  3. `ClipboardPanelView.swift:422-440` places `badge` + `warnLbl` + `otpBtn` + `cleanBtn` + `aiBtn` + `bangBtn` + `pinBtn` + `delBtn` in a non-scrollable horizontal `UIStackView` (`metaStack`), squishing/truncating buttons on 375pt iPhones whenever OTP + scam + clean-link appear on the same item.
  4. `EmojiSymbolPanelView.swift:249` sets `bottomBar.distribution = .fillProportionally`, making the icon-only delete button disproportionately narrow compared to `"ABC 返回键盘"`.
- **Concrete Fix**:
  - Invalidate/cancel all timers, work items, and tasks in `deinit`.
  - Standardize selection replacement to atomic `insertText(out)` (without preceding `deleteBackward()`).
  - Wrap `ClipboardPanelView` action pills in a horizontal scroll strip (matching `makeSmartInfoStripView`) and give `EmojiSymbolPanelView`'s delete button an explicit `>= 64pt` width constraint.

---

### [P2-6] Dead Views & Unreachable Code in Toolbar, AI Panel & Edit Pad

- **Locations**:
  - `Keyboard/UI/TopToolbarView.swift:133-147, 487-555, 758-780` (`aiPromptBar`, `translateBar` — 12 permanently hidden subviews still instantiated, themed, and laid out on every `layoutSubviews()` pass)
  - `Keyboard/UI/AIAssistantPanelView.swift:905-917` (dead `cycleScenePersona()` with no UI trigger)
  - `Keyboard/UI/TextEditingPadView.swift:17` + `Keyboard/KeyboardViewController.swift:4673-4674` (`case .selectAll: break`)
- **Concrete Fix**:
  - Remove dead `aiPromptBar`/`translateBar` subviews from `TopToolbarView` (reclaiming memory and layout cycles on every frame), remove or wire `cycleScenePersona()`, and remove unused `.selectAll`.

---

## Section 4: `Shared` <-> `Keyboard` Live State Consistency Matrix

Audit of whether changes arriving via **App Group Darwin notification**, **in-keyboard QuickSettings / Toolbar**, or **`LXBRIDGE1:` paste (personal signing)** take effect immediately without reloading the keyboard:

| State Domain | App Group Live Refresh | `LXBRIDGE1:` Paste Live Refresh | In-Keyboard Change Live Refresh | Confirmed Gap(s) |
| --- | :---: | :---: | :---: | --- |
| **Core Settings (fuzzy, sound, haptic, glide, number row)** | Pass | Pass | Pass | Double-save & double-rebuild in QuickSettings ([P2-1]). |
| **Input Scheme & T9/26-Key Layout** | Pass | Pass | **Partial** | Toolbar `.toggleLayoutQuick` leaves Wubi stuck & skips `updatePreferredHeight()` ([P1-3]). |
| **Scene Layout Pack (swipe up/down maps)** | **FAIL** | **FAIL** | **FAIL** | `KeyboardCanvasView.LayoutSignature` ignores swipe maps; stale bindings until resize ([P1-4 #2]). |
| **Elder-Care Mode (`candidateBarHeight`)** | Pass | Pass | **FAIL** | QuickSettings skips `toolbarHeightConstraint?.constant = effectiveToolbarHeight` ([P1-4 #3]). |
| **Toolbar Button Order** | **FAIL** | **FAIL** | N/A | `UIStackView.addArrangedSubview` does not reorder existing arranged subviews ([P1-4 #6]). |
| **Theme Preset & Appearance Mode** | **Partial** | **Partial** | **Partial** | Open AI / Screenshot / Voice panels keep stale pill colors; AI panel never updates `self.theme` ([P1-4 #4]); `isDarkInterface` ignores host `.dark` in light mode ([P2-2]). |
| **Custom Wallpaper Image** | **FAIL** | **FAIL** | N/A | Fixed filename `"custom_keyboard_bg.jpg"` causes `newTheme == themeCustomization` skip ([P1-4 #1]). |
| **Active AI Service / Model / API Key** | **Partial** | **Partial** | Pass | AI-only bridge import skips refresh if AI panel closed; live-translate error banner stays stale ([P1-4 #5]); AI switcher pill stuck dimmed after streaming ([P1-8]). |
| **TypingStats & Clear Cutoff** | Pass | Pass | **Partial** | Paste/OTP/undo corrupt WPM & scheme totals; English glide/autocomplete omitted ([P1-7]). |
| **Incognito Mode** | Pass | Pass | **Partial** | 7 persistence paths ignore `incognitoModeEnabled`; QuickSettings toggle leaves clipboard banner open ([P1-6]). |

---

## Section 5: HIGH-LEVERAGE KEYBOARD UX POLISH (Personal-Signing & Daily Typing Craft)

These are **not** compile bugs or crashes, but high-impact improvements that noticeably elevate personal-signing reliability and everyday feel:

1. **Proactive Zero-Popup "新配置就绪" Pill in Toolbar (`UIPasteControl`)**:
   - In personal-signing mode (`!AppGroup.isAvailable && hasFullAccess`), `UIPasteboard.general.contains(pasteboardTypes: [SideloadConfigBridge.pasteboardType])` is a **metadata-only check that triggers zero system alerts**.
   - Checking this on `viewWillAppear` / `textDidChange` and surfacing a compact, dismissible `UIPasteControl` pill (`"接收 App 新配置"`) directly in `TopToolbarView` eliminates the friction of hunting inside QuickSettings after changing settings or API keys in the Main App.
2. **Replace Direct `UIPasteboard.general.string` Reads in AI & Screenshot Panels With `UIPasteControl`**:
   - `KeyboardViewController.swift:4193` (`openAIPanel`) and the `"粘贴接收配置"` fallback button in `AIAssistantPanelView` / `ScreenshotVisionPanelView` call `tryImportBridgeTokenFromPasteboardIfPresent()` / `pb.string`, which triggers iOS 16+'s disruptive `"Allow Paste"` system prompt. Swapping those buttons to styled `UIPasteControl` (matching QuickSettings) makes the entire personal-signing handoff 100% prompt-free.
3. **Avoid Unsolicited Local Network Permission Prompt in `VoiceIPCBridge.probeHostEngine()`**:
   - `Shared/VoiceIPCBridge.swift:159` unconditionally hits `http://127.0.0.1:49271/voice/state` every time the Voice panel opens when `!AppGroup.isAvailable`. Even loopback probes in iOS extensions can occasionally surface confusing network errors or burn 750ms of UI state delay when the user has never warmed up host voice. Gate loopback probing behind a user-initiated `"连接后台语音"` toggle or recent warm-up timestamp.
4. **Preserve Scroll Position & Show Active AI Service Summary in `QuickSettingsSheetView`**:
   - Right now every tap in QuickSettings recreates all subviews and snaps the horizontal scheme/pack/skin strips back to `x = 0` (annoying when toggling items on the right side like Wubi86 or dark skins). Persist horizontal/vertical `contentOffset` across incremental updates, and show a 1-line compact badge of the currently active AI service + model (e.g., `"AI: DeepSeek · deepseek-chat"`) right beside the bridge status so personal-signing users can immediately verify their active model without opening the AI panel.
5. **T9 Long-Press Digit Visual & Haptic Confirmation**:
   - In `Keyboard/UI/T9KeyboardCanvasView.swift:659-673`, long-pressing a T9 key (`2`–`9`) commits the digit directly without popping a `KeyPopupView` preview bubble or distinct haptic tick, making long-press timing feel invisible compared to 26-key `KeyboardCanvasView`.
6. **Hit-Target Ergonomics & iPad Floating Keyboard (320pt) Adaptation**:
   - `LiveInputDockView` close/clear buttons are `24–28pt` without hit-area insets (`point(inside:with:)` expansion to 44×44pt dramatically cuts mis-taps).
   - On iPad Floating Keyboard (`width == 320pt`), `ScreenshotVisionPanelView`'s 4 right-side header buttons (`42+54+30+50 + gaps = 188pt`) leave only `~70pt` for `sourceTitleLabel` and `AIAssistantPanelView`'s row-1 buttons squeeze `inputBoxButton` to ~145pt. Adding a compact `bounds.width < 340` layout branch keeps both panels crisp on iPad Floating and iPhone SE.
7. **Remove `Shared/DesignTokens.swift` From `LingxiKeyboard` Target Membership**:
   - `DesignTokens.swift` imports `SwiftUI` and defines `enum Design` used exclusively by `App/**`. Moving it to `App/Theme/DesignTokens.swift` (or excluding it from `LingxiKeyboard` in `project.yml`) removes an unnecessary `SwiftUI` framework link from the keyboard extension, trimming cold-launch time and dirty memory footprint.
