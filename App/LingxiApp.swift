import SwiftUI
import UIKit

@main
struct LingxiApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .onOpenURL { url in
                    guard url.scheme == "lingxi" else { return }
                    switch url.host {
                    case "keyboard-receipt":
                        appState.requestedTab = 0
                        if let receipt = KeyboardConfigTransfer.receipt(from: url),
                           appState.acceptKeyboardReceipt(receipt) {
                            appState.globalToastMessage = "键盘已确认接收本批配置，可以开始试打。"
                        } else {
                            appState.globalErrorMessage = "回执已过期或不属于当前配置，请重新传递。"
                        }
                    case "keyboard-data":
                        // 小回执直接在地址里；大回执需要用户在 App 里点系统粘贴按钮，不偷偷读取剪贴板
                        if let token = KeyboardDataReceipt.token(from: url) {
                            let result = appState.importKeyboardText(token)
                            if result.ok {
                                appState.globalToastMessage = result.message
                            } else {
                                appState.globalErrorMessage = result.message
                            }
                            appState.showTypingStats = result.ok
                        } else {
                            appState.showKeyboardDataImport = true
                        }
                    case "typing-stats":
                        appState.refreshAll()
                        appState.showTypingStats = true
                    case "auth-callback":
                        Task {
                            // 从浏览器回到 App 完成登录：成功或失败都要告诉用户，不能悄无声息
                            do {
                                try await appState.completeApplePasskeySignIn(callbackURL: url)
                                appState.requestedTab = 0
                                appState.globalToastMessage = "已登录云端账号"
                            } catch {
                                appState.requestedTab = 0
                                appState.globalErrorMessage = "登录没有完成：\(error.localizedDescription)"
                            }
                        }
                    case "assistant":
                        // 只有无 text 查询项的交接 URL 才消费暂存文件；非法直接 URL 不能误删另一批有效交接。
                        let request = FlagshipLaunch.request(from: url) ?? (FlagshipLaunch.hasDirectText(url) ? nil : FlagshipLaunch.consume())
                        if let request {
                            appState.flagshipLaunch = request
                            appState.requestedTab = 2
                        } else {
                            appState.globalErrorMessage = "这段文字无法交给任务助手，请在灵犀中重新粘贴；无痕模式不会保留转交文本。"
                        }
                    case "ai-settings":
                        appState.revealAIServices = true
                        appState.requestedTab = 2
                    case "permissions":
                        appState.showPermissionsCenter = true
                    case "voice-warmup":
                        appState.requestedTab = 0
                        appState.voiceEngineBannerMessage = "正在准备键盘内的语音输入…"
                        Task {
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            let res = await BackgroundVoiceEngine.shared.warmUp()
                            await MainActor.run {
                                appState.voiceEngineBannerMessage = res.message
                            }
                        }
                    case "voice-translate":
                        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        let autoStart = comps?.queryItems?.contains(where: { $0.name == "autostart" && $0.value == "1" }) == true
                        let modeRaw = comps?.queryItems?.first(where: { $0.name == "mode" })?.value
                        appState.voiceTranslatorInitialMode = modeRaw.flatMap { VoiceTranslateMode(rawValue: $0) }
                        appState.voiceTranslatorAutoStart = autoStart
                        appState.showVoiceTranslator = true
                    case "screenshot-ai":
                        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        let auto = comps?.queryItems?.contains(where: { $0.name == "auto" && $0.value == "1" }) == true
                        let delID = comps?.queryItems?.first(where: { $0.name == "deleteId" })?.value
                        appState.screenshotAutoAnalyze = auto
                        appState.pendingDeleteScreenshotAssetID = delID
                        appState.showScreenshotVision = true
                    default:
                        break
                    }
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .inactive || newPhase == .background {
                        appState.flushPendingSaves()
                    } else if newPhase == .active {
                        appState.refreshAll()
                        appState.scheduleAutoSyncIfNeeded()
                        LiveLocationLexiconService.shared.autoRefreshIfStale()
                        let relayCfg = ClipboardRelayConfig.load()
                        if relayCfg.autoRelayEnabled, !relayCfg.pairCode.isEmpty {
                            Task {
                                if let items = try? await ClipboardRelayService.shared.pullLatest(pairCode: relayCfg.pairCode),
                                   let newest = items.first,
                                   newest.id > relayCfg.lastPulledID,
                                   !newest.contentText.hasPrefix(ClipboardRelayCrypto.prefix),
                                   !ClipboardClassifier.isSensitiveContent(newest.contentText) {
                                    await MainActor.run {
                                        appState.reloadClipboard()
                                    }
                                }
                            }
                        }
                    }
                }
        }
    }
}
