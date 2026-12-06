import Foundation

/// 输入稳定性守护器（纯逻辑，零 UIKit 依赖，可供主 App / 键盘扩展 / 单元测试直接复用）：
/// 解决微信/QQ/抖音/小红书等宿主 App 在用户点击「发送」后异步清空输入框并回调 `textDidChange`
/// 导致刚敲下的下一句拼音被误清空（莫名吞字），以及英文前缀替换误删已发送内容等问题。
public enum InputStabilityGuard {
    /// 键盘自身调用 `insertText` / `deleteBackward` / `setMarkedText` 后，宿主回声 `textDidChange` 的保护窗（秒）。
    public static let internalEditEchoWindow: TimeInterval = 0.45
    /// 用户正在连续按键输入时的防误清保护窗（秒）。
    public static let activeTypingGraceWindow: TimeInterval = 2.0
    /// 用户点击「发送 / 回车」后，宿主执行发送动画与清空输入框的异步保护窗（秒）。
    public static let postReturnGraceWindow: TimeInterval = 1.5

    /// 判断 `textDidChange(_:)` 回调时是否应当清空当前中文/双拼/九键/五笔组合缓冲（`rawComposing`）。
    ///
    /// 核心原则：
    /// 1. 仅当用户真正切换到**另一个不同类型的输入框**（`hostFieldChanged == true`）时立即清空；
    /// 2. 刚刚发生过内部编辑、刚刚按键、或刚刚点击「发送」后，宿主异步回传的 `textDidChange` **绝对禁止清空**正在输入的新字；
    /// 3. 默认关闭「输入框内嵌拼音」（`hasActiveMarkedText == false`）时，`rawComposing` 仅存在于键盘本地缓冲，
    ///    与宿主输入框文本完全独立——同一输入框内收到新聊天气泡或发送清空回执时，绝不抹除用户键盘里未上屏的拼音！
    public static func shouldClearComposingOnTextDidChange(
        hasRawComposing: Bool,
        hasEnglishComposing: Bool,
        hasActiveMarkedText: Bool,
        hostFieldChanged: Bool,
        secondsSinceLastInternalEdit: TimeInterval,
        secondsSinceLastKeystroke: TimeInterval,
        secondsSinceLastReturn: TimeInterval
    ) -> Bool {
        if hostFieldChanged {
            return hasRawComposing || hasEnglishComposing || hasActiveMarkedText
        }
        if secondsSinceLastInternalEdit < internalEditEchoWindow {
            return false
        }
        if secondsSinceLastKeystroke < activeTypingGraceWindow {
            return false
        }
        if secondsSinceLastReturn < postReturnGraceWindow {
            return false
        }
        // 本地拼音缓冲（未写入宿主 markedText）绝不因同一输入框的异步 textDidChange 被吞掉
        if hasRawComposing && !hasActiveMarkedText {
            return false
        }
        return hasActiveMarkedText || hasEnglishComposing
    }

    /// 独立判断英文直接上屏模式下的 `englishComposing` 是否已与宿主输入框失同步（需要清理，防止后续点候选误删）。
    public static func shouldClearEnglishComposingOnTextDidChange(
        englishComposing: String,
        documentBeforeInput: String?,
        hostFieldChanged: Bool,
        secondsSinceLastInternalEdit: TimeInterval,
        secondsSinceLastKeystroke: TimeInterval,
        secondsSinceLastReturn: TimeInterval
    ) -> Bool {
        guard !englishComposing.isEmpty else { return false }
        if hostFieldChanged { return true }
        if secondsSinceLastInternalEdit < internalEditEchoWindow { return false }
        if secondsSinceLastReturn < postReturnGraceWindow && secondsSinceLastKeystroke < activeTypingGraceWindow {
            return false
        }
        let before = (documentBeforeInput ?? "").lowercased()
        if before.hasSuffix(englishComposing.lowercased()) {
            return false
        }
        return secondsSinceLastKeystroke >= 0.65
    }

    /// 计算英文点选候选词替换前缀时的安全退格次数：
    /// 必须确认宿主光标前文本确实以待替换前缀结尾，否则返回 0，杜绝发送清空后误删其他字符。
    public static func safeEnglishReplacementDeleteLength(
        expectedPrefix: String,
        documentBeforeInput: String?
    ) -> Int {
        guard !expectedPrefix.isEmpty else { return 0 }
        guard let before = documentBeforeInput, !before.isEmpty else { return 0 }
        if before.lowercased().hasSuffix(expectedPrefix.lowercased()) {
            return expectedPrefix.count
        }
        return 0
    }

    /// 判断 `textDidChange(_:)` 回调时是否应当刷新闲置候选联想，避免刚打完/刚发送瞬间闪烁或干扰状态。
    public static func shouldRefreshIdleSuggestionsOnTextDidChange(
        hasRawComposing: Bool,
        hasEnglishComposing: Bool,
        hostFieldChanged: Bool,
        secondsSinceLastInternalEdit: TimeInterval,
        secondsSinceLastKeystroke: TimeInterval,
        secondsSinceLastReturn: TimeInterval
    ) -> Bool {
        guard !hasRawComposing && !hasEnglishComposing else { return false }
        if hostFieldChanged { return true }
        return secondsSinceLastInternalEdit >= internalEditEchoWindow
            && secondsSinceLastKeystroke >= 0.50
            && secondsSinceLastReturn >= 0.80
    }

    /// 宿主输入框是否应当自动切到英文键盘（Safari/浏览器搜索框 `.webSearch` 保留中文输入，仅邮箱/网址/ASCII/密码框自动切英文）。
    public enum HostKeyboardTrait: Equatable {
        case standard
        case url
        case email
        case asciiCapable
        case webSearch
        case numeric
    }

    /// 宿主自动大写策略抽象（纯 Swift，零 UIKit 依赖，供单测直接验证）。
    public enum HostAutoCapPolicy: Equatable {
        case none
        case words
        case sentences
        case allCharacters
    }

    public static func shouldAutoSwitchToEnglish(trait: HostKeyboardTrait, isSecureField: Bool) -> Bool {
        if isSecureField { return true }
        switch trait {
        case .email, .url, .asciiCapable:
            return true
        case .standard, .webSearch, .numeric:
            return false
        }
    }

    /// 依据宿主 `autocapitalizationType`、输入框类型与密码状态计算当前英文句首是否应激活 Shift，
    /// 杜绝网址栏、邮箱框、搜索框与密码框被误切为大写字母。
    public static func shouldAutoCapitalizeEnglish(
        beforeCursor: String,
        settingEnabled: Bool,
        isSecureField: Bool,
        trait: HostKeyboardTrait,
        policy: HostAutoCapPolicy
    ) -> Bool {
        guard settingEnabled, !isSecureField else { return false }
        switch trait {
        case .url, .email, .asciiCapable, .webSearch, .numeric:
            return false
        case .standard:
            break
        }
        switch policy {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            if beforeCursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            return beforeCursor.last?.isWhitespace == true || beforeCursor.last?.isNewline == true
        case .sentences:
            let trimmed = beforeCursor.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty
                || beforeCursor.hasSuffix(". ")
                || beforeCursor.hasSuffix("! ")
                || beforeCursor.hasSuffix("? ")
                || beforeCursor.hasSuffix("\n")
        }
    }

    /// 判断本次键盘刷新是否应主动读取 `UIPasteboard.general.string` 以在顶栏直接预览正文与验证码。
    /// 同一 `changeCount` 最多尝试读取一次，避免用户在 iOS「允许粘贴」弹窗点拒绝后反复弹出打扰。
    static func shouldProactivelyReadClipboardPreview(
        changeCount: Int,
        lastAttemptedChangeCount: Int,
        hasFullAccess: Bool,
        isIncognito: Bool,
        isSecureField: Bool,
        autoReadPreviewEnabled: Bool
    ) -> Bool {
        guard hasFullAccess,
              !isIncognito,
              !isSecureField,
              autoReadPreviewEnabled,
              changeCount >= 0 else {
            return false
        }
        return changeCount != lastAttemptedChangeCount
    }
}
