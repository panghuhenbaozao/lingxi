import Foundation

/// 灵犀 8.0 · 零密钥可分享「输入法全套配方包（`.lingxipack`）」：
/// 将「键盘布局与上下划命令 + 外观主题调色 + 无密钥提示词技能 + 输入偏好」打包为可安全公开分享的 JSON，
/// 导出与导入双端物理隔离：绝不含 API Key、账号令牌、本地壁纸路径、个人词库、名片或记忆笔记。
struct LingxiRecipePack: Codable, Identifiable, Equatable {
    static let currentFormat = "LINGXI-RECIPE-PACK-V1"

    struct ThemeRecipe: Codable, Equatable {
        var lightThemeID: String
        var darkThemeID: String
        var appearanceMode: KeyboardAppearanceMode
        var customCanvasHex: String?
        var customKeyFillHex: String?
        var customKeyTextHex: String?
        var customAccentHex: String?
        var keyCornerRadius: Double
        var boldKeyLabel: Bool

        init(from theme: ThemeCustomization) {
            self.lightThemeID = theme.lightThemeID
            self.darkThemeID = theme.darkThemeID
            self.appearanceMode = theme.appearanceMode
            self.customCanvasHex = theme.customCanvasHex
            self.customKeyFillHex = theme.customKeyFillHex
            self.customKeyTextHex = theme.customKeyTextHex
            self.customAccentHex = theme.customAccentHex
            self.keyCornerRadius = theme.keyCornerRadius
            self.boldKeyLabel = theme.boldKeyLabel
        }

        func apply(to theme: inout ThemeCustomization) {
            theme.lightThemeID = lightThemeID
            theme.darkThemeID = darkThemeID
            theme.selectedThemeID = lightThemeID
            theme.appearanceMode = appearanceMode
            theme.adaptiveDarkMode = (appearanceMode == .followSystem)
            theme.customCanvasHex = customCanvasHex
            theme.customKeyFillHex = customKeyFillHex
            theme.customKeyTextHex = customKeyTextHex
            theme.customAccentHex = customAccentHex
            theme.keyCornerRadius = min(14.0, max(4.0, keyCornerRadius))
            theme.boldKeyLabel = boldKeyLabel
            // 导入配方包绝不篡改用户本地私有壁纸路径
        }
    }

    struct SkillRecipe: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var icon: String
        var instruction: String
        var category: String
        var useDeepModel: Bool

        init(id: String = UUID().uuidString, title: String, icon: String = "sparkles", instruction: String, category: String = "配方技能", useDeepModel: Bool = false) {
            self.id = id
            self.title = title
            self.icon = icon
            self.instruction = instruction
            self.category = category
            self.useDeepModel = useDeepModel
        }

        init(sanitizing template: CustomAIPromptTemplate) {
            self.id = template.id
            self.title = template.title
            self.icon = template.icon
            self.instruction = AIPrivacyShield.sanitize(template.instruction).sanitizedText
            self.category = template.category
            self.useDeepModel = template.useDeepModel
        }

        func toTemplate() -> CustomAIPromptTemplate {
            CustomAIPromptTemplate(
                id: id,
                title: title,
                icon: icon,
                instruction: instruction,
                category: category,
                isAIGenerated: false,
                isPinned: false,
                useDeepModel: useDeepModel,
                route: nil // 导入的共享技能绝不携带原作者的服务/模型路由 ID
            )
        }
    }

    var format: String = LingxiRecipePack.currentFormat
    var id: String
    var name: String
    var tagline: String
    var author: String
    var inputScheme: InputScheme
    var layoutPack: CustomKeyboardLayoutPack
    var themeRecipe: ThemeRecipe
    var skills: [SkillRecipe]
    var elderCareRecommended: Bool

    /// 从当前用户配置导出零密钥可分享配方（自动剥离 API Key、服务路由、本地壁纸路径与敏感信息）。
    static func exportFromCurrent(
        name: String,
        tagline: String = "",
        author: String = "灵犀用户",
        settings: LingxiSettings,
        theme: ThemeCustomization,
        aiConfig: AIConfig
    ) -> LingxiRecipePack {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let layout = CustomKeyboardLayoutPack.fromCurrentSettings(
            settings,
            name: cleanName.isEmpty ? "我的灵犀配方" : cleanName
        )
        let safeSkills = aiConfig.customPrompts.prefix(12).map { SkillRecipe(sanitizing: $0) }
        return LingxiRecipePack(
            id: "recipe_\(UUID().uuidString.prefix(8).lowercased())",
            name: cleanName.isEmpty ? "我的灵犀配方" : cleanName,
            tagline: tagline.trimmingCharacters(in: .whitespacesAndNewlines),
            author: author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "灵犀用户" : author,
            inputScheme: settings.inputScheme,
            layoutPack: layout,
            themeRecipe: ThemeRecipe(from: theme),
            skills: safeSkills,
            elderCareRecommended: settings.elderCareModeEnabled
        )
    }

    /// 配方包导入校验错误（向用户透明解释拒绝原因）。
    enum ValidationError: LocalizedError, Equatable {
        case payloadTooLarge
        case containsSecretKey
        case invalidFormat

        var errorDescription: String? {
            switch self {
            case .payloadTooLarge:
                return "配方文件超过 256 KB 安全上限，已拒绝解析。"
            case .containsSecretKey:
                return "安全拦截：检测到该文本疑似包含 API Key 或访问密钥，零密钥配方不允许携带任何密钥。"
            case .invalidFormat:
                return "不是有效的 .lingxipack（LINGXI-RECIPE-PACK）配方 JSON。"
            }
        }
    }

    /// 供界面展示的特性摘要标签（如独立数字行、盘古空格、半角标点、大字关怀）。
    var featureTags: [String] {
        var tags: [String] = [inputScheme.displayName]
        if elderCareRecommended {
            tags.append("22pt 大字关怀")
        }
        if layoutPack.showNumberRow {
            tags.append("独立数字行")
        }
        if layoutPack.punctuationStyle == .halfwidth {
            tags.append("半角标点")
        }
        if layoutPack.panguSpaceLetters || layoutPack.panguSpaceDigits {
            tags.append("盘古空格")
        }
        if layoutPack.translateFormalTone {
            tags.append("正式商务译文")
        }
        if !skills.isEmpty {
            tags.append("+\(skills.count) 项技能")
        }
        return tags
    }

    /// 将配方应用到设置、主题与技能表（严格增量合并技能，不触碰任何 API Key 或已有 AI 服务）。
    func apply(to settings: inout LingxiSettings, theme: inout ThemeCustomization, aiConfig: inout AIConfig) -> Int {
        if !elderCareRecommended && settings.elderCareModeEnabled {
            settings.setElderCareMode(false)
        }
        settings.inputScheme = inputScheme
        layoutPack.apply(to: &settings)
        if elderCareRecommended && !settings.elderCareModeEnabled {
            settings.setElderCareMode(true)
        }
        themeRecipe.apply(to: &theme)

        var existingTitles = Set(aiConfig.customPrompts.map { $0.title.lowercased() })
        var addedSkills = 0
        for skill in skills {
            let cleanTitle = skill.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty, existingTitles.insert(cleanTitle.lowercased()).inserted else { continue }
            aiConfig.customPrompts.append(skill.toTemplate())
            addedSkills += 1
        }
        return addedSkills
    }

    func encodeJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(self)
    }

    /// 完整校验并返回详细结果（用于 App 导入页面实时反馈）。
    static func validateJSON(_ data: Data) -> Result<LingxiRecipePack, ValidationError> {
        guard data.count <= 256 * 1024 else { return .failure(.payloadTooLarge) }
        if let rawText = String(data: data, encoding: .utf8),
           AIPrivacyShield.sanitize(rawText).hits.contains(where: { $0.category == "API 密钥" }) {
            return .failure(.containsSecretKey)
        }
        guard let pack = try? JSONDecoder().decode(LingxiRecipePack.self, from: data),
              pack.format.hasPrefix("LINGXI-RECIPE-PACK"),
              !pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.invalidFormat)
        }
        return .success(pack)
    }

    /// 安全解析 `.lingxipack` JSON：验证格式头、体积上限（256KB）与零密钥硬约束。
    static func decodeJSON(_ data: Data) -> LingxiRecipePack? {
        if case .success(let pack) = validateJSON(data) {
            return pack
        }
        return nil
    }

    /// 4 套开箱即用的官方特色配方包
    static let curatedRecipes: [LingxiRecipePack] = {
        let devLayout = CustomKeyboardLayoutPack.builtInPacks.first { $0.id == "developer" }
            ?? CustomKeyboardLayoutPack(name: "程序员极客")
        let stdLayout = CustomKeyboardLayoutPack.builtInPacks.first { $0.id == "standard" }
            ?? CustomKeyboardLayoutPack(name: "标准平衡")
        let hamsterLayout = CustomKeyboardLayoutPack.builtInPacks.first { $0.id == "hamster_pro" }
            ?? CustomKeyboardLayoutPack(name: "仓式效率")

        var geekTheme = ThemeCustomization()
        geekTheme.lightThemeID = "lingxi_pure"
        geekTheme.darkThemeID = "midnight_geek"
        geekTheme.keyCornerRadius = 6.0

        var warmTheme = ThemeCustomization()
        warmTheme.lightThemeID = "lingxi_pure"
        warmTheme.darkThemeID = "midnight_geek"
        warmTheme.keyCornerRadius = 9.0

        return [
            LingxiRecipePack(
                id: "curated_developer",
                name: "程序员极客配方",
                tagline: "独立数字行 + 半角标点 + 盘古空格 + PR/技术评审技能",
                author: "灵犀官方",
                inputScheme: .xiaohe,
                layoutPack: devLayout,
                themeRecipe: ThemeRecipe(from: geekTheme),
                skills: [
                    SkillRecipe(id: "recipe_pr_review", title: "PR评论", icon: "chevron.left.forwardslash.chevron.right", instruction: "把这段技术反馈改写为清晰、尊重且带可执行建议的 Code Review 评论。", category: "开发效率"),
                    SkillRecipe(id: "recipe_commit_msg", title: "提交说明", icon: "terminal", instruction: "根据要点生成一条符合 Conventional Commits 的简洁英文提交标题。", category: "开发效率")
                ],
                elderCareRecommended: false
            ),
            LingxiRecipePack(
                id: "curated_creator",
                name: "小红书创作者配方",
                tagline: "仓式划动效率 + 盘古空格 + 标题与防限流合规平替",
                author: "灵犀官方",
                inputScheme: .quanpin,
                layoutPack: hamsterLayout,
                themeRecipe: ThemeRecipe(from: warmTheme),
                skills: [
                    SkillRecipe(id: "recipe_xhs_title", title: "爆款标题", icon: "wand.and.stars", instruction: "围绕核心卖点写出 3 个自然不浮夸、无广告法违禁词的种草标题。", category: "内容创作")
                ],
                elderCareRecommended: false
            ),
            LingxiRecipePack(
                id: "curated_bilingual",
                name: "跨境商务双语配方",
                tagline: "盘古空格 + 正式商务翻译 + 温和邮件润色",
                author: "灵犀官方",
                inputScheme: .quanpin,
                layoutPack: CustomKeyboardLayoutPack(
                    id: "bilingual_biz",
                    name: "跨境商务",
                    subtitle: "正式翻译语气 + 中英盘古空格",
                    icon: "globe",
                    panguSpaceLetters: true,
                    panguSpaceDigits: true,
                    translateFormalTone: true
                ),
                themeRecipe: ThemeRecipe(from: geekTheme),
                skills: [
                    SkillRecipe(id: "recipe_biz_mail", title: "商务英文", icon: "envelope", instruction: "将中文意图改写为地道、礼貌、简洁的英语商务邮件回复。", category: "商务沟通")
                ],
                elderCareRecommended: false
            ),
            LingxiRecipePack(
                id: "curated_elder_care",
                name: "长辈护眼防诈关怀配方",
                tagline: "22pt 超大字号 + 清晰按键 + 零学习成本标准布局",
                author: "灵犀官方",
                inputScheme: .quanpin,
                layoutPack: stdLayout,
                themeRecipe: ThemeRecipe(from: warmTheme),
                skills: [],
                elderCareRecommended: true
            )
        ]
    }()
}
