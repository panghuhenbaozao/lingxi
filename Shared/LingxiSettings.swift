import Foundation

/// Toolbar button stable identity for layout persistence.
/// 已移除低频『表情』与『光标移动』按钮，保持键盘顶栏极简专注。
enum ToolbarButtonID: String, Codable, CaseIterable, Identifiable {
    case ai
    case translate
    case screenshot
    case voice
    case symbols
    case clipboard
    case layout
    case editPad
    case settings
    case undo
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .ai: return "灵犀 AI"
        case .translate: return "实时翻译"
        case .screenshot: return "截屏识图"
        case .voice: return "语音互译"
        case .symbols: return "表情符号"
        case .clipboard: return "剪贴板"
        case .layout: return "九键/26键切换"
        case .editPad: return "专业编辑台"
        case .settings: return "快捷设置"
        case .undo: return "撤销删除"
        }
    }
    var symbolName: String {
        switch self {
        case .ai: return "sparkles"
        case .translate: return "character.bubble"
        case .screenshot: return "camera.viewfinder"
        case .voice: return "mic.fill"
        case .symbols: return "face.smiling"
        case .clipboard: return "doc.on.clipboard"
        case .layout: return "rectangle.grid.3x2"
        case .editPad: return "cursorarrow.and.square.on.square.dashed"
        case .settings: return "slider.horizontal.3"
        case .undo: return "arrow.uturn.backward"
        }
    }
    /// 是否属于左侧主功能胶囊区（AI / 译 / 截屏 / 语音），其余归于右侧工具区
    var isPrimaryLeftAction: Bool {
        self == .ai || self == .translate || self == .screenshot || self == .voice
    }
}

/// Layout config for a single toolbar button (visibility + order).
struct ToolbarItemConfig: Codable, Equatable, Identifiable {
    var buttonID: ToolbarButtonID
    var isVisible: Bool
    var order: Int
    var id: String { buttonID.rawValue }
    init(buttonID: ToolbarButtonID, isVisible: Bool = true, order: Int) {
        self.buttonID = buttonID
        self.isVisible = isVisible
        self.order = order
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bid = try c.decodeIfPresent(ToolbarButtonID.self, forKey: .buttonID) ?? .settings
        buttonID = bid
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? (ToolbarButtonID.allCases.firstIndex(of: bid) ?? 0)
    }
}

/// 兼容旧版 JSON 中已废弃按钮（如 emoji / edit）的宽松解码器
private struct LegacyToolbarItemReader: Decodable {
    let buttonID: String?
    let isVisible: Bool?
    let order: Int?
}

/// 极简默认布局：左侧 [灵犀 AI][译] + 右侧 [剪贴板][快捷设置][撤销事件位]，
/// 『九键/26键切换』默认隐藏，可在 App『键盘工具栏』设置页随时开启。
let defaultToolbarLayout: [ToolbarItemConfig] = ToolbarButtonID.allCases.enumerated().map { idx, bid in
    let visibleByDefault: Set<ToolbarButtonID> = [.ai, .translate, .clipboard, .settings, .undo]
    return ToolbarItemConfig(buttonID: bid, isVisible: visibleByDefault.contains(bid), order: idx)
}

/// 键盘排布模式。
enum KeyboardLayoutMode: String, Codable, CaseIterable, Identifiable {
    case qwerty26
    case t9Nine

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qwerty26: return "26键"
        case .t9Nine: return "九宫格"
        }
    }
}

/// 输入方案（完整覆盖全拼 + 7 种主流双拼 + 五笔 86，对齐 WowType）。
enum InputScheme: String, Codable, CaseIterable, Identifiable {
    case quanpin
    case xiaohe
    case ziranma
    case microsoft
    case sogou
    case abc
    case ziguang
    case pinyinjiajia
    case wubi86

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .quanpin: return "全拼"
        case .xiaohe: return "小鹤双拼"
        case .ziranma: return "自然码双拼"
        case .microsoft: return "微软双拼"
        case .sogou: return "搜狗双拼"
        case .abc: return "智能ABC双拼"
        case .ziguang: return "紫光双拼"
        case .pinyinjiajia: return "拼音加加双拼"
        case .wubi86: return "五笔86"
        }
    }

    var shortBadge: String {
        switch self {
        case .quanpin: return "全拼"
        case .xiaohe: return "小鹤"
        case .ziranma: return "自然"
        case .microsoft: return "微软"
        case .sogou: return "搜狗"
        case .abc: return "ABC"
        case .ziguang: return "紫光"
        case .pinyinjiajia: return "加加"
        case .wubi86: return "五笔"
        }
    }

    var isDoublePinyin: Bool {
        switch self {
        case .xiaohe, .ziranma, .microsoft, .sogou, .abc, .ziguang, .pinyinjiajia:
            return true
        case .quanpin, .wubi86:
            return false
        }
    }

    var isWubi: Bool { self == .wubi86 }

    /// 微软/搜狗/紫光双拼用分号键 `;` 表示韵母 `ing`。
    var usesSemicolonFinal: Bool {
        self == .microsoft || self == .sogou || self == .ziguang
    }
}

/// 标点样式：按语境自动、中文全角或英文半角；明确选择的符号原样输入。
enum PunctuationStyle: String, Codable, CaseIterable, Identifiable {
    case automatic
    case fullwidth
    case halfwidth

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: return "按语境自动"
        case .fullwidth: return "中文全角"
        case .halfwidth: return "英文半角"
        }
    }

    var shortBadge: String {
        switch self {
        case .automatic: return "自动"
        case .fullwidth: return "全角"
        case .halfwidth: return "半角"
        }
    }
}

/// 键盘高度预设。
enum KeyboardHeightPreset: String, Codable, CaseIterable, Identifiable {
    case compact
    case standard
    case comfortable

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .comfortable: return "舒适"
        }
    }

    /// 键盘按键区基准高度（不含顶部候选/工具栏）。
    var bodyHeight: Double {
        switch self {
        case .compact: return 198
        case .standard: return 218
        case .comfortable: return 240
        }
    }
}

/// 单手模式。
enum HandednessMode: String, Codable, CaseIterable, Identifiable {
    case full
    case left
    case right

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .full: return "全宽"
        case .left: return "左手"
        case .right: return "右手"
        }
    }
}

/// 震动反馈强度。
enum HapticStrength: String, Codable, CaseIterable, Identifiable {
    case off
    case light
    case medium
    case strong

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "关闭"
        case .light: return "轻微"
        case .medium: return "适中"
        case .strong: return "清脆"
        }
    }
}

/// 模糊音设置（16 组全覆盖，对齐主流双拼/全拼/WowType）。
struct FuzzyPinyinOptions: Codable, Equatable {
    // 声母模糊（平翘舌 / 鼻边音 / 唇齿音 / h-w）
    var zhZ: Bool = false
    var chC: Bool = false
    var shS: Bool = false
    var nl: Bool = false
    var rl: Bool = false
    var fh: Bool = false
    var huangWang: Bool = false

    // 韵母模糊（前后鼻音 / 复韵母）
    var anAng: Bool = false
    var enEng: Bool = false
    var inIng: Bool = false
    var ianIang: Bool = false
    var uanUang: Bool = false
    var unOng: Bool = false
    var anAi: Bool = false
    var unIong: Bool = false
    var engOng: Bool = false

    var isAnyEnabled: Bool {
        enabledCount > 0
    }

    var enabledCount: Int {
        [zhZ, chC, shS, nl, rl, fh, huangWang,
         anAng, enEng, inIng, ianIang, uanUang,
         unOng, anAi, unIong, engOng].filter { $0 }.count
    }
}

/// 全局设置模型，持久化在 App Group 共享目录中（所有新增字段向后兼容旧版 JSON）。
struct LingxiSettings: Codable, Equatable {
    var layoutMode: KeyboardLayoutMode = .qwerty26
    var inputScheme: InputScheme = .quanpin
    var fuzzy: FuzzyPinyinOptions = FuzzyPinyinOptions()
    var heightPreset: KeyboardHeightPreset = .standard
    var keyboardHeightOffset: Double = 0
    var keySpacingScale: Double = 1
    var aiAutopilotPausedKeys: [String] = []
    var keyboardBodyHeight: Double {
        heightPreset.bodyHeight + (elderCareModeEnabled ? 0 : min(24, max(-12, keyboardHeightOffset)))
    }
    var handedness: HandednessMode = .full
    var hapticStrength: HapticStrength = .light
    var keySoundEnabled: Bool = true
    var keyPopupEnabled: Bool = true
    var showSecondaryHints: Bool = true
    var showDownwardHints: Bool = true
    var swipeUpForHint: Bool = true
    var swipeDownForPunctuation: Bool = true
    var inlineComposingEnabled: Bool = false
    var spacebarTrackpadEnabled: Bool = true
    var autoPairPunctuation: Bool = true
    var punctuationStyle: PunctuationStyle = .automatic
    var smartQuotePairing: Bool = true
    var panguSpaceLetters: Bool = false
    var panguSpaceDigits: Bool = false
    var traditionalChineseEnabled: Bool = false
    var traditionalVariant: TraditionalChineseVariant = .taiwanPhrase
    var typoCorrectionEnabled: Bool = true
    var fuzzyFallbackEnabled: Bool = true
    var glideTypingEnabled: Bool = true
    var showNumberRow: Bool = false
    var dynamicKeyHitBoxEnabled: Bool = true
    var emojiSuggestionEnabled: Bool = true
    var smartEnglishCandidate: Bool = true
    /// 英文按空格时把明显拼错的词自动改成词典正确拼写（有可撤销候选时先提示确认）；默认关闭，避免改动专有名词/缩写。
    var englishAutoCorrectOnSpace: Bool = false
    var userLearningEnabled: Bool = true
    var autoLearnThreshold: Int = 1
    var bigramPredictionEnabled: Bool = true
    var wubiAutoCommitUnique4: Bool = true
    var wubiShowCodeHints: Bool = true
    var clipboardBannerEnabled: Bool = true
    var autoReadClipboardPreview: Bool = true
    var smartOTPExtraction: Bool = true
    var autoCapitalizeEnglish: Bool = true
    var doubleSpacePeriod: Bool = true
    var typingStatsEnabled: Bool = true
    var typingStatsDefaultMigratedV52: Bool = true
    /// App 清除统计的时刻，随配置交接带给键盘，键盘也删掉这之前的数据
    var typingStatsClearedBefore: Date? = nil
    /// App 清除 AI 用量的时刻，作用同上
    var aiUsageClearedBefore: Date? = nil
    var translateTargetLang: String = "英文"
    var translateFormalTone: Bool = false
    var stylishFontID: String = StylishFontStyle.normal.rawValue
    var toolbarLayout: [ToolbarItemConfig] = defaultToolbarLayout
    var showComposingStrip: Bool = true
    var candidateBarHeight: Double = 50
    var candidateFontSize: Double = 16.5
    var selectionMagicEnabled: Bool = true
    var autoFuzzyPromptEnabled: Bool = true
    var geoLocationBoostEnabled: Bool = true
    /// 是否把城市/区县、附近地标词与当前时段附加到 AI 请求（默认关闭，首次开启需用户明确确认）
    var aiGeoContextEnabled: Bool = false
    /// P0-5 一次性迁移标记：旧版默认开启 aiGeoContextEnabled，升级后首次解码强制关闭；新安装直接视为已迁移
    var aiGeoContextDefaultOffMigrated: Bool = true
    var autoDeleteUploadedScreenshot: Bool = true
    /// 截屏后默认仅在顶栏弹出不打扰胶囊提示（绝不强抢键盘或私自弹删图框），用户可手动开启全自动识屏
    var autoAnalyzeNewScreenshot: Bool = false
    var customSwipeUpMap: [String: String] = [:]
    var customSwipeDownMap: [String: String] = [:]
    var activeLayoutPackID: String = "standard"
    /// 隐身无痕模式（对标 HeliBoard / FlorisBoard）：开启后暂停词库自学习、剪贴板记录、打字统计与 AI 历史留痕
    var incognitoModeEnabled: Bool = false
    /// 草稿防丢黑匣子（纯本机 24 小时滚动缓存 ≥18 字长输入，密码框/无痕模式自动跳过，永不上云）
    var draftRecoveryEnabled: Bool = true
    /// 短信验证码 15 分钟自动阅后即焚（仅清理未置顶验证码，保持剪贴板清爽）
    var autoExpireOTPEnabled: Bool = true
    /// 长辈 / 夜间护眼大字关怀一键模式
    var elderCareModeEnabled: Bool = false
    /// 选词轻声语音播报（帮长辈确认选字不错别字）
    var speakSelectedCandidateEnabled: Bool = false
    /// 开启长辈关怀模式前的外观快照，关闭时一键无损还原
    var elderCareSnapshot: ElderCareSnapshot? = nil
    /// 新用户默认只给建议，不在后台悄悄改动手感；已保存的托管选择保持不变。
    var aiAutopilotMode: AIAutopilotMode = .suggest

    struct ElderCareSnapshot: Codable, Equatable {
        let heightPreset: KeyboardHeightPreset
        let candidateBarHeight: Double
        let candidateFontSize: Double
        let hapticStrength: HapticStrength
    }

    /// 切换「长辈 / 护眼大字关怀模式」，自动备份与无损还原用户的原始尺寸偏好
    mutating func setElderCareMode(_ enabled: Bool) {
        guard enabled != elderCareModeEnabled else { return }
        if enabled {
            elderCareSnapshot = ElderCareSnapshot(
                heightPreset: heightPreset,
                candidateBarHeight: candidateBarHeight,
                candidateFontSize: candidateFontSize,
                hapticStrength: hapticStrength
            )
            heightPreset = .comfortable
            candidateBarHeight = 60
            candidateFontSize = 22
            hapticStrength = .strong
            elderCareModeEnabled = true
        } else {
            if let snap = elderCareSnapshot {
                heightPreset = snap.heightPreset
                candidateBarHeight = snap.candidateBarHeight
                candidateFontSize = snap.candidateFontSize
                hapticStrength = snap.hapticStrength
            } else {
                heightPreset = .standard
                candidateBarHeight = 50
                candidateFontSize = 16.5
                hapticStrength = .medium
            }
            elderCareSnapshot = nil
            elderCareModeEnabled = false
        }
    }

    /// Ensure every known toolbar button appears exactly once, preserving saved order.
    static func normalizedToolbarLayout(_ layout: [ToolbarItemConfig]) -> [ToolbarItemConfig] {
        var seen = Set<ToolbarButtonID>()
        var result: [ToolbarItemConfig] = []
        for item in layout.sorted(by: { $0.order < $1.order }) where !seen.contains(item.buttonID) {
            seen.insert(item.buttonID)
            result.append(item)
        }
        for bid in ToolbarButtonID.allCases where !seen.contains(bid) {
            let visible = defaultToolbarLayout.first(where: { $0.buttonID == bid })?.isVisible ?? false
            result.append(ToolbarItemConfig(buttonID: bid, isVisible: visible, order: result.count))
        }
        return result.enumerated().map { idx, item in
            var copy = item
            copy.order = idx
            return copy
        }
    }

    private enum CodingKeys: String, CodingKey {
        case layoutMode, inputScheme, fuzzy, heightPreset, handedness, hapticStrength
        case keyboardHeightOffset, keySpacingScale, aiAutopilotPausedKeys
        case keySoundEnabled, keyPopupEnabled, showSecondaryHints, showDownwardHints
        case swipeUpForHint, swipeDownForPunctuation, inlineComposingEnabled
        case spacebarTrackpadEnabled, autoPairPunctuation, punctuationStyle, smartQuotePairing
        case panguSpaceLetters, panguSpaceDigits, traditionalChineseEnabled, traditionalVariant
        case typoCorrectionEnabled, fuzzyFallbackEnabled, glideTypingEnabled
        case showNumberRow, dynamicKeyHitBoxEnabled
        case emojiSuggestionEnabled, smartEnglishCandidate, englishAutoCorrectOnSpace
        case userLearningEnabled, autoLearnThreshold, bigramPredictionEnabled
        case wubiAutoCommitUnique4, wubiShowCodeHints
        case clipboardBannerEnabled, autoReadClipboardPreview, smartOTPExtraction
        case autoCapitalizeEnglish, doubleSpacePeriod, typingStatsEnabled, typingStatsDefaultMigratedV52
        case typingStatsClearedBefore, aiUsageClearedBefore
        case translateTargetLang, translateFormalTone, stylishFontID
        case toolbarLayout, showComposingStrip, candidateBarHeight, candidateFontSize
        case selectionMagicEnabled, autoFuzzyPromptEnabled, geoLocationBoostEnabled, aiGeoContextEnabled, aiGeoContextDefaultOffMigrated, autoDeleteUploadedScreenshot, autoAnalyzeNewScreenshot, customSwipeUpMap, customSwipeDownMap, activeLayoutPackID, incognitoModeEnabled
        case draftRecoveryEnabled, autoExpireOTPEnabled, elderCareModeEnabled, speakSelectedCandidateEnabled, elderCareSnapshot
        case aiAutopilotMode
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LingxiSettings()
        layoutMode = try c.decodeIfPresent(KeyboardLayoutMode.self, forKey: .layoutMode) ?? d.layoutMode
        inputScheme = try c.decodeIfPresent(InputScheme.self, forKey: .inputScheme) ?? d.inputScheme
        fuzzy = try c.decodeIfPresent(FuzzyPinyinOptions.self, forKey: .fuzzy) ?? d.fuzzy
        heightPreset = try c.decodeIfPresent(KeyboardHeightPreset.self, forKey: .heightPreset) ?? d.heightPreset
        keyboardHeightOffset = min(24, max(-12, try c.decodeIfPresent(Double.self, forKey: .keyboardHeightOffset) ?? 0))
        keySpacingScale = min(1.25, max(0.75, try c.decodeIfPresent(Double.self, forKey: .keySpacingScale) ?? 1))
        aiAutopilotPausedKeys = try c.decodeIfPresent([String].self, forKey: .aiAutopilotPausedKeys) ?? []
        handedness = try c.decodeIfPresent(HandednessMode.self, forKey: .handedness) ?? d.handedness
        hapticStrength = try c.decodeIfPresent(HapticStrength.self, forKey: .hapticStrength) ?? d.hapticStrength
        keySoundEnabled = try c.decodeIfPresent(Bool.self, forKey: .keySoundEnabled) ?? d.keySoundEnabled
        keyPopupEnabled = try c.decodeIfPresent(Bool.self, forKey: .keyPopupEnabled) ?? d.keyPopupEnabled
        showSecondaryHints = try c.decodeIfPresent(Bool.self, forKey: .showSecondaryHints) ?? d.showSecondaryHints
        showDownwardHints = try c.decodeIfPresent(Bool.self, forKey: .showDownwardHints) ?? d.showDownwardHints
        swipeUpForHint = try c.decodeIfPresent(Bool.self, forKey: .swipeUpForHint) ?? d.swipeUpForHint
        swipeDownForPunctuation = try c.decodeIfPresent(Bool.self, forKey: .swipeDownForPunctuation) ?? d.swipeDownForPunctuation
        inlineComposingEnabled = try c.decodeIfPresent(Bool.self, forKey: .inlineComposingEnabled) ?? d.inlineComposingEnabled
        spacebarTrackpadEnabled = try c.decodeIfPresent(Bool.self, forKey: .spacebarTrackpadEnabled) ?? d.spacebarTrackpadEnabled
        autoPairPunctuation = try c.decodeIfPresent(Bool.self, forKey: .autoPairPunctuation) ?? d.autoPairPunctuation
        punctuationStyle = try c.decodeIfPresent(PunctuationStyle.self, forKey: .punctuationStyle) ?? d.punctuationStyle
        smartQuotePairing = try c.decodeIfPresent(Bool.self, forKey: .smartQuotePairing) ?? d.smartQuotePairing
        panguSpaceLetters = try c.decodeIfPresent(Bool.self, forKey: .panguSpaceLetters) ?? d.panguSpaceLetters
        panguSpaceDigits = try c.decodeIfPresent(Bool.self, forKey: .panguSpaceDigits) ?? d.panguSpaceDigits
        traditionalChineseEnabled = try c.decodeIfPresent(Bool.self, forKey: .traditionalChineseEnabled) ?? d.traditionalChineseEnabled
        traditionalVariant = try c.decodeIfPresent(TraditionalChineseVariant.self, forKey: .traditionalVariant) ?? d.traditionalVariant
        typoCorrectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .typoCorrectionEnabled) ?? d.typoCorrectionEnabled
        fuzzyFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .fuzzyFallbackEnabled) ?? d.fuzzyFallbackEnabled
        glideTypingEnabled = try c.decodeIfPresent(Bool.self, forKey: .glideTypingEnabled) ?? d.glideTypingEnabled
        showNumberRow = try c.decodeIfPresent(Bool.self, forKey: .showNumberRow) ?? d.showNumberRow
        dynamicKeyHitBoxEnabled = try c.decodeIfPresent(Bool.self, forKey: .dynamicKeyHitBoxEnabled) ?? d.dynamicKeyHitBoxEnabled
        emojiSuggestionEnabled = try c.decodeIfPresent(Bool.self, forKey: .emojiSuggestionEnabled) ?? d.emojiSuggestionEnabled
        smartEnglishCandidate = try c.decodeIfPresent(Bool.self, forKey: .smartEnglishCandidate) ?? d.smartEnglishCandidate
        englishAutoCorrectOnSpace = try c.decodeIfPresent(Bool.self, forKey: .englishAutoCorrectOnSpace) ?? d.englishAutoCorrectOnSpace
        userLearningEnabled = try c.decodeIfPresent(Bool.self, forKey: .userLearningEnabled) ?? d.userLearningEnabled
        let rawThreshold = try c.decodeIfPresent(Int.self, forKey: .autoLearnThreshold) ?? d.autoLearnThreshold
        autoLearnThreshold = min(5, max(1, rawThreshold))
        bigramPredictionEnabled = try c.decodeIfPresent(Bool.self, forKey: .bigramPredictionEnabled) ?? d.bigramPredictionEnabled
        wubiAutoCommitUnique4 = try c.decodeIfPresent(Bool.self, forKey: .wubiAutoCommitUnique4) ?? d.wubiAutoCommitUnique4
        wubiShowCodeHints = try c.decodeIfPresent(Bool.self, forKey: .wubiShowCodeHints) ?? d.wubiShowCodeHints
        clipboardBannerEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardBannerEnabled) ?? d.clipboardBannerEnabled
        autoReadClipboardPreview = try c.decodeIfPresent(Bool.self, forKey: .autoReadClipboardPreview) ?? d.autoReadClipboardPreview
        smartOTPExtraction = try c.decodeIfPresent(Bool.self, forKey: .smartOTPExtraction) ?? d.smartOTPExtraction
        autoCapitalizeEnglish = try c.decodeIfPresent(Bool.self, forKey: .autoCapitalizeEnglish) ?? d.autoCapitalizeEnglish
        doubleSpacePeriod = try c.decodeIfPresent(Bool.self, forKey: .doubleSpacePeriod) ?? d.doubleSpacePeriod
        let migratedStats = try c.decodeIfPresent(Bool.self, forKey: .typingStatsDefaultMigratedV52) ?? false
        if migratedStats {
            typingStatsEnabled = try c.decodeIfPresent(Bool.self, forKey: .typingStatsEnabled) ?? true
        } else {
            // v5.2 一次性迁移：旧版默认关闭导致首页字数始终为 0，升级后默认开启，用户仍可在统计页随时关闭
            typingStatsEnabled = true
        }
        typingStatsDefaultMigratedV52 = true
        typingStatsClearedBefore = try c.decodeIfPresent(Date.self, forKey: .typingStatsClearedBefore)
        aiUsageClearedBefore = try c.decodeIfPresent(Date.self, forKey: .aiUsageClearedBefore)
        translateTargetLang = try c.decodeIfPresent(String.self, forKey: .translateTargetLang) ?? d.translateTargetLang
        translateFormalTone = try c.decodeIfPresent(Bool.self, forKey: .translateFormalTone) ?? d.translateFormalTone
        stylishFontID = try c.decodeIfPresent(String.self, forKey: .stylishFontID) ?? d.stylishFontID
        if let legacyReaders = try c.decodeIfPresent([LegacyToolbarItemReader].self, forKey: .toolbarLayout) {
            let parsed: [ToolbarItemConfig] = legacyReaders.enumerated().compactMap { idx, r in
                guard let idStr = r.buttonID, let bid = ToolbarButtonID(rawValue: idStr) else { return nil }
                return ToolbarItemConfig(buttonID: bid, isVisible: r.isVisible ?? true, order: r.order ?? idx)
            }
            toolbarLayout = LingxiSettings.normalizedToolbarLayout(parsed)
        } else {
            toolbarLayout = LingxiSettings.normalizedToolbarLayout(d.toolbarLayout)
        }
        showComposingStrip = try c.decodeIfPresent(Bool.self, forKey: .showComposingStrip) ?? d.showComposingStrip
        let rawBarH = try c.decodeIfPresent(Double.self, forKey: .candidateBarHeight) ?? d.candidateBarHeight
        candidateBarHeight = min(64, max(44, rawBarH))
        let rawFont = try c.decodeIfPresent(Double.self, forKey: .candidateFontSize) ?? d.candidateFontSize
        candidateFontSize = min(22, max(14, rawFont))
        selectionMagicEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectionMagicEnabled) ?? d.selectionMagicEnabled
        autoFuzzyPromptEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoFuzzyPromptEnabled) ?? d.autoFuzzyPromptEnabled
        geoLocationBoostEnabled = try c.decodeIfPresent(Bool.self, forKey: .geoLocationBoostEnabled) ?? d.geoLocationBoostEnabled
        // P0-5 一次性迁移：旧版默认开启 AI 位置上下文，但界面宣称「只存本机不上传」。
        // 缺少迁移标记（或标记为 false）的旧配置一律强制关闭并打上标记；标记为 true 后按用户后续显式选择正常读写。
        let geoDefaultOffMigrated = try c.decodeIfPresent(Bool.self, forKey: .aiGeoContextDefaultOffMigrated) ?? false
        if geoDefaultOffMigrated {
            aiGeoContextEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiGeoContextEnabled) ?? d.aiGeoContextEnabled
        } else {
            aiGeoContextEnabled = false
        }
        aiGeoContextDefaultOffMigrated = true
        autoDeleteUploadedScreenshot = try c.decodeIfPresent(Bool.self, forKey: .autoDeleteUploadedScreenshot) ?? d.autoDeleteUploadedScreenshot
        autoAnalyzeNewScreenshot = try c.decodeIfPresent(Bool.self, forKey: .autoAnalyzeNewScreenshot) ?? d.autoAnalyzeNewScreenshot
        customSwipeUpMap = try c.decodeIfPresent([String: String].self, forKey: .customSwipeUpMap) ?? d.customSwipeUpMap
        customSwipeDownMap = try c.decodeIfPresent([String: String].self, forKey: .customSwipeDownMap) ?? d.customSwipeDownMap
        activeLayoutPackID = try c.decodeIfPresent(String.self, forKey: .activeLayoutPackID) ?? d.activeLayoutPackID
        incognitoModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .incognitoModeEnabled) ?? d.incognitoModeEnabled
        draftRecoveryEnabled = try c.decodeIfPresent(Bool.self, forKey: .draftRecoveryEnabled) ?? d.draftRecoveryEnabled
        autoExpireOTPEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoExpireOTPEnabled) ?? d.autoExpireOTPEnabled
        elderCareModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .elderCareModeEnabled) ?? d.elderCareModeEnabled
        speakSelectedCandidateEnabled = try c.decodeIfPresent(Bool.self, forKey: .speakSelectedCandidateEnabled) ?? d.speakSelectedCandidateEnabled
        elderCareSnapshot = try c.decodeIfPresent(ElderCareSnapshot.self, forKey: .elderCareSnapshot)
        aiAutopilotMode = try c.decodeIfPresent(AIAutopilotMode.self, forKey: .aiAutopilotMode) ?? d.aiAutopilotMode
    }

    private struct CustomKeymapSyncPayload: Codable {
        let up: [String: String]
        let down: [String: String]
    }

    private static let fileName = "lingxi_settings.json"
    static let backupFileName = "lingxi_settings.json.bak"
    static let customKeymapSyncFileName = "lingxi_custom_keymap.json"
    private static let cacheLock = NSLock()
    private static var cachedValue: LingxiSettings?
    private static var cachedStamp: String?
    private static var lastStampCheckTime: CFAbsoluteTime = 0
    private static var cacheGeneration: UInt64 = 0
    private static let lockFileName = "lingxi_settings.lock"

    /// 在应用启动读取配置前执行版本化结构迁移；若遇异常格式或更高版本，进入只读安全模式并保留原文件备份。
    @discardableResult
    static func runStartupMigration() -> SchemaMigrationStatus {
        let status = SchemaMigrationEngine.migrateSettingsFileIfNeeded(at: AppGroup.fileURL(fileName))
        if case .migrated = status {
            cacheLock.lock()
            cachedValue = nil
            cachedStamp = nil
            lastStampCheckTime = 0
            cacheGeneration &+= 1
            cacheLock.unlock()
        }
        return status
    }

    /// 从主文件或 `.bak` 兜底恢复设置（主文件损坏时自动回退上一份有效配置）。
    static func load(from primaryFileName: String, backupFileName: String) -> LingxiSettings {
        if let primary = AppGroup.readJSON(LingxiSettings.self, from: primaryFileName) {
            return primary
        }
        if let backup = AppGroup.readJSON(LingxiSettings.self, from: backupFileName) {
            return backup
        }
        return LingxiSettings()
    }

    /// 测试切换隔离目录或外部恢复配置后，使下一次读取重新检查磁盘。
    static func invalidateCache() {
        cacheLock.lock()
        cachedValue = nil
        cachedStamp = nil
        lastStampCheckTime = 0
        cacheGeneration &+= 1
        cacheLock.unlock()
    }

    /// 读取最新设置：每次返回缓存前都校验文件指纹（不再依赖 6 秒盲信窗口），
    /// 任何进程/外部写入都会立即使缓存失效并重新读取。
    static func load(force: Bool = false) -> LingxiSettings {
        cacheLock.lock()
        if !force, let cached = cachedValue {
            let stamp = AppGroup.fileStamp(of: fileName)
            if cachedStamp == stamp {
                lastStampCheckTime = CFAbsoluteTimeGetCurrent()
                cacheLock.unlock()
                return cached
            }
        }
        let generation = cacheGeneration
        cacheLock.unlock()

        let stampBefore = AppGroup.fileStamp(of: fileName)
        let loaded = load(from: fileName, backupFileName: backupFileName)
        let stampAfter = AppGroup.fileStamp(of: fileName)

        cacheLock.lock()
        if cacheGeneration != generation, let newer = cachedValue {
            cacheLock.unlock()
            return newer
        }
        // 仅在读取期间文件未被改写时写入缓存，避免把旧内容绑定到新指纹上造成永久陈旧。
        if stampBefore == stampAfter {
            cachedValue = loaded
            cachedStamp = stampAfter
            cacheGeneration &+= 1
            lastStampCheckTime = CFAbsoluteTimeGetCurrent()
        }
        cacheLock.unlock()
        return loaded
    }

    /// 无锁写入实现（调用方必须已持有跨进程锁）。
    @discardableResult
    private func writeFilesUnlocked(to primaryFileName: String, backupFileName: String) -> Bool {
        if AppGroup.readJSON(LingxiSettings.self, from: primaryFileName) != nil,
           let previousData = try? Data(contentsOf: AppGroup.fileURL(primaryFileName)) {
            let backupURL = AppGroup.fileURL(backupFileName)
            try? previousData.write(to: backupURL, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: backupURL.path
            )
        }
        return AppGroup.writeJSON(self, to: primaryFileName)
    }

    @discardableResult
    func save(to primaryFileName: String, backupFileName: String) -> Bool {
        do {
            return try AppGroup.withCrossProcessLock(Self.lockFileName) {
                writeFilesUnlocked(to: primaryFileName, backupFileName: backupFileName)
            }
        } catch {
            Redactor.diagnose("LingxiSettings 保存加锁失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 跨进程锁内的读-改-写：读取磁盘最新设置，应用变更后写回并刷新缓存，避免整对象覆盖丢失并发写入。
    @discardableResult
    static func mutate(notify: Bool = true, _ body: (inout LingxiSettings) -> Void) -> Bool {
        do {
            let result: (settings: LingxiSettings, stamp: String?, ok: Bool) = try AppGroup.withCrossProcessLock(lockFileName) {
                var latest = load(from: fileName, backupFileName: backupFileName)
                body(&latest)
                if !latest.customSwipeUpMap.isEmpty || !latest.customSwipeDownMap.isEmpty {
                    _ = AppGroup.writeJSON(
                        CustomKeymapSyncPayload(up: latest.customSwipeUpMap, down: latest.customSwipeDownMap),
                        to: customKeymapSyncFileName
                    )
                }
                let ok = latest.writeFilesUnlocked(to: fileName, backupFileName: backupFileName)
                return (settings: latest, stamp: ok ? AppGroup.fileStamp(of: fileName) : nil, ok: ok)
            }
            guard result.ok else { return false }
            cacheLock.lock()
            if AppGroup.fileStamp(of: fileName) == result.stamp {
                cachedValue = result.settings
                cachedStamp = result.stamp
                cacheGeneration &+= 1
                lastStampCheckTime = CFAbsoluteTimeGetCurrent()
            }
            cacheLock.unlock()
            if notify { AppGroupNotifications.post(AppGroupNotifications.settingsChanged) }
            return true
        } catch {
            Redactor.diagnose("LingxiSettings 跨进程修改加锁失败：\(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func save(notify: Bool = true) -> Bool {
        do {
            let result: (ok: Bool, stamp: String?) = try AppGroup.withCrossProcessLock(Self.lockFileName) {
                if !customSwipeUpMap.isEmpty || !customSwipeDownMap.isEmpty {
                    _ = AppGroup.writeJSON(CustomKeymapSyncPayload(up: customSwipeUpMap, down: customSwipeDownMap), to: Self.customKeymapSyncFileName)
                }
                let ok = writeFilesUnlocked(to: Self.fileName, backupFileName: Self.backupFileName)
                return (ok: ok, stamp: ok ? AppGroup.fileStamp(of: Self.fileName) : nil)
            }
            if result.ok {
                Self.cacheLock.lock()
                if AppGroup.fileStamp(of: Self.fileName) == result.stamp {
                    Self.cachedValue = self
                    Self.cachedStamp = result.stamp
                    Self.cacheGeneration &+= 1
                    Self.lastStampCheckTime = CFAbsoluteTimeGetCurrent()
                }
                Self.cacheLock.unlock()
                if notify { AppGroupNotifications.post(AppGroupNotifications.settingsChanged) }
            }
            return result.ok
        } catch {
            Redactor.diagnose("LingxiSettings 保存加锁失败：\(error.localizedDescription)")
            return false
        }
    }
}
