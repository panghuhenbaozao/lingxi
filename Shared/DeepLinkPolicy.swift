import Foundation

/// P0-5：外部 `lingxi://` 深链的纯解析与确认策略。
///
/// 只做无副作用的参数校验和确认文案生成，不依赖 UIKit/SwiftUI，
/// 供 App 的 `onOpenURL`、`AppState` 与 `ScreenshotVisionView` 共用。
/// 任何会录音、读取剪贴板/发送图片、删除照片或预热麦克风的外部请求，
/// 都必须先经过应用内显式确认。
enum DeepLinkPolicy {
    /// 深链可表达的受支持动作。
    enum Action: Equatable {
        case voiceTranslate(mode: VoiceTranslateMode?, autoStartRequested: Bool)
        case screenshotAI(autoAnalyzeRequested: Bool, deleteAssetID: String?)
        case voiceWarmup
    }

    /// 需要用户确认时展示的文案。
    struct Confirmation: Equatable {
        let title: String
        let message: String
        let confirmButtonTitle: String
    }

    static let scheme = "lingxi"
    static let voiceTranslateHost = "voice-translate"
    static let screenshotAIHost = "screenshot-ai"
    static let voiceWarmupHost = "voice-warmup"

    static let supportedHosts: Set<String> = [
        voiceTranslateHost,
        screenshotAIHost,
        voiceWarmupHost,
    ]

    private static let voiceTranslateAllowedKeys: Set<String> = ["mode", "autostart"]
    private static let screenshotAIAllowedKeys: Set<String> = ["auto", "deleteId"]

    /// 外部 host 是否属于深链策略管辖范围（不区分大小写）。
    static func isSupportedHost(_ host: String?) -> Bool {
        guard let host else { return false }
        return supportedHosts.contains(host.lowercased())
    }

    /// 解析并严格校验深链。任何不合规情况都返回 nil，调用方不得执行任何副作用。
    ///
    /// 校验规则：
    /// - scheme 必须是 `lingxi`（不区分大小写），不得带 user/password/port/fragment；
    /// - path 必须为空或仅为 `/`；
    /// - 查询项不得重复、不得出现未知 key、不得有空值（`key` 或 `key=` 均视为无效）；
    /// - `voice-translate`：`mode` 必须是真实存在的 `VoiceTranslateMode.rawValue`，`autostart` 只能是 `1`/`0`；
    /// - `screenshot-ai`：`auto` 只能是 `1`/`0`，`deleteId` 必须是合法的相册资源标识，且 `auto=1` 与 `deleteId` 不得同时出现；
    /// - `voice-warmup`：不允许携带任何查询项。
    static func parse(_ url: URL) -> Action? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard components.scheme?.lowercased() == scheme else { return nil }
        guard components.user == nil, components.password == nil, components.port == nil else { return nil }
        guard components.fragment == nil else { return nil }
        guard let rawHost = components.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased()
        guard supportedHosts.contains(host) else { return nil }
        let path = components.path
        guard path.isEmpty || path == "/" else { return nil }

        // 原始 query 非空但无法解析出查询项（例如只有 `?&` 之类的垃圾）时同样拒绝
        let rawQuery = components.query ?? ""
        let items = components.queryItems ?? []

        // 先对全部 host 统一校验查询项：不得有空 key、空值、重复 key
        var values: [String: String] = [:]
        for item in items {
            let name = item.name
            guard !name.isEmpty else { return nil }
            // `?key` 与 `?key=` 的 value 均为空，统一拒绝
            guard let value = item.value, !value.isEmpty else { return nil }
            // 重复 key 一律拒绝，避免“先到先得/后到覆盖”的解析歧义
            guard values[name] == nil else { return nil }
            values[name] = value
        }

        if host == voiceWarmupHost {
            // voice-warmup 不允许携带任何查询项（包括 `?&` 这类解析不出有效项的残留 query）
            guard rawQuery.isEmpty, items.isEmpty else { return nil }
            return .voiceWarmup
        }

        switch host {
        case voiceTranslateHost:
            guard values.keys.allSatisfy({ voiceTranslateAllowedKeys.contains($0) }) else { return nil }
            var mode: VoiceTranslateMode? = nil
            if let rawMode = values["mode"] {
                guard let parsedMode = VoiceTranslateMode(rawValue: rawMode) else { return nil }
                mode = parsedMode
            }
            var autoStart = false
            if let rawAutoStart = values["autostart"] {
                switch rawAutoStart {
                case "1": autoStart = true
                case "0": autoStart = false
                default: return nil
                }
            }
            return .voiceTranslate(mode: mode, autoStartRequested: autoStart)

        case screenshotAIHost:
            guard values.keys.allSatisfy({ screenshotAIAllowedKeys.contains($0) }) else { return nil }
            var autoAnalyze = false
            if let rawAuto = values["auto"] {
                switch rawAuto {
                case "1": autoAnalyze = true
                case "0": autoAnalyze = false
                default: return nil
                }
            }
            var deleteAssetID: String? = nil
            if let rawDeleteID = values["deleteId"] {
                guard isValidScreenshotAssetID(rawDeleteID) else { return nil }
                deleteAssetID = rawDeleteID
            }
            // 自动识图（读取并发送最新截屏）与删除指定截屏不能出自同一条外部链接
            if autoAnalyze && deleteAssetID != nil { return nil }
            return .screenshotAI(autoAnalyzeRequested: autoAnalyze, deleteAssetID: deleteAssetID)

        default:
            return nil
        }
    }

    /// 校验 PHAsset.localIdentifier 形态的截屏标识：
    /// 1...160 个字符，仅允许 `A-Za-z0-9 _ - /`，不得包含 `..`、空白或控制字符。
    static func isValidScreenshotAssetID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 160 else { return false }
        guard !id.contains("..") else { return false }
        for scalar in id.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isDigit = v >= 48 && v <= 57
            let isAllowedPunctuation = v == 95 || v == 45 || v == 47 // _ - /
            guard isLetter || isDigit || isAllowedPunctuation else { return false }
        }
        return true
    }

    /// 判断动作是否需要应用内确认；安全动作（仅打开页面、不带自动副作用）返回 nil。
    /// 需要确认时，文案会说明触发来源、将执行的动作，涉及 AI 时点名服务商并说明内容会发送给它。
    static func confirmation(for action: Action, providerLabel: String) -> Confirmation? {
        let trimmedProvider = providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerText = trimmedProvider.isEmpty ? "当前配置的 AI 服务" : trimmedProvider

        switch action {
        case .voiceTranslate(let mode, let autoStart):
            guard autoStart else { return nil }
            let modeText = mode.map { "「\($0.shortTitle)」" } ?? "当前默认"
            return Confirmation(
                title: "外部链接请求自动开始语音转换",
                message: "这是由外部链接 lingxi://voice-translate 发起的请求，不是你在灵犀里点的按钮。确认后将打开实时语音转换，以\(modeText)模式立即开始录音识别，并把识别出的文字发送给 \(providerText) 进行翻译或整理；识别出的文字内容会发送到该服务商。点「取消」不会打开麦克风，也不会发送任何内容。",
                confirmButtonTitle: "允许并开始语音转换"
            )

        case .screenshotAI(let autoAnalyze, let deleteAssetID):
            switch (autoAnalyze, deleteAssetID) {
            case (false, nil):
                return nil
            case (true, nil):
                return Confirmation(
                    title: "外部链接请求自动识图并发送",
                    message: "这是由外部链接 lingxi://screenshot-ai 发起的请求，不是你在灵犀里点的按钮。确认后将打开截屏识图，读取剪贴板或相册里的最新截屏，并立即把图片发送给 \(providerText) 进行 AI 识别；截屏内容会离开本机发送到该服务商。点「取消」不会读取剪贴板或相册，也不会发送任何图片。",
                    confirmButtonTitle: "允许并开始识图"
                )
            case (false, let id?):
                return Confirmation(
                    title: "外部链接请求删除相册截屏",
                    message: "这是由外部链接 lingxi://screenshot-ai 发起的请求，不是你在灵犀里点的按钮。确认后将打开截屏识图，并请求删除相册中的一张截屏（标识：\(id)）。确认后会触发系统照片删除确认，是否真正删除仍由你在系统弹窗中决定。点「取消」不会删除任何照片。",
                    confirmButtonTitle: "继续删除截屏"
                )
            case (true, let id?):
                return Confirmation(
                    title: "外部链接请求自动识图并删除相册截屏",
                    message: "这是由外部链接 lingxi://screenshot-ai 发起的请求，不是你在灵犀里点的按钮。确认后将打开截屏识图，读取剪贴板或相册里的最新截屏并立即发送给 \(providerText) 进行 AI 识别；截屏内容会离开本机发送到该服务商。同时会请求删除相册中的一张截屏（标识：\(id)），并触发系统照片删除确认，是否真正删除仍由你在系统弹窗中决定。点「取消」不会读取或发送图片，也不会删除任何照片。",
                    confirmButtonTitle: "允许并继续"
                )
            }

        case .voiceWarmup:
            return Confirmation(
                title: "外部链接请求预热语音引擎",
                message: "这是由外部链接 lingxi://voice-warmup 发起的请求，不是你在灵犀里点的按钮。确认后将激活灵犀的后台语音引擎并预热麦克风，以便键盘内的语音输入更快开始，期间可能触发麦克风和语音识别权限请求。点「取消」不会激活麦克风或后台语音引擎。",
                confirmButtonTitle: "允许并预热语音引擎"
            )
        }
    }
}
