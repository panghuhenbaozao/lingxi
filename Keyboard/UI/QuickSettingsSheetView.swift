import UIKit

/// 键盘内快捷设置抽屉（免跳转 App 即可实时切换方案、单手模式、高度、皮肤、音效震动）。
final class QuickSettingsSheetView: UIView {
    var onSettingsChanged: ((LingxiSettings) -> Void)?
    var onThemeChanged: ((ThemeCustomization) -> Void)?
    var onBridgeSyncNow: (() -> Void)?
    var onImportConfiguration: ((String) -> Void)?
    var onConfirmConfiguration: (() -> Void)?
    var onCopyConfigurationReceipt: (() -> Void)?
    /// 隔离沙盒：把统计和 AI 用量带回 App；共享目录：直接打开 App 的统计页
    var onReturnStatistics: (() -> Void)?
    var onOpenEditPad: (() -> Void)?
    var onOpenPermissions: (() -> Void)?
    var onClose: (() -> Void)?

    private let scrollView = LingxiScrollView()
    private let stackView = UIStackView()
    private var bridgeStatusMessage: String?
    private var bridgeStatusIsError = false
    private var theme: ResolvedTheme?
    private var settings = LingxiSettings()
    private var customization = ThemeCustomization()
    private var isSystemDark: Bool = false
    private var hasFullAccess = true
    private var pendingScrollOffsetY: CGFloat?
    private var pendingHorizontalOffsets: [Int: CGFloat] = [:]
    private static let schemeScrollTag = 101
    private static let packScrollTag = 102
    private static let skinScrollTag = 103
    private static let handednessHintTag = 104
    private struct DiagnosticsSnapshot {
        let touchSamples: Int
        let habitSessions: Int
        let habitChars: Int
        let isObservingGeometry: Bool
        let recentDecisions: [AutopilotDecisionRecord]
        let dbPausedGeometryKeys: Set<String>
        let statsSummary: TypingStatsStore.Summary

        static func load() -> DiagnosticsSnapshot {
            let touchSamples = TouchOffsetCalibrator.shared.currentProfile().perKey.values
                .filter { $0.count >= 8 }.reduce(0) { $0 + $1.count }
            let habit = TypingHabitTracker.shared.currentProfile()
            let db = AICognitiveMemoryDB.shared
            let isObserving = AIAutopilotController.geometryKeys.contains {
                !(db.getMeta("geometry_trial_\($0)") ?? "").isEmpty
            }
            let recentDecisions = db.fetchDecisions(limit: 40)
            let dbPaused = Set(AIAutopilotController.geometryKeys.filter {
                db.getMeta("autopilot_paused_\($0)") == "1"
            })
            return DiagnosticsSnapshot(
                touchSamples: touchSamples,
                habitSessions: habit.totalSessions,
                habitChars: habit.totalChars,
                isObservingGeometry: isObserving,
                recentDecisions: recentDecisions,
                dbPausedGeometryKeys: dbPaused,
                statsSummary: TypingStatsStore.shared.summary()
            )
        }
    }

    private var lastLaidOutWidth: CGFloat = 0
    private var cachedDiagnostics: DiagnosticsSnapshot?

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.showsVerticalScrollIndicator = true
        addSubview(scrollView)

        stackView.axis = .vertical
        stackView.spacing = 10
        stackView.alignment = .fill
        scrollView.addSubview(stackView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.height > 10 else { return }
        if abs(bounds.width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = bounds.width
            refreshHandednessHintVisibility()
        }
        scrollView.frame = bounds
        let pad: CGFloat = 10
        let w = max(100, bounds.width - pad * 2)
        let fit = stackView.systemLayoutSizeFitting(
            CGSize(width: w, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        stackView.frame = CGRect(x: pad, y: 8, width: w, height: fit.height)
        let contentHeight = fit.height + 16
        scrollView.contentSize = CGSize(width: bounds.width, height: contentHeight)
        if let savedY = pendingScrollOffsetY {
            pendingScrollOffsetY = nil
            let maxY = max(0, contentHeight - scrollView.bounds.height)
            scrollView.contentOffset = CGPoint(x: 0, y: min(max(0, savedY), maxY))
        }
        if !pendingHorizontalOffsets.isEmpty {
            for case let horizontal as UIScrollView in stackView.arrangedSubviews {
                guard let savedX = pendingHorizontalOffsets[horizontal.tag] else { continue }
                let maxX = max(0, horizontal.contentSize.width - horizontal.bounds.width)
                horizontal.contentOffset = CGPoint(x: min(max(0, savedX), maxX), y: 0)
                pendingHorizontalOffsets.removeValue(forKey: horizontal.tag)
            }
        }
    }

    private func commitSettingsChange(_ mutate: (inout LingxiSettings) -> Void) {
        mutate(&settings)
        if let onSettingsChanged {
            onSettingsChanged(settings)
        } else {
            _ = settings.save()
            rebuild()
        }
    }

    func configure(theme: ResolvedTheme, settings: LingxiSettings, customization: ThemeCustomization,
                   isSystemDark: Bool = false, hasFullAccess: Bool = true) {
        self.theme = theme
        self.settings = settings
        self.customization = customization
        self.isSystemDark = isSystemDark
        self.hasFullAccess = hasFullAccess
        self.cachedDiagnostics = DiagnosticsSnapshot.load()
        backgroundColor = theme.canvasTop.withAlphaComponent(0.97)
        rebuild()
    }

    func updateTheme(
        _ theme: ResolvedTheme,
        settings: LingxiSettings? = nil,
        customization: ThemeCustomization? = nil,
        isSystemDark: Bool? = nil
    ) {
        self.theme = theme
        if let settings { self.settings = settings }
        if let customization { self.customization = customization }
        if let isSystemDark { self.isSystemDark = isSystemDark }
        backgroundColor = theme.canvasTop.withAlphaComponent(0.97)
        rebuild()
    }

    func showBridgeStatus(_ message: String, isError: Bool) {
        bridgeStatusMessage = message
        bridgeStatusIsError = isError
        rebuild()
        setNeedsLayout()
    }

    private func rebuild() {
        if pendingScrollOffsetY == nil, scrollView.contentOffset.y > 0 {
            pendingScrollOffsetY = scrollView.contentOffset.y
        }
        for case let horizontal as UIScrollView in stackView.arrangedSubviews
        where [Self.schemeScrollTag, Self.packScrollTag, Self.skinScrollTag].contains(horizontal.tag) {
            pendingHorizontalOffsets[horizontal.tag] = horizontal.contentOffset.x
        }
        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let theme else { return }

        // 标题行 + 当前生效 AI 服务摘要
        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8
        let title = UILabel()
        title.text = "快捷设置"
        title.font = .systemFont(ofSize: 14.5, weight: .bold)
        title.textColor = theme.keyText
        title.setContentHuggingPriority(.required, for: .horizontal)

        let aiConfig = AIConfig.load()
        let aiStatus = UILabel()
        if aiConfig.isConfigured {
            let serviceName = aiConfig.profiles.first(where: { $0.id == aiConfig.activeProfileID })?.name ?? aiConfig.provider.displayName
            aiStatus.text = "AI: \(serviceName) · \(aiConfig.activeModelName)"
            aiStatus.textColor = theme.candidateHighlight
        } else {
            aiStatus.text = "AI: 未配置"
            aiStatus.textColor = theme.keyHintText
        }
        aiStatus.font = .systemFont(ofSize: 11.5, weight: .medium)
        aiStatus.lineBreakMode = .byTruncatingTail
        aiStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let closeBtn = ActionClosureButton(type: .system)
        closeBtn.setTitle("完成", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .semibold)
        closeBtn.backgroundColor = theme.accentFill
        closeBtn.setTitleColor(theme.accentText, for: .normal)
        closeBtn.layer.cornerRadius = 8
        closeBtn.layer.cornerCurve = .continuous
        closeBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        closeBtn.setContentHuggingPriority(.required, for: .horizontal)
        closeBtn.actionHandler = { [weak self] in self?.onClose?() }
        header.addArrangedSubview(title)
        header.addArrangedSubview(aiStatus)
        header.addArrangedSubview(closeBtn)
        stackView.addArrangedSubview(header)
        stackView.addArrangedSubview(makeStatisticsRow(theme: theme))

        // AI 全权托管快捷切换（键盘内 1 键切换全权 / 建议 / 手动，无需跳转 App）
        stackView.addArrangedSubview(makeSegmentedRow(
            label: "AI 托管",
            options: AIAutopilotMode.allCases.map(\.shortBadge),
            selectedIndex: AIAutopilotMode.allCases.firstIndex(of: settings.aiAutopilotMode) ?? 0,
            theme: theme
        ) { [weak self] idx in
            self?.commitSettingsChange { $0.aiAutopilotMode = AIAutopilotMode.allCases[idx] }
        })

        let diagnostics = cachedDiagnostics ?? {
            let loaded = DiagnosticsSnapshot.load()
            cachedDiagnostics = loaded
            return loaded
        }()

        let sizingInfo = UILabel()
        sizingInfo.text = "按键区 \(Int(settings.keyboardBodyHeight)) pt / 间距 \(Int((settings.keySpacingScale * 100).rounded()))%\n学习记录 \(diagnostics.habitSessions) 段 / \(diagnostics.habitChars) 字 · 有效触点 \(diagnostics.touchSamples) 次"
            + (diagnostics.isObservingGeometry ? " · 试调观察中" : "")
        sizingInfo.font = .systemFont(ofSize: 12)
        sizingInfo.textColor = theme.keyHintText
        sizingInfo.numberOfLines = 0
        stackView.addArrangedSubview(sizingInfo)

        let sizingRow = UIStackView()
        sizingRow.axis = .horizontal
        sizingRow.distribution = .fillEqually
        sizingRow.spacing = 6
        for (title, delta) in [("降低按键", -4.0), ("增高按键", 4.0)] {
            let button = makeToggleChip(title, on: false, theme: theme) { [weak self] in
                guard let self else { return }
                var updated = self.settings
                updated.keyboardHeightOffset = min(24, max(-12, updated.keyboardHeightOffset + delta))
                if !updated.aiAutopilotPausedKeys.contains("keyboardHeightOffset") {
                    updated.aiAutopilotPausedKeys.append("keyboardHeightOffset")
                }
                guard updated.save() else { self.showBridgeStatus("尺寸未保存，请重试", isError: true); return }
                self.settings = updated
                if let onSettingsChanged = self.onSettingsChanged {
                    onSettingsChanged(updated)
                } else {
                    self.rebuild()
                }
            }
            button.isEnabled = !settings.elderCareModeEnabled
            sizingRow.addArrangedSubview(button)
        }
        let lastSizingDecision = diagnostics.recentDecisions.first {
            !$0.reverted && AIAutopilotController.geometryKeys.contains($0.settingKey)
                && AIAutopilotController.readSettingValue($0.settingKey, from: settings) == $0.newValue
        }
        let undoSizing = makeToggleChip("撤销试调", on: false, theme: theme) { [weak self] in
            guard let self, let record = lastSizingDecision else { return }
            var updated = self.settings
            guard AIAutopilotController.revertDecision(record, in: &updated, recordRevert: false),
                  updated.save() else { self.showBridgeStatus("当前尺寸已变化，未覆盖", isError: true); return }
            self.settings = updated
            AICognitiveMemoryDB.shared.markDecisionReverted(id: record.id)
            self.cachedDiagnostics = nil
            if let onSettingsChanged = self.onSettingsChanged {
                onSettingsChanged(updated)
            } else {
                self.rebuild()
            }
        }
        undoSizing.isEnabled = lastSizingDecision != nil && !settings.elderCareModeEnabled
        sizingRow.addArrangedSubview(undoSizing)
        stackView.addArrangedSubview(sizingRow)
        if AIAutopilotController.geometryKeys.contains(where: {
            settings.aiAutopilotPausedKeys.contains($0) || diagnostics.dbPausedGeometryKeys.contains($0)
        }) {
            stackView.addArrangedSubview(makeToggleChip("尺寸已手动接管 · 允许 AI 再次调整", on: false, theme: theme) { [weak self] in
                guard let self else { return }
                var updated = self.settings
                updated.aiAutopilotPausedKeys.removeAll { AIAutopilotController.geometryKeys.contains($0) }
                guard updated.save() else { return }
                for key in AIAutopilotController.geometryKeys {
                    AICognitiveMemoryDB.shared.setMeta("autopilot_paused_\(key)", value: "0")
                }
                self.settings = updated
                self.cachedDiagnostics = nil
                if let onSettingsChanged = self.onSettingsChanged {
                    onSettingsChanged(updated)
                } else {
                    self.rebuild()
                }
            })
        }

        // 独立沙盒提供系统粘贴控件，接收配置不会把口令插入宿主正文。
        if !AppGroup.isAvailable {
            let hint = UILabel()
            hint.text = bridgeStatusMessage ?? "个人签名可离线使用。App 修改设置后，在这里接收；本页调整直接生效。"
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = bridgeStatusIsError ? .systemOrange : theme.keyHintText
            hint.numberOfLines = 0
            stackView.addArrangedSubview(hint)

            let receiveRow = UIStackView()
            receiveRow.axis = .horizontal
            receiveRow.spacing = 8
            receiveRow.alignment = .center
            let receiveLabel = UILabel()
            receiveLabel.text = "接收 App 配置"
            receiveLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            receiveLabel.textColor = theme.keyText
            receiveRow.addArrangedSubview(receiveLabel)
            let pasteBtn = ActionClosureButton(type: .system)
            let pasteIcon = UIImage(
                systemName: "doc.on.clipboard",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            )
            pasteBtn.setImage(pasteIcon, for: .normal)
            pasteBtn.setTitle(" 粘贴并接收", for: .normal)
            pasteBtn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
            pasteBtn.backgroundColor = theme.accentFill
            pasteBtn.tintColor = theme.accentText
            pasteBtn.setTitleColor(theme.accentText, for: .normal)
            pasteBtn.layer.cornerRadius = 16
            pasteBtn.layer.cornerCurve = .continuous
            pasteBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            pasteBtn.setContentHuggingPriority(.required, for: .horizontal)
            pasteBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            pasteBtn.accessibilityLabel = "粘贴并接收 App 配置"
            pasteBtn.actionHandler = { [weak self] in
                guard let self else { return }
                guard self.hasFullAccess else {
                    self.showBridgeStatus("请先在系统设置中开启「允许完全访问」，再粘贴配置口令", isError: true)
                    return
                }
                if let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.onImportConfiguration?(text)
                } else {
                    self.showBridgeStatus("未读取到配置口令，请先在 App 复制并在弹窗点「允许粘贴」", isError: true)
                }
            }
            receiveRow.addArrangedSubview(pasteBtn)
            stackView.addArrangedSubview(receiveRow)

            if SideloadConfigBridge.loadState().receipt != nil {
                let confirmationRow = UIStackView()
                confirmationRow.axis = .horizontal
                confirmationRow.distribution = .fillEqually
                confirmationRow.spacing = 8
                let confirm = ActionClosureButton(type: .system)
                confirm.setTitle("返回 App 确认", for: .normal)
                confirm.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
                confirm.actionHandler = { [weak self] in self?.onConfirmConfiguration?() }
                let copy = ActionClosureButton(type: .system)
                copy.setTitle("复制接收回执", for: .normal)
                copy.titleLabel?.font = .systemFont(ofSize: 13)
                copy.actionHandler = { [weak self] in self?.onCopyConfigurationReceipt?() }
                for button in [confirm, copy] {
                    button.setTitleColor(theme.keyText, for: .normal)
                    button.backgroundColor = theme.specialKeyFill
                    button.layer.cornerRadius = 9
                    button.contentEdgeInsets = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
                    confirmationRow.addArrangedSubview(button)
                }
                stackView.addArrangedSubview(confirmationRow)
            }
        }

        // 0. 键盘布局模式（26键 / 九宫格）
        stackView.addArrangedSubview(makeSegmentedRow(
            label: "键盘布局",
            options: KeyboardLayoutMode.allCases.map(\.displayName),
            selectedIndex: KeyboardLayoutMode.allCases.firstIndex(of: settings.layoutMode) ?? 0,
            theme: theme
        ) { [weak self] idx in
            self?.commitSettingsChange { s in
                s.layoutMode = KeyboardLayoutMode.allCases[idx]
                if s.layoutMode == .t9Nine && s.inputScheme.isWubi {
                    s.inputScheme = .quanpin
                }
            }
        })

        // 1. 输入方案（可横向滑动切换全拼 + 7 种双拼 + 五笔 86）
        let schemeLabel = UILabel()
        schemeLabel.text = "输入方案（全拼 / 7种双拼 / 五笔86）"
        schemeLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        schemeLabel.textColor = theme.keyHintText
        stackView.addArrangedSubview(schemeLabel)

        let schemeScroll = LingxiScrollView()
        schemeScroll.tag = Self.schemeScrollTag
        schemeScroll.showsHorizontalScrollIndicator = false
        schemeScroll.translatesAutoresizingMaskIntoConstraints = false
        schemeScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let schemeRow = UIStackView()
        schemeRow.axis = .horizontal
        schemeRow.spacing = 6
        for scheme in InputScheme.allCases {
            let active = (scheme == settings.inputScheme)
            let btn = ActionClosureButton(type: .system)
            btn.setTitle(scheme.displayName, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
            btn.backgroundColor = active ? theme.accentFill : theme.keyFill
            btn.setTitleColor(active ? theme.accentText : theme.keyText, for: .normal)
            btn.layer.cornerRadius = 8
            btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            btn.actionHandler = { [weak self] in
                self?.commitSettingsChange { s in
                    s.inputScheme = scheme
                    if scheme.isWubi && s.layoutMode == .t9Nine {
                        s.layoutMode = .qwerty26
                    }
                }
            }
            schemeRow.addArrangedSubview(btn)
        }
        schemeRow.translatesAutoresizingMaskIntoConstraints = false
        schemeScroll.addSubview(schemeRow)
        NSLayoutConstraint.activate([
            schemeRow.topAnchor.constraint(equalTo: schemeScroll.topAnchor),
            schemeRow.bottomAnchor.constraint(equalTo: schemeScroll.bottomAnchor),
            schemeRow.leadingAnchor.constraint(equalTo: schemeScroll.leadingAnchor),
            schemeRow.trailingAnchor.constraint(equalTo: schemeScroll.trailingAnchor),
            schemeRow.heightAnchor.constraint(equalTo: schemeScroll.heightAnchor),
        ])
        stackView.addArrangedSubview(schemeScroll)

        // 1.5 场景键盘布局包（标准 / 仓式效率 / 程序员极客 / 写作创作者 / 商务办公，键盘内 1 键秒切）
        let packLabel = UILabel()
        packLabel.text = "场景布局包（含划动命令 / 数字行 / 盘古空格）"
        packLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        packLabel.textColor = theme.keyHintText
        stackView.addArrangedSubview(packLabel)

        let packScroll = LingxiScrollView()
        packScroll.tag = Self.packScrollTag
        packScroll.showsHorizontalScrollIndicator = false
        packScroll.translatesAutoresizingMaskIntoConstraints = false
        packScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let packRow = UIStackView()
        packRow.axis = .horizontal
        packRow.spacing = 6
        for pack in CustomKeyboardLayoutPack.builtInPacks + CustomKeyboardLayoutPack.customPacks() {
            let active = (pack.id == settings.activeLayoutPackID)
            let btn = ActionClosureButton(type: .system)
            btn.setTitle(pack.name, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
            btn.backgroundColor = active ? theme.accentFill : theme.keyFill
            btn.setTitleColor(active ? theme.accentText : theme.keyText, for: .normal)
            btn.layer.cornerRadius = 8
            btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            btn.actionHandler = { [weak self] in
                self?.commitSettingsChange { pack.apply(to: &$0) }
            }
            packRow.addArrangedSubview(btn)
        }
        packRow.translatesAutoresizingMaskIntoConstraints = false
        packScroll.addSubview(packRow)
        NSLayoutConstraint.activate([
            packRow.topAnchor.constraint(equalTo: packScroll.topAnchor),
            packRow.bottomAnchor.constraint(equalTo: packScroll.bottomAnchor),
            packRow.leadingAnchor.constraint(equalTo: packScroll.leadingAnchor),
            packRow.trailingAnchor.constraint(equalTo: packScroll.trailingAnchor),
            packRow.heightAnchor.constraint(equalTo: packScroll.heightAnchor),
        ])
        stackView.addArrangedSubview(packScroll)

        // 2. 单手模式
        stackView.addArrangedSubview(makeSegmentedRow(
            label: "单手模式",
            options: HandednessMode.allCases.map(\.displayName),
            selectedIndex: HandednessMode.allCases.firstIndex(of: settings.handedness) ?? 0,
            theme: theme
        ) { [weak self] idx in
            self?.commitSettingsChange { $0.handedness = HandednessMode.allCases[idx] }
        })

        let narrowHint = UILabel()
        narrowHint.tag = Self.handednessHintTag
        narrowHint.text = "当前键盘宽度不足 \(Int(KeyboardHandednessLayout.minimumOneHandedWidth))pt，单手侧栏已自动回退为全宽以保护按键舒适度。"
        narrowHint.font = .systemFont(ofSize: 11.5)
        narrowHint.textColor = .systemOrange
        narrowHint.numberOfLines = 0
        narrowHint.isHidden = !(settings.handedness != .full
            && bounds.width > 10
            && bounds.width < KeyboardHandednessLayout.minimumOneHandedWidth)
        stackView.addArrangedSubview(narrowHint)

        // 3. 键盘高度
        stackView.addArrangedSubview(makeSegmentedRow(
            label: "键盘高度",
            options: KeyboardHeightPreset.allCases.map(\.displayName),
            selectedIndex: KeyboardHeightPreset.allCases.firstIndex(of: settings.heightPreset) ?? 1,
            theme: theme
        ) { [weak self] idx in
            self?.commitSettingsChange { $0.heightPreset = KeyboardHeightPreset.allCases[idx] }
        })

        // 4. 外观模式（跟随系统 / 浅色 / 深色）与快速皮肤切换（与主 App「外观」页 100% 同源实时同步）
        stackView.addArrangedSubview(makeSegmentedRow(
            label: "外观模式",
            options: KeyboardAppearanceMode.allCases.map(\.displayName),
            selectedIndex: KeyboardAppearanceMode.allCases.firstIndex(of: customization.appearanceMode) ?? 0,
            theme: theme
        ) { [weak self] idx in
            guard let self else { return }
            let mode = KeyboardAppearanceMode.allCases[idx]
            self.customization.applyAppearanceMode(mode)
            self.customization.save()
            self.onThemeChanged?(self.customization)
        })

        let skinLabel = UILabel()
        skinLabel.text = "主题皮肤 · \(theme.preset.name)（\(customization.appearanceMode.displayName)）"
        skinLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        skinLabel.textColor = theme.keyHintText
        stackView.addArrangedSubview(skinLabel)

        let skinScroll = LingxiScrollView()
        skinScroll.tag = Self.skinScrollTag
        skinScroll.showsHorizontalScrollIndicator = false
        skinScroll.translatesAutoresizingMaskIntoConstraints = false
        skinScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let skinRow = UIStackView()
        skinRow.axis = .horizontal
        skinRow.spacing = 6
        let activePresetID = theme.preset.id
        let hasActiveCustom = theme.preset.isDark
            ? customization.hasDarkCustomOverrides
            : customization.hasLightCustomOverrides
        for preset in KeyboardThemePreset.presets {
            let active = (preset.id == activePresetID && !hasActiveCustom)
            let btn = ActionClosureButton(type: .system)
            btn.setTitle(preset.name, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
            btn.backgroundColor = active ? theme.accentFill : theme.keyFill
            btn.setTitleColor(active ? theme.accentText : theme.keyText, for: .normal)
            btn.layer.cornerRadius = 8
            btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            btn.actionHandler = { [weak self] in
                guard let self else { return }
                self.customization.applyPresetSelection(preset, isSystemDark: self.isSystemDark)
                self.customization.save()
                self.onThemeChanged?(self.customization)
            }
            skinRow.addArrangedSubview(btn)
        }
        skinRow.translatesAutoresizingMaskIntoConstraints = false
        skinScroll.addSubview(skinRow)
        NSLayoutConstraint.activate([
            skinRow.topAnchor.constraint(equalTo: skinScroll.topAnchor),
            skinRow.bottomAnchor.constraint(equalTo: skinScroll.bottomAnchor),
            skinRow.leadingAnchor.constraint(equalTo: skinScroll.leadingAnchor),
            skinRow.trailingAnchor.constraint(equalTo: skinScroll.trailingAnchor),
            skinRow.heightAnchor.constraint(equalTo: skinScroll.heightAnchor),
        ])
        stackView.addArrangedSubview(skinScroll)

        // 4.8 隐身无痕模式一键隐私开关（对标 HeliBoard / FlorisBoard：暂停词库学习、剪贴板记录、统计与 AI 历史）
        let incognitoBtn = ActionClosureButton(type: .system)
        incognitoBtn.setTitle(
            settings.incognitoModeEnabled ? "🕶 无痕模式已开启（点此退出 · 零记录）" : "🕶 开启隐身无痕模式（暂停词库/剪贴板/统计）",
            for: .normal
        )
        incognitoBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        incognitoBtn.titleLabel?.lineBreakMode = .byTruncatingTail
        incognitoBtn.backgroundColor = settings.incognitoModeEnabled
            ? UIColor.systemOrange.withAlphaComponent(0.22)
            : theme.specialKeyFill
        incognitoBtn.setTitleColor(settings.incognitoModeEnabled ? UIColor.systemOrange : theme.keyText, for: .normal)
        incognitoBtn.layer.cornerRadius = 9
        incognitoBtn.contentEdgeInsets = UIEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        incognitoBtn.actionHandler = { [weak self] in
            self?.commitSettingsChange { $0.incognitoModeEnabled.toggle() }
        }
        stackView.addArrangedSubview(incognitoBtn)

        // 4.6 长辈 / 护眼大字关怀一键模式 + 选词轻声播报
        let careRow = UIStackView()
        careRow.axis = .horizontal
        careRow.distribution = .fillEqually
        careRow.spacing = 6
        careRow.addArrangedSubview(makeToggleChip("👴 大字关怀", on: settings.elderCareModeEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.setElderCareMode(!$0.elderCareModeEnabled) }
        })
        careRow.addArrangedSubview(makeToggleChip("🔊 选词播报", on: settings.speakSelectedCandidateEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.speakSelectedCandidateEnabled.toggle() }
        })
        stackView.addArrangedSubview(careRow)

        // 5. 高频开关（精简为 2 排 6 个常用开关 + 1 排快捷能力，更多细节统一收口至主 App「设置」）
        let row1 = UIStackView()
        row1.axis = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 6

        row1.addArrangedSubview(makeToggleChip("按键音", on: settings.keySoundEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.keySoundEnabled.toggle() }
        })
        row1.addArrangedSubview(makeToggleChip("震动", on: settings.hapticStrength != .off, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.hapticStrength = ($0.hapticStrength == .off) ? .light : .off }
        })
        row1.addArrangedSubview(makeToggleChip(
            settings.traditionalChineseEnabled ? "繁体·\(settings.traditionalVariant.shortBadge)" : "简体",
            on: settings.traditionalChineseEnabled,
            theme: theme
        ) { [weak self] in
            self?.commitSettingsChange { $0.traditionalChineseEnabled.toggle() }
        })
        stackView.addArrangedSubview(row1)

        if settings.traditionalChineseEnabled {
            stackView.addArrangedSubview(makeSegmentedRow(
                label: "繁体标准",
                options: TraditionalChineseVariant.allCases.map(\.shortBadge).enumerated().map { idx, _ in
                    switch TraditionalChineseVariant.allCases[idx] {
                    case .standard: return "标准繁"
                    case .taiwanPhrase: return "台湾正体"
                    case .hongKong: return "香港繁"
                    }
                },
                selectedIndex: TraditionalChineseVariant.allCases.firstIndex(of: settings.traditionalVariant) ?? 1,
                theme: theme
            ) { [weak self] idx in
                self?.commitSettingsChange { $0.traditionalVariant = TraditionalChineseVariant.allCases[idx] }
            })
        }

        let row2 = UIStackView()
        row2.axis = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 6

        row2.addArrangedSubview(makeToggleChip("智能联想", on: settings.bigramPredictionEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.bigramPredictionEnabled.toggle() }
        })
        row2.addArrangedSubview(makeToggleChip("标点:\(settings.punctuationStyle.shortBadge)", on: settings.punctuationStyle != .halfwidth, theme: theme) { [weak self] in
            self?.commitSettingsChange { s in
                let modes = PunctuationStyle.allCases
                let index = modes.firstIndex(of: s.punctuationStyle) ?? 0
                s.punctuationStyle = modes[(index + 1) % modes.count]
            }
        })
        row2.addArrangedSubview(makeToggleChip("顶部数字行", on: settings.showNumberRow, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.showNumberRow.toggle() }
        })
        stackView.addArrangedSubview(row2)

        let row3 = UIStackView()
        row3.axis = .horizontal
        row3.distribution = .fillEqually
        row3.spacing = 6

        row3.addArrangedSubview(makeToggleChip("滑行输入", on: settings.glideTypingEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.glideTypingEnabled.toggle() }
        })
        row3.addArrangedSubview(makeToggleChip("截屏传后删", on: settings.autoDeleteUploadedScreenshot, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.autoDeleteUploadedScreenshot.toggle() }
        })
        row3.addArrangedSubview(makeToggleChip("🔐 一键权限", on: false, theme: theme) { [weak self] in
            self?.onOpenPermissions?()
        })
        stackView.addArrangedSubview(row3)

        let row4 = UIStackView()
        row4.axis = .horizontal
        row4.distribution = .fillEqually
        row4.spacing = 6

        row4.addArrangedSubview(makeToggleChip("译:\(settings.translateTargetLang)", on: true, theme: theme) { [weak self] in
            self?.commitSettingsChange { s in
                let langs = TranslateTargetLanguage.allCases.map(\.rawValue)
                if let idx = langs.firstIndex(of: s.translateTargetLang) {
                    s.translateTargetLang = langs[(idx + 1) % langs.count]
                } else {
                    s.translateTargetLang = langs.first ?? "英文"
                }
            }
        })
        row4.addArrangedSubview(makeToggleChip("📐 编辑台", on: false, theme: theme) { [weak self] in
            self?.onOpenEditPad?()
        })
        stackView.addArrangedSubview(row4)

        // 5.1 输入纠错与标点辅助（此前只能在主 App 修改的高频开关）
        let row5 = UIStackView()
        row5.axis = .horizontal
        row5.distribution = .fillEqually
        row5.spacing = 6
        row5.addArrangedSubview(makeToggleChip("拼写纠错", on: settings.typoCorrectionEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.typoCorrectionEnabled.toggle() }
        })
        row5.addArrangedSubview(makeToggleChip("模糊音", on: settings.fuzzy.isAnyEnabled, theme: theme) { [weak self] in
            self?.commitSettingsChange { s in
                if s.fuzzy.isAnyEnabled {
                    s.fuzzy = FuzzyPinyinOptions()
                } else {
                    var f = FuzzyPinyinOptions()
                    f.zhZ = true
                    f.chC = true
                    f.shS = true
                    s.fuzzy = f
                }
            }
        })
        row5.addArrangedSubview(makeToggleChip("句首大写", on: settings.autoCapitalizeEnglish, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.autoCapitalizeEnglish.toggle() }
        })
        stackView.addArrangedSubview(row5)

        let row6 = UIStackView()
        row6.axis = .horizontal
        row6.distribution = .fillEqually
        row6.spacing = 6
        row6.addArrangedSubview(makeToggleChip("双击句号", on: settings.doubleSpacePeriod, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.doubleSpacePeriod.toggle() }
        })
        row6.addArrangedSubview(makeToggleChip("括号配对", on: settings.autoPairPunctuation, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.autoPairPunctuation.toggle() }
        })
        row6.addArrangedSubview(makeToggleChip("智能引号", on: settings.smartQuotePairing, theme: theme) { [weak self] in
            self?.commitSettingsChange { $0.smartQuotePairing.toggle() }
        })
        stackView.addArrangedSubview(row6)

        setNeedsLayout()
    }

    private func refreshHandednessHintVisibility() {
        guard let hint = stackView.arrangedSubviews.first(where: { $0.tag == Self.handednessHintTag }) else { return }
        hint.isHidden = !(settings.handedness != .full
            && bounds.width > 10
            && bounds.width < KeyboardHandednessLayout.minimumOneHandedWidth)
        setNeedsLayout()
    }

    private func makeSegmentedRow(
        label: String,
        options: [String],
        selectedIndex: Int,
        theme: ResolvedTheme,
        onSelect: @escaping (Int) -> Void
    ) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center

        let lbl = UILabel()
        lbl.text = label
        lbl.font = .systemFont(ofSize: 12.5, weight: .semibold)
        lbl.textColor = theme.keyText.withAlphaComponent(0.82)
        lbl.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let seg = ActionSegmentedControl(items: options)
        seg.selectedSegmentIndex = selectedIndex
        // 显式注入深浅主题高对比配色，彻底解决暗色模式下系统分段器文字发黑看不清的真机 Bug
        seg.backgroundColor = theme.specialKeyFill
        seg.selectedSegmentTintColor = theme.accentFill
        seg.setTitleTextAttributes([
            .foregroundColor: theme.accentText,
            .font: UIFont.systemFont(ofSize: 12.5, weight: .semibold)
        ], for: .selected)
        seg.setTitleTextAttributes([
            .foregroundColor: theme.keyText,
            .font: UIFont.systemFont(ofSize: 12.5, weight: .medium)
        ], for: .normal)
        seg.onChange = onSelect

        row.addArrangedSubview(lbl)
        row.addArrangedSubview(seg)
        return row
    }

    /// 「今天 X 字 · 本周 Y 字 · 连续 Z 天」：隔离沙盒下点按带回 App，共享目录下打开统计页。
    private func makeStatisticsRow(theme: ResolvedTheme) -> UIView {
        let summary = cachedDiagnostics?.statsSummary ?? TypingStatsStore.shared.summary()
        let canReturn = AppGroup.isAvailable || hasFullAccess
        let canTap = !settings.typingStatsEnabled || canReturn
        let button = ActionClosureButton(type: .system)
        button.contentHorizontalAlignment = .leading
        button.titleLabel?.numberOfLines = 0
        button.contentEdgeInsets = UIEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        button.layer.cornerRadius = 10
        button.layer.cornerCurve = .continuous
        button.backgroundColor = theme.keyFill
        let headline = settings.typingStatsEnabled
            ? "今天 \(summary.todayChars) 字 · 本周 \(summary.weekChars) 字 · 连续 \(summary.streakDays) 天"
            : "打字统计已关闭"
        let detail: String
        if !settings.typingStatsEnabled {
            detail = "点按前往灵犀 App 统计页重新开启"
        } else if AppGroup.isAvailable {
            detail = "点按在 App 查看完整统计"
        } else if hasFullAccess {
            detail = "点按带回 App · 只带字数、时长等数字，不含输入内容"
        } else {
            detail = "带回 App 需要在系统设置里允许完全访问"
        }
        let text = NSMutableAttributedString(string: headline, attributes: [
            .font: UIFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: theme.keyText
        ])
        text.append(NSAttributedString(string: "\n" + detail, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5),
            .foregroundColor: canTap ? theme.keyHintText : UIColor.systemOrange
        ]))
        button.setAttributedTitle(text, for: .normal)
        button.accessibilityLabel = headline + "。" + detail
        button.isEnabled = canTap
        button.actionHandler = { [weak self] in self?.onReturnStatistics?() }
        return button
    }

    private func makeToggleChip(_ title: String, on: Bool, theme: ResolvedTheme, action: @escaping () -> Void) -> UIButton {
        let btn = ActionClosureButton(type: .system)
        btn.setTitle(on ? "✓ \(title)" : title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
        // 高对比配色：开启态用主题强调色实底白字，关闭态用立体键帽底+清晰主文字+细描边，暗色/亮色均一眼看清
        btn.backgroundColor = on ? theme.accentFill : theme.keyFill
        btn.setTitleColor(on ? theme.accentText : theme.keyText, for: .normal)
        btn.layer.cornerRadius = 8
        btn.layer.cornerCurve = .continuous
        btn.layer.borderWidth = on ? 0 : 0.6
        btn.layer.borderColor = theme.keyBorder.cgColor
        btn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        // VoiceOver：开关 chip 暴露纯净功能名与选中状态，避免读出标题中的对勾符号
        btn.accessibilityLabel = title
        btn.accessibilityTraits = on ? [.button, .selected] : [.button]
        btn.actionHandler = action
        return btn
    }
}

private final class ActionSegmentedControl: UISegmentedControl {
    var onChange: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(changed), for: .valueChanged)
    }

    override init(items: [Any]?) {
        super.init(items: items)
        addTarget(self, action: #selector(changed), for: .valueChanged)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func changed() {
        onChange?(selectedSegmentIndex)
    }
}
