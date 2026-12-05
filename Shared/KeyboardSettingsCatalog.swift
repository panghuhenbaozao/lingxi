import Foundation

/// 设置目录与搜索同源，避免搜索结果指向不存在或已经重命名的页面。
enum KeyboardSettingsPage: String, CaseIterable, Identifiable {
    case scheme, feel, toolbar, smart, fuzzy, lexicon, autopilot, stats, sync, vault, guide, aiServices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aiServices: return "AI 服务与密钥"
        case .scheme: return "输入方案与布局"
        case .feel: return "手感与手势"
        case .toolbar: return "工具栏与候选栏"
        case .smart: return "智能输入与隐私"
        case .fuzzy: return "模糊音"
        case .lexicon: return "个人词库与地名"
        case .autopilot: return "输入调优建议"
        case .stats: return "打字统计"
        case .sync: return "同步与备份"
        case .vault: return "本地加密保险箱"
        case .guide: return "使用指南与共享诊断"
        }
    }

    var group: String {
        switch self {
        case .aiServices: return "助手与模型"
        case .scheme, .feel, .toolbar: return "输入与手感"
        case .smart, .fuzzy, .lexicon, .autopilot: return "词库与个人习惯"
        case .stats, .sync, .vault: return "数据与隐私"
        case .guide: return "帮助"
        }
    }

    var icon: String {
        switch self {
        case .aiServices: return "network"
        case .scheme: return "keyboard"
        case .feel: return "hand.tap"
        case .toolbar: return "slider.horizontal.3"
        case .smart: return "wand.and.stars"
        case .fuzzy: return "waveform"
        case .lexicon: return "book.closed"
        case .autopilot: return "sparkles"
        case .stats: return "chart.bar"
        case .sync: return "icloud.and.arrow.up"
        case .vault: return "lock.shield"
        case .guide: return "questionmark.circle"
        }
    }

    private var keywords: String {
        switch self {
        case .aiServices: return "AI Key API 密钥 模型 DeepSeek Gemini Claude 通义 千问 中转 接口 地址 预算 余额 路由"
        case .scheme: return "全拼 双拼 小鹤 自然码 五笔 九键 九宫格 26键 单手 高度 横屏 标点 布局包 配方 配方包 lingxipack 极客 创作者 关怀"
        case .feel: return "声音 音效 震动 振动 触感 气泡 按键 数字行 滑行 滑动 光标 空格 划动命令 快捷键"
        case .toolbar: return "候选 字号 字体 顶栏 按钮 排序 显示 皮肤 外观 壁纸"
        case .smart: return "纠错 联想 简繁 繁体 台湾 香港 无痕 隐身 学习 草稿 防丢 剪贴板 验证码 自动大写 空格 长辈 隐私 花样字体 趣味字体"
        case .fuzzy: return "平翘舌 前后鼻音 n l zh z sh s ch c an ang en eng in ing 模糊音"
        case .lexicon: return "词频 学词 删除 导入 导出 TSV 社区 词包 地名 定位 城市 周边"
        case .autopilot: return "自动 调整 建议 托管 撤回 习惯 调优"
        case .stats: return "字数 打字速度 统计 时长 月报 年报 排行"
        case .sync: return "同步 账号 登录 换机 备份 恢复 导出 加密 局域网 WiFi 云端 词库健康 清理"
        case .vault: return "密码 保险箱 FaceID 面容 安全 身份证 银行卡"
        case .guide: return "帮助 教程 权限 完全访问 麦克风 相册 设置不生效 个人签名 侧载 AppGroup 配置 交接 诊断 续签 签名 到期 7天 证书 描述文件"
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        let searchable = "\(title) \(group) \(keywords)".lowercased()
        return terms.allSatisfy { searchable.contains($0) }
    }
}

/// 预设撤销只恢复预设实际改过的四个字段，不覆盖期间的其他设置。
struct KeyboardComfortSnapshot {
    let hapticStrength: HapticStrength
    let keySoundEnabled: Bool
    let keyPopupEnabled: Bool
    let heightPreset: KeyboardHeightPreset

    init(settings: LingxiSettings) {
        hapticStrength = settings.hapticStrength
        keySoundEnabled = settings.keySoundEnabled
        keyPopupEnabled = settings.keyPopupEnabled
        heightPreset = settings.heightPreset
    }

    func restore(to settings: inout LingxiSettings) {
        settings.hapticStrength = hapticStrength
        settings.keySoundEnabled = keySoundEnabled
        settings.keyPopupEnabled = keyPopupEnabled
        settings.heightPreset = heightPreset
    }
}

/// 仅调整手感相关选项，不修改方案、词库、权限或用户隐私选择。
enum KeyboardComfortPreset: String, CaseIterable, Identifiable {
    case balanced, quiet, clearFeedback
    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced: return "轻快"
        case .quiet: return "安静"
        case .clearFeedback: return "明确反馈"
        }
    }

    var detail: String {
        switch self {
        case .balanced: return "轻震动、标准高度、无按键音"
        case .quiet: return "关闭声音和震动，保留按键气泡"
        case .clearFeedback: return "中等震动、舒适高度、保留按键音"
        }
    }

    func apply(to settings: inout LingxiSettings) {
        guard !settings.elderCareModeEnabled else { return }
        settings.keyPopupEnabled = true
        switch self {
        case .balanced:
            settings.hapticStrength = .light
            settings.keySoundEnabled = false
            settings.heightPreset = .standard
        case .quiet:
            settings.hapticStrength = .off
            settings.keySoundEnabled = false
            settings.heightPreset = .standard
        case .clearFeedback:
            settings.hapticStrength = .medium
            settings.keySoundEnabled = true
            settings.heightPreset = .comfortable
        }
    }
}
