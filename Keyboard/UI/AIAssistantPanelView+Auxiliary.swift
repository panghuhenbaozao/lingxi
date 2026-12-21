import UIKit

extension AIAssistantPanelView {
    // MARK: - 历史记录抽屉

    func toggleHistoryDrawer() {
        showingHistory.toggle()
        if showingHistory {
            setExpandedReadingHeight(true)
            rebuildHistoryList()
            outputTextView.isHidden = true
            sourceLabel.isHidden = true
            thoughtToggleButton.isHidden = true
            thoughtTextView.isHidden = true
            draftBar.isHidden = true
            refineScroll.isHidden = true
            historyScroll.isHidden = false
        } else {
            historyScroll.isHidden = true
            outputTextView.isHidden = false
            sourceLabel.isHidden = (sourceLabel.text ?? "").isEmpty
            thoughtToggleButton.isHidden = thinkingText.isEmpty
            refreshDraftBar()
            refreshRefineBarVisibility()
        }
        if let theme { applyTheme(theme) }
        setNeedsLayout()
    }

    func rebuildHistoryList() {
        historyStack.arrangedSubviews.forEach {
            historyStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let theme else { return }
        let items = AIRecentHistoryStore.load()

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center

        let titleLbl = UILabel()
        titleLbl.text = items.isEmpty ? "🕒 暂无 AI 回答历史" : "🕒 最近 AI 回答（共 \(items.count) 条 · 点卡片看全文）"
        titleLbl.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLbl.textColor = theme.keyHintText
        header.addArrangedSubview(titleLbl)

        if !items.isEmpty {
            let clearBtn = ActionClosureButton(type: .system)
            clearBtn.setTitle("清空", for: .normal)
            clearBtn.titleLabel?.font = .systemFont(ofSize: 11.5, weight: .semibold)
            clearBtn.setTitleColor(.systemRed, for: .normal)
            clearBtn.actionHandler = { [weak self] in
                AIRecentHistoryStore.clear()
                self?.rebuildHistoryList()
            }
            header.addArrangedSubview(clearBtn)
        }
        historyStack.addArrangedSubview(header)

        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"

        for item in items {
            let card = UIView()
            card.backgroundColor = theme.keyFill.withAlphaComponent(0.96)
            card.layer.cornerRadius = 11
            card.layer.cornerCurve = .continuous
            card.layer.borderWidth = 0.6
            card.layer.borderColor = theme.keyBorder.cgColor

            let inner = UIStackView()
            inner.axis = .vertical
            inner.spacing = 6
            inner.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
                inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
                inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
                inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            ])

            let topMeta = UIStackView()
            topMeta.axis = .horizontal
            topMeta.alignment = .center
            topMeta.spacing = 6

            let tagLbl = UILabel()
            tagLbl.text = "\(item.title) · \(fmt.string(from: item.createdAt))"
            tagLbl.font = .systemFont(ofSize: 11, weight: .bold)
            tagLbl.textColor = theme.candidateHighlight
            tagLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
            topMeta.addArrangedSubview(tagLbl)

            let copyCardBtn = ActionClosureButton(type: .system)
            copyCardBtn.setTitle("复制", for: .normal)
            copyCardBtn.titleLabel?.font = .systemFont(ofSize: 11.5, weight: .semibold)
            copyCardBtn.backgroundColor = theme.specialKeyFill
            copyCardBtn.setTitleColor(theme.keyText, for: .normal)
            copyCardBtn.layer.cornerRadius = 7
            copyCardBtn.contentEdgeInsets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
            copyCardBtn.actionHandler = { [weak self, weak copyCardBtn] in
                guard let self else { return }
                let context = self.clipboardPrivacyContextProvider?() ?? PrivacyContext(
                    isFullAccess: self.hasFullAccess,
                    isIncognito: LingxiSettings.load().incognitoModeEnabled,
                    isSecureField: true
                )
                guard PrivacyGate.enforce(.writeClipboard, in: context) else {
                    copyCardBtn?.setTitle("已拦截", for: .normal)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        copyCardBtn?.setTitle("复制", for: .normal)
                    }
                    return
                }
                UIPasteboard.general.string = item.output
                if PrivacyGate.enforce(.recordClipboardHistory, in: context) {
                    _ = ClipboardStore.record(item.output)
                }
                copyCardBtn?.setTitle("✓已复制", for: .normal)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    copyCardBtn?.setTitle("复制", for: .normal)
                }
            }
            topMeta.addArrangedSubview(copyCardBtn)

            let insertCardBtn = ActionClosureButton(type: .system)
            insertCardBtn.setTitle("插入", for: .normal)
            insertCardBtn.titleLabel?.font = .systemFont(ofSize: 11.5, weight: .bold)
            insertCardBtn.backgroundColor = theme.accentFill
            insertCardBtn.setTitleColor(theme.accentText, for: .normal)
            insertCardBtn.layer.cornerRadius = 7
            insertCardBtn.contentEdgeInsets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
            insertCardBtn.actionHandler = { [weak self] in
                guard let self else { return }
                let context = self.clipboardPrivacyContextProvider?() ?? PrivacyContext(isSecureField: true)
                guard !context.isSecureField else { return }
                self.onInsertText?(item.output)
            }
            topMeta.addArrangedSubview(insertCardBtn)
            inner.addArrangedSubview(topMeta)

            let previewBtn = ActionClosureButton(type: .custom)
            previewBtn.contentHorizontalAlignment = .leading
            previewBtn.titleLabel?.numberOfLines = 4
            previewBtn.titleLabel?.lineBreakMode = .byTruncatingTail
            let attr = NSMutableAttributedString()
            if !item.prompt.isEmpty {
                attr.append(NSAttributedString(
                    string: "问：\(item.prompt.prefix(36))\n",
                    attributes: [.font: UIFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: theme.keyHintText]
                ))
            }
            attr.append(NSAttributedString(
                string: item.output,
                attributes: [.font: UIFont.systemFont(ofSize: 13.5, weight: .regular), .foregroundColor: theme.keyText]
            ))
            previewBtn.setAttributedTitle(attr, for: .normal)
            previewBtn.actionHandler = { [weak self] in
                guard let self else { return }
                self.showingHistory = false
                self.historyScroll.isHidden = true
                self.outputTextView.isHidden = false
                if !item.prompt.isEmpty {
                    self.inputDraftText = item.prompt
                    self.refreshInputBoxDisplay()
                }
                self.generatedText = item.output
                self.clearIncompleteOutputFlag()
                self.outputTextView.text = item.output
                self.outputTextView.contentOffset = .zero
                self.resetSessionDrafts()
                self.setExpandedReadingHeight(true)
                if let t = self.theme { self.applyTheme(t) }
                self.updateActionButtonsEnabled()
            }
            inner.addArrangedSubview(previewBtn)

            historyStack.addArrangedSubview(card)
        }
        setNeedsLayout()
    }

    // MARK: - 权限与引导

    func refreshPermissionBarVisibility() {
        let config = AIConfig.load()
        if !hasFullAccess {
            permissionBar.isHidden = false
            permissionPrimaryButton.setTitle("🔓 一键前往开启完全访问权限", for: .normal)
            permissionSecondaryButton.isHidden = true
        } else if !config.isConfigured {
            permissionBar.isHidden = false
            permissionPrimaryButton.setTitle("⚡ 前往灵犀 App 配置 AI", for: .normal)
            permissionSecondaryButton.isHidden = AppGroup.isAvailable
            if !AppGroup.isAvailable {
                permissionSecondaryButton.setTitle("📋 导入同步口令", for: .normal)
            }
        } else if pendingDeleteScreenshotAssetID != nil {
            permissionBar.isHidden = false
            permissionPrimaryButton.setTitle("🗑️ 一键彻底删除已上传的原截屏", for: .normal)
            permissionSecondaryButton.isHidden = false
            permissionSecondaryButton.setTitle("暂不删", for: .normal)
        } else {
            permissionBar.isHidden = true
            permissionSecondaryButton.isHidden = true
        }
        setNeedsLayout()
    }

    func handlePermissionPrimaryTap() {
        if !hasFullAccess {
            onOpenFullAccessSettings? { [weak self] opened in
                guard let self else { return }
                if !opened {
                    self.outputTextView.text = "📱 iOS 限制无完全访问时自动跳转。\n请到桌面打开「设置」→「灵犀输入法」→「键盘」→ 打开「允许完全访问」，开启后切回即可正常使用 AI。"
                }
            }
        } else if !AIConfig.load().isConfigured {
            onOpenHostAppAI? { [weak self] opened in
                guard let self else { return }
                if !opened {
                    self.outputTextView.text = "✨ 请切到主屏幕打开「灵犀输入法 App → AI 智脑」填写 API Key；免费侧载填完后点「同步给键盘」再切回即可。"
                }
            }
        } else if let assetID = pendingDeleteScreenshotAssetID {
            pendingDeleteScreenshotAssetID = nil
            refreshPermissionBarVisibility()
            onOpenScreenshotWorkbench?(assetID)
        }
    }

    func handlePermissionSecondaryTap() {
        if pendingDeleteScreenshotAssetID != nil {
            pendingDeleteScreenshotAssetID = nil
            refreshPermissionBarVisibility()
            return
        }
        let ok = onImportBridgeToken?() ?? false
        if ok {
            let cfg = AIConfig.load()
            refreshAfterConfigChange(hasFullAccess: hasFullAccess)
            outputTextView.text = cfg.isConfigured
                ? "✓ 已导入 AI 配置（\(cfg.activeModelName)）！现在可直接在上方打字或粘贴提问。"
                : "✓ 已导入配置，请确认已在主 App「AI 智脑」填好 API Key 后再同步。"
        } else {
            outputTextView.text = "⚠️ 剪贴板中未检测到同步口令。请先在「灵犀 App → 助手 → 添加 AI 服务」点「同步给键盘」再回来点此按钮。"
        }
    }

    func showIdleGuidance() {
        let config = AIConfig.load()
        thoughtToggleButton.isHidden = true
        thoughtTextView.isHidden = true
        if !hasFullAccess {
            outputTextView.text = "⚠️ 未开启键盘「允许完全访问」权限，无法联网调用 AI。\n点下方按钮前往「设置 → 灵犀输入法 → 键盘」打开「允许完全访问」即可。"
        } else if !config.isConfigured {
            outputTextView.text = AppGroup.isAvailable
                ? "✨ 尚未填写 AI API Key。点下方按钮直达「灵犀 App → 助手 → 添加 AI 服务」填好即可使用。"
                : "✨ 免费侧载沙盒隔离：先在灵犀 App 的「配置交接」复制配置，再到键盘快捷设置接收并确认。"
        } else if !inputDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let shieldTag = config.privacyShieldEnabled ? " · 🛡️ 文字脱敏已开启" : ""
            outputTextView.text = "✓ 已就绪（\(config.activeServiceName) · \(config.activeModelName)\(shieldTag)）\n点「发送」直接问 AI，或点上方技能胶囊一键生成。"
        } else {
            let shieldLine = config.privacyShieldEnabled ? "\n• 🛡️ AI 文字脱敏护盾已开启：文字提示词与系统上下文发往模型前本机自动脱敏（图片/音频需另行确认）" : ""
            outputTextView.text = "✓ 已就绪（\(config.activeServiceName) · \(config.activeModelName)）\n• 点上方输入框可直接打字问 AI，或点「粘贴」放入内容\n• 回答正文支持长按自由选词复制，也支持一键「复制 / 插入」\n• 点右侧「历史」可随时翻阅历史回答并自动拉高阅读空间\(shieldLine)"
        }
        refreshPermissionBarVisibility()
        updateActionButtonsEnabled()
    }
}
