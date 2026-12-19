import UIKit

/// 键盘侧功能发现的接线：把「此刻的情境」翻译成 `FeatureHintCatalog.Trigger`，并在合适时给出一条提示。
///
/// 与顶栏其它被动提示的关系（见 DESIGN.md §6 的优先级）：
/// 这里**不新增顶栏状态**，只复用现有的瞬时提示条 `showTransientNotice`，
/// 且只在组字条、剪贴板接管条、选区魔法条、内联命令条、截屏提示都**没有**出现时才展示——
/// 提示永远排在最后，绝不挤占用户正在做的事，也**不在用户什么都没做时凭空出现**：
/// 每条提示都必须绑定一个「用户刚完成某件事」的情境。
///
/// 性能：`refreshToolbar` 位于每键热路径。本函数的全部前置判断都是纯内存比较，
/// 只有在「确实命中一条未看过的提示」时才会读一次小文件，并在展示后写一次。
/// 没命中时不触碰磁盘、不分配大对象。
extension KeyboardViewController {
    /// 决定此刻要不要出一条功能提示。返回要显示的提示；大多数调用返回 nil。
    ///
    /// - Parameters:
    ///   - isActivelyComposing: 正在拼拼音 / 打英文。
    ///   - hasSelectedText: 宿主里有选中文字（选区魔法条会占用顶栏）。
    ///   - inlineCommand: 本次刷新已经算好的内联命令匹配结果（避免重复计算）。
    func evaluateFeatureHint(
        isActivelyComposing: Bool,
        hasSelectedText: Bool,
        inlineCommand: InlineAICommandMatch?
    ) -> FeatureHintCatalog.Hint? {
        // 隐私优先：密码框 / 无痕模式下不出提示，也不落任何「已看过」记录。
        guard !isSecureField, !settings.incognitoModeEnabled else { return nil }
        // 只在字母键盘面板上出提示；剪贴板、表情、AI 等面板打开时不打扰。
        guard activePanel == .letters else { return nil }
        // 正在组字、输入 AI 指令或翻译源文本时绝不打断。
        guard !isActivelyComposing, aiPromptDraft == nil, !isTranslateMode else { return nil }
        // 顶栏已被其它事务占用时不叠加。
        guard !hasSelectedText, inlineCommand == nil,
              pasteMonitor.bannerState == .hidden, pendingDetectedScreenshot == nil else { return nil }

        // —— 以上全部是内存判断。到这一步才确定「现在适合出提示」。 ——
        let trigger = currentFeatureHintTrigger()
        // 没有情境（用户还没完成任何可识别的事）时不出提示，也不消耗冷却与已看记录。
        guard trigger != .none else { return nil }

        var store = featureHintSeenStoreCache.load { FeatureHintSeenStore.load() }
        guard store.cooldownElapsed(FeatureHintCatalog.globalCooldown),
              let hint = FeatureHintCatalog.hint(for: trigger, seen: store.seen) else { return nil }

        store.markSeen(hint.id)
        store.save()
        featureHintSeenStoreCache.update(store)
        return hint
    }

    /// 把键盘当前已读到的状态归类成情境。不额外读取宿主内容——全部复用已有快照。
    private func currentFeatureHintTrigger() -> FeatureHintCatalog.Trigger {
        // 输入框类型：搜索 / 邮箱 / 网址。用户在这里打的东西往往含隐私（手机号、邮箱、单号），
        // 值得介绍离线脱敏。但必须等用户**停下来**——光标前有一段完整内容才提示，
        // 不能在他还在往搜索框里敲字的中途弹出。
        switch cachedKeyboardType {
        case .webSearch, .emailAddress, .URL:
            guard let before = hostSnapshot.beforeInput, !before.isEmpty else { return .none }
            let lastToken = before.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
            let minimum = cachedKeyboardType == .webSearch ? 2 : 4
            return lastToken.count >= minimum ? .searchOrAddressField : .none
        default:
            break
        }

        guard let before = hostSnapshot.beforeInput, !before.isEmpty else { return .none }
        let tail = before.suffix(120)

        // 长句判定：光标前最近一句的汉字数。只看最后一个句子分隔符之后的部分。
        let sentenceSeparators: Set<Character> = ["\n", "。", "！", "？", "!", "?", ";", "；"]
        let sentenceStart = tail.lastIndex(where: { sentenceSeparators.contains($0) }).map { tail.index(after: $0) } ?? tail.startIndex
        let hanCount = tail[sentenceStart...].unicodeScalars.filter { $0.properties.isIdeographic }.count
        if hanCount >= 12 {
            return .finishedLongSentence
        }

        return .none
    }
}
