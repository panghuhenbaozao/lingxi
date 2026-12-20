import UIKit

/// T9 九宫格中文拼音画布：
/// - 左侧垂直音节筛选栏（输入数字时显示候选拼音音节如 ni / mi，空闲时为高频标点）
/// - 中央 3x4 九宫格按键（1 分词/标点、2-9 拼音数字键、底部 123 / 🌐 / 中英 / 空格）
/// - 右侧功能列（退格连删+左滑清屏、重输/标点、自适应高个发送键）
/// - 支持空格触控板滑移光标 & 左右单手模式
final class T9KeyboardCanvasView: UIView {
    enum Event {
        case digit(Character)
        case segmentSeparator
        case selectSyllable(String)
        case insertSymbol(String)
        case backspaceTap
        case backspaceRepeat
        case backspaceSwipeClear
        case clearComposing
        case spaceTap
        case cursorMove(steps: Int)
        case switchToNumberPad
        case nextKeyboard
        case toggleLanguage
        case returnKeyTap
        case sideRailToggleFull
        case sideRailSwapHand
        case sideRailClipboard
        case sideRailAI
    }

    var onEvent: ((Event) -> Void)?
    /// 由宿主 UIInputViewController 绑定原生 `handleInputModeList(from:with:)`，支持点击切键盘 + 长按系统输入法列表
    var onConfigureGlobeButton: ((UIButton) -> Void)? {
        didSet {
            onConfigureGlobeButton?(globeOverlayButton)
        }
    }

    fileprivate struct T9KeyModel {
        enum Kind {
            case digit(Character, letters: String)
            case separatorOrPunct
            case mode123
            case globe
            case langToggle
            case space
            case backspace
            case clearOrComma
            case returnKey
        }
        let id: String
        let kind: Kind
        let rect: CGRect
        let isSpecial: Bool
        let isAccent: Bool
    }

    private var theme: ResolvedTheme?
    private var settings = LingxiSettings()
    private var isComposing = false
    private var needsGlobeKey = true
    private var returnTitle = "换行"
    private var returnHighlighted = false
    private var leftSyllables: [String] = []
    private var lockedSyllables: [String] = []

    private let gridHost = UIView()
    private let globeOverlayButton = UIButton(type: .custom)
    private let leftScroll = LingxiScrollView()
    private let leftStack = UIStackView()
    private let sideRailStack = UIStackView()
    private let popupView = KeyPopupView()

    private struct LayoutSignature: Equatable {
        let width: CGFloat
        let height: CGFloat
        let handedness: HandednessMode
        let needsGlobeKey: Bool
        let keySpacingScale: Double
        let elderCareModeEnabled: Bool
    }

    private struct LeftSignature: Equatable {
        let isComposing: Bool
        let leftSyllables: [String]
        let lockedSyllables: [String]
        let width: CGFloat
        let themeID: String
    }

    private var keyModels: [T9KeyModel] = []
    private var keyViews: [String: T9KeyCapView] = [:]
    private var lastLayoutSignature: LayoutSignature?
    private var lastLeftSignature: LeftSignature?

    private struct ActiveTouch {
        var keyID: String
        let startPoint: CGPoint
        let startTime: CFTimeInterval
        var longPressTriggered: Bool
        var trackpadActive: Bool
        var lastTrackpadX: CGFloat
        var backspaceSwipedLeft: Bool
    }

    private var activeTouches: [UITouch: ActiveTouch] = [:]
    private var longPressWorkItems: [UITouch: DispatchWorkItem] = [:]
    private var repeatDeleteTimer: Timer?
    private var repeatDeleteCount = 0

    private let idlePunctuations = ["，", "。", "？", "！", "、", "：", "；", "…", "～", "@"]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        gridHost.clipsToBounds = false
        addSubview(gridHost)

        globeOverlayButton.backgroundColor = .clear
        globeOverlayButton.accessibilityLabel = "切换输入法"
        globeOverlayButton.isHidden = true
        globeOverlayButton.addTarget(self, action: #selector(handleGlobeTouchDown), for: .touchDown)
        globeOverlayButton.addTarget(self, action: #selector(handleGlobeTouchEnd), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        gridHost.addSubview(globeOverlayButton)

        leftScroll.showsVerticalScrollIndicator = false
        leftScroll.layer.cornerRadius = 8
        gridHost.addSubview(leftScroll)

        leftStack.axis = .vertical
        leftStack.spacing = 4
        leftStack.alignment = .fill
        leftScroll.addSubview(leftStack)

        sideRailStack.axis = .vertical
        sideRailStack.distribution = .fillEqually
        sideRailStack.spacing = 8
        sideRailStack.isHidden = true
        addSubview(sideRailStack)

        addSubview(popupView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        repeatDeleteTimer?.invalidate()
    }

    func configure(
        theme: ResolvedTheme,
        settings: LingxiSettings,
        isComposing: Bool,
        leftSyllables: [String],
        lockedSyllables: [String],
        needsGlobeKey: Bool,
        returnTitle: String,
        returnHighlighted: Bool
    ) {
        // 防闪烁：与 26 键画布对齐的视觉去重——refreshCanvas 随 refreshUI 高频触发，
        // 视觉字段未变化时跳过全量键帽重设，仅让左栏音节走 LeftSignature 去重
        let visualChanged =
            self.theme?.preset.id != theme.preset.id ||
            self.theme?.customization != theme.customization ||
            self.settings != settings ||
            self.isComposing != isComposing ||
            self.needsGlobeKey != needsGlobeKey ||
            self.returnTitle != returnTitle ||
            self.returnHighlighted != returnHighlighted
        self.theme = theme
        self.settings = settings
        self.isComposing = isComposing
        self.leftSyllables = leftSyllables
        self.lockedSyllables = lockedSyllables
        self.needsGlobeKey = needsGlobeKey
        self.returnTitle = returnTitle
        self.returnHighlighted = returnHighlighted

        if visualChanged || lastLayoutSignature == nil {
            popupView.apply(theme: theme)
            rebuildLayout(forceSync: true)
        } else {
            rebuildLayout(forceSync: false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildLayout(forceSync: false)
    }

    // MARK: - 布局

    private func rebuildLayout(forceSync: Bool = true) {
        guard bounds.width > 60, bounds.height > 80 else { return }
        let totalW = bounds.width
        let totalH = bounds.height
        let handLayout = KeyboardHandednessLayout(width: totalW, handedness: settings.handedness, sideRailWidth: 46)
        let isOneHanded = handLayout.isOneHanded
        let sig = LayoutSignature(
            width: totalW,
            height: totalH,
            handedness: settings.handedness,
            needsGlobeKey: needsGlobeKey,
            keySpacingScale: settings.keySpacingScale,
            elderCareModeEnabled: settings.elderCareModeEnabled
        )
        let pad: CGFloat = 5
        let gap: CGFloat = 5.5 * CGFloat(settings.elderCareModeEnabled ? 1 : min(1.25, max(0.75, settings.keySpacingScale)))
        let railWidth = handLayout.railWidth
        let hostW = handLayout.gridWidth
        let leftColW = min(64, max(48, hostW * 0.165))

        let layoutChanged = (sig != lastLayoutSignature)
        if layoutChanged {
            lastLayoutSignature = sig
            gridHost.frame = CGRect(x: handLayout.gridX, y: 0, width: hostW, height: totalH)
            if isOneHanded {
                sideRailStack.isHidden = false
                sideRailStack.frame = CGRect(x: handLayout.railX, y: 8, width: railWidth, height: totalH - 14)
                rebuildSideRail()
            } else {
                sideRailStack.isHidden = true
            }

            let rowH = (totalH - pad * 2 - gap * 3) / 4.0
            let rightColW = min(72, max(54, hostW * 0.185))
            leftScroll.frame = CGRect(x: pad, y: pad, width: leftColW, height: rowH * 3 + gap * 2)

            let centerX = pad + leftColW + gap
            let centerW = max(90, hostW - centerX - rightColW - gap - pad)
            let keyW = (centerW - gap * 2) / 3.0
            let rightX = centerX + centerW + gap

            var models: [T9KeyModel] = []
            let digits: [(Character, String)] = [
                ("1", "@ / ."), ("2", "ABC"), ("3", "DEF"),
                ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
                ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"),
            ]
            for (idx, item) in digits.enumerated() {
                let r = idx / 3
                let c = idx % 3
                let rect = CGRect(
                    x: centerX + CGFloat(c) * (keyW + gap),
                    y: pad + CGFloat(r) * (rowH + gap),
                    width: keyW,
                    height: rowH
                )
                if item.0 == "1" {
                    models.append(T9KeyModel(id: "t9_1", kind: .separatorOrPunct, rect: rect, isSpecial: false, isAccent: false))
                } else {
                    models.append(T9KeyModel(id: "t9_\(item.0)", kind: .digit(item.0, letters: item.1), rect: rect, isSpecial: false, isAccent: false))
                }
            }

            let r3Y = pad + (rowH + gap) * 3
            models.append(T9KeyModel(
                id: "t9_123",
                kind: .mode123,
                rect: CGRect(x: pad, y: r3Y, width: leftColW, height: rowH),
                isSpecial: true,
                isAccent: false
            ))

            var bx = centerX
            if needsGlobeKey {
                let gw = keyW * 0.65
                models.append(T9KeyModel(
                    id: "t9_globe",
                    kind: .globe,
                    rect: CGRect(x: bx, y: r3Y, width: gw, height: rowH),
                    isSpecial: true,
                    isAccent: false
                ))
                bx += gw + gap
            }

            let langW = keyW * 0.72
            models.append(T9KeyModel(
                id: "t9_lang",
                kind: .langToggle,
                rect: CGRect(x: bx, y: r3Y, width: langW, height: rowH),
                isSpecial: true,
                isAccent: false
            ))
            bx += langW + gap

            let spaceW = max(keyW, rightX - gap - bx)
            models.append(T9KeyModel(
                id: "t9_space",
                kind: .space,
                rect: CGRect(x: bx, y: r3Y, width: spaceW, height: rowH),
                isSpecial: false,
                isAccent: false
            ))

            models.append(T9KeyModel(
                id: "t9_bs",
                kind: .backspace,
                rect: CGRect(x: rightX, y: pad, width: rightColW, height: rowH),
                isSpecial: true,
                isAccent: false
            ))
            models.append(T9KeyModel(
                id: "t9_clear",
                kind: .clearOrComma,
                rect: CGRect(x: rightX, y: pad + rowH + gap, width: rightColW, height: rowH),
                isSpecial: true,
                isAccent: false
            ))
            models.append(T9KeyModel(
                id: "t9_return",
                kind: .returnKey,
                rect: CGRect(x: rightX, y: pad + (rowH + gap) * 2, width: rightColW, height: rowH * 2 + gap),
                isSpecial: true,
                isAccent: returnHighlighted
            ))

            self.keyModels = models
        } else if forceSync, let retIdx = keyModels.firstIndex(where: { $0.id == "t9_return" }) {
            let old = keyModels[retIdx]
            if old.isAccent != returnHighlighted {
                keyModels[retIdx] = T9KeyModel(
                    id: old.id,
                    kind: old.kind,
                    rect: old.rect,
                    isSpecial: old.isSpecial,
                    isAccent: returnHighlighted
                )
            }
        }

        let leftSig = LeftSignature(
            isComposing: isComposing,
            leftSyllables: leftSyllables,
            lockedSyllables: lockedSyllables,
            width: leftColW,
            themeID: theme?.preset.id ?? ""
        )
        if leftSig != lastLeftSignature {
            lastLeftSignature = leftSig
            rebuildLeftColumn(width: leftColW)
        }
        if forceSync || layoutChanged {
            syncKeyViews()
        }
    }

    private func rebuildLeftColumn(width: CGFloat) {
        leftStack.arrangedSubviews.forEach {
            leftStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let theme else { return }
        leftScroll.backgroundColor = theme.specialKeyFill.withAlphaComponent(0.65)

        if isComposing {
            let items = leftSyllables.isEmpty ? lockedSyllables : leftSyllables
            for syl in items {
                let btn = ActionClosureButton(type: .system)
                btn.setTitle(syl, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
                btn.setTitleColor(theme.candidateHighlight, for: .normal)
                btn.backgroundColor = theme.keyFill.withAlphaComponent(0.9)
                btn.layer.cornerRadius = 6
                btn.translatesAutoresizingMaskIntoConstraints = false
                btn.heightAnchor.constraint(equalToConstant: 33).isActive = true
                btn.actionHandler = { [weak self] in
                    self?.onEvent?(.selectSyllable(syl))
                }
                leftStack.addArrangedSubview(btn)
            }
        } else {
            for sym in idlePunctuations {
                let btn = ActionClosureButton(type: .system)
                btn.setTitle(sym, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
                btn.setTitleColor(theme.keyText, for: .normal)
                btn.backgroundColor = theme.keyFill.withAlphaComponent(0.72)
                btn.layer.cornerRadius = 6
                btn.translatesAutoresizingMaskIntoConstraints = false
                btn.heightAnchor.constraint(equalToConstant: 32).isActive = true
                btn.actionHandler = { [weak self] in
                    self?.onEvent?(.insertSymbol(sym))
                }
                leftStack.addArrangedSubview(btn)
            }
        }

        let contentH = CGFloat(leftStack.arrangedSubviews.count) * 37
        leftStack.frame = CGRect(x: 3, y: 3, width: max(20, width - 6), height: contentH)
        leftScroll.contentSize = CGSize(width: width, height: contentH + 6)
    }

    private func rebuildSideRail() {
        sideRailStack.arrangedSubviews.forEach {
            sideRailStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let theme else { return }
        let swapIcon = settings.handedness == .left ? "arrow.right.to.line" : "arrow.left.to.line"
        let items: [(String, String, Event)] = [
            ("arrow.up.left.and.arrow.down.right", "切换全尺寸键盘", .sideRailToggleFull),
            (swapIcon, "切换左右手布局", .sideRailSwapHand),
            ("doc.on.clipboard", "剪贴板", .sideRailClipboard),
            ("sparkles", "AI 助手", .sideRailAI),
        ]
        let symCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        for (icon, label, event) in items {
            let btn = ActionClosureButton(type: .system)
            btn.setImage(UIImage(systemName: icon, withConfiguration: symCfg), for: .normal)
            btn.tintColor = theme.keyText
            btn.backgroundColor = theme.specialKeyFill
            btn.layer.cornerRadius = theme.keyCornerRadius
            btn.accessibilityLabel = label
            btn.actionHandler = { [weak self] in self?.onEvent?(event) }
            sideRailStack.addArrangedSubview(btn)
        }
    }

    private func syncKeyViews() {
        guard let theme else { return }
        let activeIDs = Set(keyModels.map(\.id))
        for (id, view) in keyViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            keyViews.removeValue(forKey: id)
        }
        for model in keyModels {
            let cap: T9KeyCapView
            if let existing = keyViews[model.id] {
                cap = existing
            } else {
                cap = T9KeyCapView()
                gridHost.addSubview(cap)
                keyViews[model.id] = cap
            }
            cap.frame = model.rect
            let pressed = activeTouches.values.contains { $0.keyID == model.id }
            cap.configure(
                kind: model.kind,
                isSpecial: model.isSpecial,
                isAccent: model.isAccent,
                theme: theme,
                isComposing: isComposing,
                returnTitle: returnTitle,
                isPressed: pressed
            )
            cap.onAccessibilityActivate = { [weak self] in
                self?.accessibilityActivateModel(model)
            }
        }
        globeOverlayButton.accessibilityTraits = [.keyboardKey]
        globeOverlayButton.accessibilityHint = "轻点切换下一输入法"
        if let globeModel = keyModels.first(where: { $0.id == "t9_globe" }) {
            globeOverlayButton.frame = globeModel.rect
            globeOverlayButton.isHidden = false
            keyViews["t9_globe"]?.isAccessibilityElement = false
            gridHost.bringSubviewToFront(globeOverlayButton)
        } else {
            globeOverlayButton.isHidden = true
            keyViews["t9_globe"]?.isAccessibilityElement = true
        }

        let orderedModels = keyModels.sorted {
            if abs($0.rect.minY - $1.rect.minY) > 6 {
                return $0.rect.minY < $1.rect.minY
            }
            return $0.rect.minX < $1.rect.minX
        }
        var elements: [Any] = [leftScroll]
        for model in orderedModels {
            if model.id == "t9_globe", !globeOverlayButton.isHidden {
                elements.append(globeOverlayButton)
            } else if let cap = keyViews[model.id] {
                elements.append(cap)
            }
        }
        gridHost.accessibilityElements = elements
    }

    private func accessibilityActivateModel(_ model: T9KeyModel) {
        switch model.kind {
        case .digit(let d, _):
            onEvent?(.digit(d))
        case .separatorOrPunct:
            onEvent?(isComposing ? .segmentSeparator : .insertSymbol("@"))
        case .mode123:
            onEvent?(.switchToNumberPad)
        case .globe:
            onEvent?(.nextKeyboard)
        case .langToggle:
            onEvent?(.toggleLanguage)
        case .space:
            onEvent?(.spaceTap)
        case .backspace:
            onEvent?(.backspaceTap)
        case .clearOrComma:
            onEvent?(isComposing ? .clearComposing : .insertSymbol("，"))
        case .returnKey:
            onEvent?(.returnKeyTap)
        }
    }

    @objc private func handleGlobeTouchDown() {
        keyViews["t9_globe"]?.setPressed(true)
    }

    @objc private func handleGlobeTouchEnd() {
        keyViews["t9_globe"]?.setPressed(false)
    }

    // MARK: - 触摸处理（防串手 + 空格触控板 + 退格左滑清屏）

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let pt = touch.location(in: gridHost)
            guard let model = nearestKey(at: pt) else { continue }
            flushPreviousDigits(excluding: touch)

            activeTouches[touch] = ActiveTouch(
                keyID: model.id,
                startPoint: pt,
                startTime: CACurrentMediaTime(),
                longPressTriggered: false,
                trackpadActive: false,
                lastTrackpadX: pt.x,
                backspaceSwipedLeft: false
            )
            keyViews[model.id]?.setPressed(true)

            if case .digit(let d, _) = model.kind, settings.keyPopupEnabled {
                let anchor = gridHost.convert(model.rect, to: self)
                popupView.showSingle(text: String(d), anchorRect: anchor, in: bounds)
            }
            scheduleLongPress(for: touch, model: model)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard var track = activeTouches[touch],
                  let model = keyModels.first(where: { $0.id == track.keyID }) else { continue }
            let pt = touch.location(in: gridHost)
            let dx = pt.x - track.startPoint.x

            switch model.kind {
            case .space:
                let trackpadTriggerX: CGFloat = isComposing ? 20 : 14
                if settings.spacebarTrackpadEnabled && (track.trackpadActive || abs(dx) >= trackpadTriggerX) {
                    if !track.trackpadActive {
                        track.trackpadActive = true
                        track.lastTrackpadX = pt.x
                        cancelLongPress(for: touch)
                        keyViews[track.keyID]?.setTrackpadVisualActive(true)
                        KeyboardVibrator.shared.softTap()
                    }
                    let delta = pt.x - track.lastTrackpadX
                    if abs(delta) >= 10 {
                        let steps = Int(delta / 10)
                        track.lastTrackpadX += CGFloat(steps) * 10
                        onEvent?(.cursorMove(steps: steps))
                    }
                    activeTouches[touch] = track
                }
            case .backspace:
                if dx <= -36 && !track.backspaceSwipedLeft {
                    track.backspaceSwipedLeft = true
                    cancelLongPress(for: touch)
                    stopRepeatDelete()
                    activeTouches[touch] = track
                    onEvent?(.backspaceSwipeClear)
                }
            default:
                break
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { finishTouch(touch, commit: true) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { finishTouch(touch, commit: false) }
    }

    /// 键盘隐藏或切面板时强制清理全部按压态、连删定时器与气泡，彻底杜绝再次打开键盘时按键粘滞。
    func resetTransientTouches() {
        for (_, work) in longPressWorkItems {
            work.cancel()
        }
        longPressWorkItems.removeAll()
        stopRepeatDelete()
        for (_, track) in activeTouches {
            keyViews[track.keyID]?.setPressed(false)
            keyViews[track.keyID]?.setTrackpadVisualActive(false)
        }
        activeTouches.removeAll()
        popupView.hide()
    }

    private func finishTouch(_ touch: UITouch, commit: Bool) {
        cancelLongPress(for: touch)
        guard let track = activeTouches.removeValue(forKey: touch) else { return }
        keyViews[track.keyID]?.setPressed(false)
        if track.trackpadActive { keyViews[track.keyID]?.setTrackpadVisualActive(false) }

        if let model = keyModels.first(where: { $0.id == track.keyID }) {
            if case .backspace = model.kind { stopRepeatDelete() }
            if commit { commitModel(model, track: track) }
        }
        if activeTouches.isEmpty {
            if commit {
                popupView.scheduleHide()
            } else {
                popupView.hide()
            }
        }
    }

    private func flushPreviousDigits(excluding newTouch: UITouch) {
        let toFlush = activeTouches
            .filter { $0.key != newTouch }
            .sorted { $0.value.startTime < $1.value.startTime }
        for (t, track) in toFlush {
            guard let model = keyModels.first(where: { $0.id == track.keyID }) else { continue }
            let shouldFlush: Bool
            switch model.kind {
            case .digit, .clearOrComma, .separatorOrPunct:
                shouldFlush = !track.longPressTriggered
            case .space:
                shouldFlush = !track.longPressTriggered && !track.trackpadActive
            default:
                shouldFlush = false
            }
            if shouldFlush {
                cancelLongPress(for: t)
                activeTouches.removeValue(forKey: t)
                keyViews[track.keyID]?.setPressed(false)
                commitModel(model, track: track)
            }
        }
    }

    private func commitModel(_ model: T9KeyModel, track: ActiveTouch) {
        switch model.kind {
        case .digit(let d, _):
            if track.longPressTriggered {
                onEvent?(.insertSymbol(String(d)))
            } else {
                onEvent?(.digit(d))
            }
        case .separatorOrPunct:
            if isComposing {
                onEvent?(.segmentSeparator)
            } else {
                onEvent?(.insertSymbol("@"))
            }
        case .mode123:
            onEvent?(.switchToNumberPad)
        case .globe:
            onEvent?(.nextKeyboard)
        case .langToggle:
            onEvent?(.toggleLanguage)
        case .space:
            if !track.trackpadActive { onEvent?(.spaceTap) }
        case .backspace:
            if !track.longPressTriggered && !track.backspaceSwipedLeft {
                onEvent?(.backspaceTap)
            }
        case .clearOrComma:
            if isComposing {
                onEvent?(.clearComposing)
            } else {
                onEvent?(.insertSymbol("，"))
            }
        case .returnKey:
            onEvent?(.returnKeyTap)
        }
    }

    private func scheduleLongPress(for touch: UITouch, model: T9KeyModel) {
        let delay: TimeInterval
        switch model.kind {
        case .backspace: delay = 0.34
        case .digit: delay = 0.42
        case .space:
            guard settings.spacebarTrackpadEnabled && !isComposing else { return }
            delay = 0.42
        default: return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, var track = self.activeTouches[touch], track.keyID == model.id else { return }
            track.longPressTriggered = true
            self.activeTouches[touch] = track
            switch model.kind {
            case .backspace:
                self.startRepeatDelete()
            case .space:
                track.trackpadActive = true
                self.activeTouches[touch] = track
                self.keyViews[track.keyID]?.setTrackpadVisualActive(true)
                KeyboardVibrator.shared.softTap()
                self.onEvent?(.cursorMove(steps: 0))
            default:
                break
            }
        }
        longPressWorkItems[touch] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelLongPress(for touch: UITouch) {
        longPressWorkItems.removeValue(forKey: touch)?.cancel()
    }

    private func startRepeatDelete() {
        stopRepeatDelete()
        repeatDeleteCount = 0
        onEvent?(.backspaceRepeat)
        // 与 26 键一致：Timer 注册到 .common mode，避免按住期间 tracking mode 下连删失效
        let timer = Timer(timeInterval: 0.085, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard self.repeatDeleteTimer === timer else {
                timer.invalidate()
                return
            }
            self.repeatDeleteCount += 1
            self.onEvent?(.backspaceRepeat)
            guard self.repeatDeleteTimer === timer else { return }
            // 连删 12 次后提速到 0.05s/次
            if self.repeatDeleteCount == 12 {
                timer.invalidate()
                let fast = Timer(timeInterval: 0.05, repeats: true) { [weak self] fastTimer in
                    guard let self, self.repeatDeleteTimer === fastTimer else {
                        fastTimer.invalidate()
                        return
                    }
                    self.onEvent?(.backspaceRepeat)
                }
                RunLoop.main.add(fast, forMode: .common)
                self.repeatDeleteTimer = fast
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeatDeleteTimer = timer
    }

    private func stopRepeatDelete() {
        repeatDeleteTimer?.invalidate()
        repeatDeleteTimer = nil
    }

    private func nearestKey(at point: CGPoint) -> T9KeyModel? {
        guard !keyModels.isEmpty else { return nil }
        if let exact = keyModels.first(where: { $0.rect.contains(point) }) {
            return exact
        }
        // 避开左侧音节滚动栏区域，对其余九宫格按键区执行无死区最近邻匹配，杜绝键缝漏按
        if leftScroll.frame.insetBy(dx: -1, dy: -1).contains(point) {
            return nil
        }
        guard gridHost.bounds.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        var best: T9KeyModel?
        var bestDist = CGFloat.infinity
        for m in keyModels {
            if case .globe = m.kind,
               !TouchHitboxSafetyPolicy.shouldAllowNearestFallback(
                    isProtectedKey: true,
                    pointInsideVisibleRect: m.rect.contains(point)
               ) {
                continue
            }
            let clampedX = min(max(point.x, m.rect.minX), m.rect.maxX)
            let clampedY = min(max(point.y, m.rect.minY), m.rect.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let cx = (point.x - m.rect.midX) * 0.15
            let cy = (point.y - m.rect.midY) * 0.15
            let d = dx * dx + dy * dy + cx * cx + cy * cy
            if d < bestDist {
                bestDist = d
                best = m
            }
        }
        return best
    }
}

private final class T9KeyCapView: UIView {
    var onAccessibilityActivate: (() -> Void)?

    private let bgView = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let iconView = UIImageView()

    private var theme: ResolvedTheme?
    private var isSpecial = false
    private var isAccent = false
    private var isSpaceKey = false
    private var trackpadActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = [.keyboardKey]
        bgView.layer.shadowOffset = CGSize(width: 0, height: 1)
        bgView.layer.shadowRadius = 0.6
        addSubview(bgView)

        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        addSubview(titleLabel)

        subtitleLabel.textAlignment = .center
        subtitleLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        addSubview(subtitleLabel)

        iconView.contentMode = .scaleAspectFit
        addSubview(iconView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func accessibilityActivate() -> Bool {
        guard let onAccessibilityActivate else { return false }
        onAccessibilityActivate()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bgView.frame = bounds
        if let theme {
            bgView.layer.shadowPath = UIBezierPath(roundedRect: bgView.bounds, cornerRadius: theme.keyCornerRadius).cgPath
        }
        if subtitleLabel.isHidden {
            titleLabel.frame = bounds.insetBy(dx: 4, dy: 2)
        } else {
            titleLabel.frame = CGRect(x: 4, y: 4, width: bounds.width - 8, height: bounds.height * 0.56)
            subtitleLabel.frame = CGRect(x: 4, y: bounds.height * 0.56, width: bounds.width - 8, height: bounds.height * 0.36)
        }
        iconView.frame = bounds.insetBy(dx: max(10, bounds.width * 0.28), dy: max(10, bounds.height * 0.28))
    }

    func configure(
        kind: T9KeyboardCanvasView.T9KeyModel.Kind,
        isSpecial: Bool,
        isAccent: Bool,
        theme: ResolvedTheme,
        isComposing: Bool,
        returnTitle: String,
        isPressed: Bool
    ) {
        self.theme = theme
        self.isSpecial = isSpecial
        self.isAccent = isAccent
        if case .space = kind {
            isSpaceKey = true
        } else {
            isSpaceKey = false
            trackpadActive = false
        }

        bgView.layer.cornerCurve = .continuous
        bgView.layer.cornerRadius = theme.keyCornerRadius
        bgView.layer.shadowColor = theme.keyShadowColor.cgColor
        bgView.layer.shadowOpacity = theme.keyShadowOpacity
        bgView.layer.shadowOffset = CGSize(width: 0, height: 1)
        bgView.layer.borderWidth = 0.5
        bgView.layer.borderColor = theme.keyBorder.withAlphaComponent(theme.preset.isDark ? 0.24 : 0.32).cgColor

        iconView.isHidden = true
        titleLabel.isHidden = false
        subtitleLabel.isHidden = true

        switch kind {
        case .digit(let d, let letters):
            titleLabel.text = letters
            titleLabel.font = .systemFont(ofSize: 16.5, weight: theme.boldKeyLabel ? .bold : .medium)
            titleLabel.textColor = theme.keyText
            subtitleLabel.text = String(d)
            subtitleLabel.textColor = theme.keyHintText
            subtitleLabel.isHidden = false
            accessibilityLabel = "数字 \(d)，字母 \(letters)"
            accessibilityHint = "轻点输入九宫格数字 \(d)，长按输入数字 \(d)"
        case .separatorOrPunct:
            titleLabel.text = isComposing ? "分词" : "@"
            titleLabel.font = .systemFont(ofSize: 15.5, weight: .semibold)
            titleLabel.textColor = theme.keyText
            subtitleLabel.text = isComposing ? "'" : "符号"
            subtitleLabel.textColor = theme.keyHintText
            subtitleLabel.isHidden = false
            accessibilityLabel = isComposing ? "分词" : "艾特符号"
            accessibilityHint = isComposing ? "轻点插入分词符" : "轻点输入 @"
        case .mode123:
            titleLabel.text = "123"
            titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
            titleLabel.textColor = theme.keyText
            accessibilityLabel = "数字面板"
            accessibilityHint = "轻点切换到数字与符号面板"
        case .globe:
            titleLabel.isHidden = true
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "globe")
            iconView.tintColor = theme.keyText
            accessibilityLabel = "切换输入法"
            accessibilityHint = "轻点切换下一输入法"
        case .langToggle:
            titleLabel.text = "中/英"
            titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
            titleLabel.textColor = theme.keyText
            accessibilityLabel = "中英文切换"
            accessibilityHint = "轻点切换中文或英文输入"
        case .space:
            titleLabel.text = "灵犀 · 九键"
            titleLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
            titleLabel.textColor = theme.keyHintText
            accessibilityLabel = "空格"
            accessibilityHint = "轻点输入空格，长按左右滑动可移动光标"
        case .backspace:
            titleLabel.isHidden = true
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "delete.left")
            iconView.tintColor = theme.keyText
            accessibilityLabel = "删除"
            accessibilityHint = "轻点删除前一个字符"
        case .clearOrComma:
            titleLabel.text = isComposing ? "重输" : "，。"
            titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
            titleLabel.textColor = theme.keyText
            accessibilityLabel = isComposing ? "重输" : "逗号句号"
            accessibilityHint = isComposing ? "轻点清空当前拼音" : "轻点输入逗号，长按切换常用标点"
        case .returnKey:
            titleLabel.text = returnTitle
            titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
            titleLabel.textColor = isAccent ? theme.accentText : theme.keyText
            accessibilityLabel = returnTitle
            accessibilityHint = "轻点执行\(returnTitle)"
        }
        if isSpaceKey { applySpaceTitle() }
        setPressed(isPressed)
        setNeedsLayout()
    }

    func setPressed(_ pressed: Bool) {
        guard let theme else { return }
        // 与 26 键画布一致：按下微移 +1pt 并收起阴影，形成统一的“压实”反馈
        bgView.transform = pressed ? CGAffineTransform(translationX: 0, y: 1) : .identity
        bgView.layer.shadowRadius = pressed ? 0 : 0.6
        if isAccent {
            bgView.backgroundColor = pressed ? theme.accentPressedFill : theme.accentFill
        } else if isSpecial {
            bgView.backgroundColor = pressed ? theme.specialKeyPressedFill : theme.specialKeyFill
        } else {
            bgView.backgroundColor = pressed ? theme.keyPressedFill : theme.keyFill
        }
    }

    /// 九宫格空格触控板激活时的视觉提示（与 26 键一致：文案变为「◀ 移动光标 ▶」并高亮）。
    func setTrackpadVisualActive(_ active: Bool) {
        guard isSpaceKey else { return }
        trackpadActive = active
        applySpaceTitle()
    }

    private func applySpaceTitle() {
        guard let theme, isSpaceKey else { return }
        if trackpadActive {
            titleLabel.text = "◀ 移动光标 ▶"
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
            titleLabel.textColor = theme.candidateHighlight
        } else {
            titleLabel.text = "灵犀 · 九键"
            titleLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
            titleLabel.textColor = theme.keyHintText
        }
    }
}
