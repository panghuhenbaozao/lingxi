import UIKit

/// 剪贴板顶部提醒胶囊状态。
enum ClipboardBannerState: Equatable {
    case hidden
    case detectedNewContent(changeCount: Int, isURL: Bool, isNumber: Bool)
    case readyPreview(item: ClipboardItem)
}

/// 剪贴板变更侦测器：
/// - 当开启「允许完全访问」与「自动读取剪贴板预览」时，对每个新 `changeCount` 最多主动读取一次正文并直接展示完整预览与验证码；
/// - 若用户关闭自动预览或在系统「允许粘贴」弹窗点拒绝，同一 `changeCount` 不再重复弹窗，优雅回退为「查看 / 粘贴」原生按钮（彻底告别第三方键盘扩展中 `UIPasteControl` 远程槽位渲染为空白蓝框的问题）。
final class PasteboardMonitor {
    private(set) var bannerState: ClipboardBannerState = .hidden
    private var dismissedChangeCount: Int = -1
    private var activeChangeCount: Int = -1
    private var lastCheckedAt: CFTimeInterval = 0
    private var lastObservedChangeCount: Int = -1
    private var lastProactiveReadChangeCount: Int = -1
    private var detectGeneration: UInt64 = 0

    func refresh(
        settings: LingxiSettings,
        force: Bool = false,
        allowProactiveStringRead: Bool = false,
        isSecureField: Bool = false,
        onChange: @escaping (ClipboardBannerState) -> Void
    ) {
        guard settings.clipboardBannerEnabled && !settings.incognitoModeEnabled && !isSecureField else {
            detectGeneration &+= 1
            activeChangeCount = -1
            if bannerState != .hidden {
                bannerState = .hidden
                onChange(.hidden)
            }
            return
        }

        let now = CACurrentMediaTime()
        if !force, now - lastCheckedAt < 1.2 {
            return
        }
        lastCheckedAt = now

        let pb = UIPasteboard.general
        let currentCount = pb.changeCount

        // 快速通路：changeCount 未变动且已有明确状态时，跳过重复的跨进程 hasStrings 与磁盘 JSON 解码
        if !force && currentCount == lastObservedChangeCount,
           currentCount == activeChangeCount && bannerState != .hidden {
            return
        }
        lastObservedChangeCount = currentCount

        // 1. 若系统剪贴板无字符串，检查是否有跨屏剪贴板接力或主 App 刚写入的待展示条目
        guard pb.hasStrings else {
            if let pending = ClipboardStore.pendingBannerItem() {
                bannerState = .readyPreview(item: pending)
                onChange(bannerState)
            } else {
                bannerState = .hidden
                onChange(.hidden)
            }
            return
        }

        // 1.5 保险箱复制的敏感内容带有 Concealed 标记：不入历史、不弹预览（只检查类型，不读取内容）
        if ConcealedPasteboard.isConcealed(pb) {
            dismissedChangeCount = currentCount
            ClipboardStore.markChangeCountHandled(currentCount)
            if bannerState != .hidden {
                bannerState = .hidden
                onChange(.hidden)
            }
            return
        }

        // 2. 若当前系统 changeCount 已消费，仍检查是否有跨设备秒传的新待展示条目
        if currentCount == dismissedChangeCount || currentCount == ClipboardStore.lastHandledChangeCount() {
            if let pending = ClipboardStore.pendingBannerItem() {
                bannerState = .readyPreview(item: pending)
                onChange(bannerState)
                return
            }
            if bannerState != .hidden {
                bannerState = .hidden
                onChange(.hidden)
            }
            return
        }

        // 3. 若当前 changeCount 已经处于预览展示态，保持显示不重复重入
        if currentCount == activeChangeCount, bannerState != .hidden {
            onChange(bannerState)
            return
        }

        // 3.5 若 App Group / 跨屏接力已有「电脑反向键盘」待展示条目，优先直接展示零弹窗预览
        let pendingItem = ClipboardStore.pendingBannerItem()
        if let pending = pendingItem, pending.isReverseKeyboard {
            activeChangeCount = currentCount
            bannerState = .readyPreview(item: pending)
            onChange(bannerState)
            return
        }

        // 4. 开启「自动读取剪贴板预览」且拥有完全访问时，对每个新 changeCount 最多读取一次正文以直接显示预览与验证码；
        // 放在普通 pendingItem 之前，避免用户未关闭上一条预览就复制新内容时仍残留旧预览。
        // 若用户点了「不允许粘贴」(pb.string == nil)，同一 changeCount 绝不重复弹窗，平滑回退到「查看 / 粘贴」原生按钮。
        let shouldRead = InputStabilityGuard.shouldProactivelyReadClipboardPreview(
            changeCount: currentCount,
            lastAttemptedChangeCount: lastProactiveReadChangeCount,
            hasFullAccess: allowProactiveStringRead,
            isIncognito: settings.incognitoModeEnabled,
            isSecureField: isSecureField,
            autoReadPreviewEnabled: settings.autoReadClipboardPreview
        )
        if shouldRead {
            lastProactiveReadChangeCount = currentCount
            if let text = pb.string {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    // L1 安全防线：若剪贴板为身份证号、银行卡号、私钥、显式密码或配置交接口令，立即屏蔽并跳过横幅提示
                    if ClipboardClassifier.isSensitiveContent(trimmed) {
                        dismissedChangeCount = currentCount
                        ClipboardStore.markChangeCountHandled(currentCount)
                        bannerState = .hidden
                        onChange(.hidden)
                        return
                    }
                    let item = ClipboardStore.record(trimmed, changeCount: nil)
                        ?? ClipboardItem(text: trimmed)
                    activeChangeCount = currentCount
                    bannerState = .readyPreview(item: item)
                    onChange(bannerState)
                    return
                }
            }
        }

        // 4.5 若未主动读取新系统剪贴板，且 pending 不是上一条未关闭的旧系统复制，则展示跨屏接力/主 App 写入的待展示条目
        let isFreshRelayPending = !(activeChangeCount >= 0 && currentCount != activeChangeCount)
        if let pending = pendingItem, isFreshRelayPending, !shouldRead {
            activeChangeCount = currentCount
            bannerState = .readyPreview(item: pending)
            onChange(bannerState)
            return
        }

        detectGeneration &+= 1
        let expectedDetectGen = detectGeneration
        let patterns: Set<UIPasteboard.DetectionPattern> = [.probableWebURL, .number, .probableWebSearch]
        pb.detectPatterns(for: patterns) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.detectGeneration == expectedDetectGen,
                      currentCount == self.lastObservedChangeCount,
                      currentCount != self.dismissedChangeCount else { return }
                if case .readyPreview = self.bannerState { return }
                let matched = (try? result.get()) ?? []
                self.activeChangeCount = currentCount
                let state = ClipboardBannerState.detectedNewContent(
                    changeCount: currentCount,
                    isURL: matched.contains(.probableWebURL),
                    isNumber: matched.contains(.number)
                )
                self.bannerState = state
                onChange(state)
            }
        }
    }

    /// 仅在内存中临时收起横幅（用于密码框/无痕模式切换），绝不向磁盘写入 handled 状态。
    func hideTemporarily() {
        detectGeneration &+= 1
        activeChangeCount = -1
        bannerState = .hidden
    }

    /// 用户主动点按「查看」后将剪贴板内容展开为完整顶栏预览（含验证码提取 / 净链 / 防诈雷达）。
    /// 命中敏感规则时返回 nil 并自动收起横幅，避免敏感信息驻留顶栏。
    @discardableResult
    func revealPreview(_ rawText: String, settings: LingxiSettings) -> ClipboardItem? {
        let count = UIPasteboard.general.changeCount
        lastProactiveReadChangeCount = count
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismissCurrent()
            return nil
        }
        if ConcealedPasteboard.isConcealed() || ClipboardClassifier.isSensitiveContent(trimmed) {
            dismissedChangeCount = count
            ClipboardStore.markChangeCountHandled(count)
            activeChangeCount = -1
            bannerState = .hidden
            return nil
        }
        let item: ClipboardItem
        if settings.incognitoModeEnabled {
            item = ClipboardItem(text: trimmed)
        } else {
            item = ClipboardStore.record(trimmed, changeCount: nil) ?? ClipboardItem(text: trimmed)
        }
        activeChangeCount = count
        bannerState = .readyPreview(item: item)
        return item
    }

    func handleCapturedPaste(_ text: String, settings: LingxiSettings) -> (item: ClipboardItem?, shouldOfferOTPChoice: Bool) {
        let count = UIPasteboard.general.changeCount
        // 隐身无痕模式或保险箱内容：照常粘贴，但绝不写入剪贴板历史或无痕盘状态
        if settings.incognitoModeEnabled || ConcealedPasteboard.isConcealed() {
            dismissedChangeCount = count
            hideTemporarily()
            return (nil, false)
        }
        let item = ClipboardStore.record(text, changeCount: nil)
        if let item, settings.smartOTPExtraction, let code = item.extractedCode, item.text.count > code.count + 4 {
            activeChangeCount = count
            bannerState = .readyPreview(item: item)
            return (item, true)
        }
        dismissCurrent()
        return (item, false)
    }

    func dismissCurrent() {
        detectGeneration &+= 1
        let countToMark: Int
        switch bannerState {
        case .detectedNewContent(let count, _, _):
            countToMark = count
        case .readyPreview:
            countToMark = activeChangeCount >= 0 ? activeChangeCount : UIPasteboard.general.changeCount
        case .hidden:
            countToMark = activeChangeCount
        }
        let incognito = LingxiSettings.load().incognitoModeEnabled
        if countToMark >= 0 {
            dismissedChangeCount = countToMark
            if !incognito {
                ClipboardStore.markChangeCountHandled(countToMark)
            }
        } else if !incognito {
            ClipboardStore.clearPendingBanner()
        }
        activeChangeCount = -1
        bannerState = .hidden
    }
}
