import Photos
import UIKit

extension KeyboardViewController {
    // MARK: - 键盘内自动截屏监听（PHPhotoLibraryChangeObserver + 剪贴板图片变更）与键盘内语音/识图入口

    func registerPhotoScreenshotObserverIfNeeded() {
        let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard st == .authorized || st == .limited else { return }
        // 在后台线程执行 PHAsset 查询，绝不阻塞键盘启动主线程
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 1
        opts.predicate = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        let latestID = PHAsset.fetchAssets(with: .image, options: opts).firstObject?.localIdentifier
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hasFullAccess, !self.isObservingPhotoLibrary else { return }
            if let latestID {
                self.lastHandledScreenshotAssetID = latestID
            }
            PHPhotoLibrary.shared().register(self)
            self.isObservingPhotoLibrary = true
        }
    }

    func checkPasteboardScreenshotOnAppearIfNeeded() {
        // 仅在用户主动触发截屏识图或显式开启「新截屏自动识图」时才读取剪贴板图片，
        // 避免每次打开键盘主动访问 pb.image 触发 iOS「允许粘贴」系统弹窗与主线程大图解码 Jetsam 闪退！
        let shouldAutoOpen = awaitingShortcutScreenshot || settings.autoAnalyzeNewScreenshot
        guard hasFullAccess, shouldAutoOpen, !isSecureField, !settings.incognitoModeEnabled else { return }
        let pb = UIPasteboard.general
        guard pb.hasImages else { return }
        let count = pb.changeCount
        guard count != lastHandledPasteboardImageChangeCount else { return }
        lastHandledPasteboardImageChangeCount = count
        awaitingShortcutScreenshot = false
        let pasteInput = ScreenshotImageHelper.readPasteboardImageInputOnMain()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let (img, jpeg) = ScreenshotImageHelper.prepareLowMemoryScreenshot(
                rawData: pasteInput.rawData,
                fallbackImage: pasteInput.fallbackImage,
                maxDimension: 768,
                quality: 0.68
            ) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isSecureField, !self.settings.incognitoModeEnabled else { return }
                self.pendingDetectedScreenshot = nil
                self.switchToPanel(.screenshot, autoPrepareScreenshot: false)
                self.screenshotPanel.presentDetectedScreenshot(
                    image: img,
                    jpegData: jpeg,
                    sourceLabel: "剪贴板截屏 · 传完静默清空",
                    assetID: nil,
                    fromPasteboard: true,
                    theme: self.resolvedTheme,
                    settings: self.settings,
                    hasFullAccess: self.hasFullAccess,
                    autoStart: true
                )
            }
        }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.fetchLimit = 1
            opts.predicate = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            guard let latest = PHAsset.fetchAssets(with: .image, options: opts).firstObject,
                  let created = latest.creationDate,
                  Date().timeIntervalSince(created) <= 20 else {
                return
            }
            let assetID = latest.localIdentifier
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.hasFullAccess,
                      !self.isSecureField,
                      !self.settings.incognitoModeEnabled,
                      assetID != self.lastHandledScreenshotAssetID else { return }
                self.lastHandledScreenshotAssetID = assetID

                let req = PHImageRequestOptions()
                req.deliveryMode = .highQualityFormat
                req.isSynchronous = false
                req.isNetworkAccessAllowed = true
                req.resizeMode = .exact
                PHImageManager.default().requestImage(
                    for: latest,
                    targetSize: CGSize(width: 768, height: 768),
                    contentMode: .aspectFit,
                    options: req
                ) { [weak self] img, info in
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    guard !degraded, let self, let img else { return }
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        let prepared: (UIImage, Data)? = autoreleasepool {
                            guard let jpeg = ScreenshotImageHelper.prepareJPEGData(from: img, maxDimension: 768, quality: 0.68),
                                  let scaled = ImageDownsampler.downsample(data: jpeg, maxPixelSize: 768) else { return nil }
                            return (scaled, jpeg)
                        }
                        guard let (scaledImg, jpeg) = prepared else { return }
                        DispatchQueue.main.async {
                            guard let self, !self.isSecureField, !self.settings.incognitoModeEnabled else { return }
                            if self.settings.autoAnalyzeNewScreenshot {
                                self.pendingDetectedScreenshot = nil
                                self.switchToPanel(.screenshot, autoPrepareScreenshot: false)
                                self.screenshotPanel.presentDetectedScreenshot(
                                    image: scaledImg,
                                    jpegData: jpeg,
                                    sourceLabel: "刚刚捕获的新截屏",
                                    assetID: assetID,
                                    fromPasteboard: false,
                                    theme: self.resolvedTheme,
                                    settings: self.settings,
                                    hasFullAccess: self.hasFullAccess,
                                    autoStart: true
                                )
                            } else {
                                // 关键改进：截屏后绝不强行劫持键盘，更绝不自动弹删除确认框！仅在顶栏温和提示，想识图点一下就行
                                self.pendingDetectedScreenshot = PendingDetectedScreenshot(
                                    image: scaledImg,
                                    jpegData: jpeg,
                                    sourceLabel: "刚刚捕获的新截屏",
                                    assetID: assetID,
                                    fromPasteboard: false,
                                    detectedAt: Date()
                                )
                                self.refreshToolbar()
                            }
                        }
                    }
                }
            }
        }
    }

    func openHostScreenshotWorkbench(deleteAssetID: String? = nil) {
        let urlStr: String
        if let assetID = deleteAssetID, !assetID.isEmpty,
           let encoded = assetID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            urlStr = "lingxi://screenshot-ai?deleteId=\(encoded)"
        } else {
            urlStr = "lingxi://screenshot-ai?auto=1"
        }
        guard let url = URL(string: urlStr) else { return }
        openURLFromExtension(url) { _ in }
    }

    func triggerAutoScreenshotShortcut() {
        // 不再跳转用户尚未安装的苹果快捷指令（避免提示「没有这个命令」），改为直接在键盘内读取最新截屏或打开选图工作台
        openHostScreenshotWorkbench(deleteAssetID: nil)
    }

    func handleOpenScreenshotAI() {
        commitRawIfNeeded()
        // 截图面板会接管当前输入并丢弃组合态；旧候选学习撤销与宿主插入撤销也必须跨过这个边界。
        lastSelectionUndo = nil
        clearUndoBuffer()
        if !AppGroup.isAvailable && hasFullAccess {
            _ = tryImportBridgeTokenFromPasteboardIfPresent()
        }
        // 彻底留在键盘内完成截屏预览、AI 识图、自动删图与插入上屏，绝不强跳主 App！
        switchToPanel(activePanel == .screenshot ? .letters : .screenshot)
    }

    func openHostPermissionsCenter(completion: ((Bool) -> Void)? = nil) {
        if let url = URL(string: "lingxi://permissions") {
            openURLFromExtension(url) { [weak self] opened in
                if opened {
                    completion?(true)
                } else if let self, let sysURL = URL(string: "app-settings:") {
                    self.openURLFromExtension(sysURL) { sysOpened in
                        completion?(sysOpened)
                    }
                } else {
                    completion?(false)
                }
            }
        } else {
            completion?(false)
        }
    }

    func handleOpenInKeyboardVoicePanel() {
        commitRawIfNeeded()
        // 语音面板接管输入与双语实时转换，切入前废弃组合提交和宿主编辑留下的旧撤销入口。
        lastSelectionUndo = nil
        clearUndoBuffer()
        if !AppGroup.isAvailable && hasFullAccess {
            _ = tryImportBridgeTokenFromPasteboardIfPresent()
        }
        // 彻底留在键盘内完成语音识别与双语实时转换，绝不强跳主 App！
        switchToPanel(activePanel == .voice ? .letters : .voice)
    }

    func openHostVoiceWarmUp(completion: ((Bool) -> Void)? = nil) {
        guard let url = URL(string: "lingxi://voice-warmup") else {
            completion?(false)
            return
        }
        openURLFromExtension(url) { opened in
            completion?(opened)
        }
    }

    func openHostVoiceTranslator(mode: VoiceTranslateMode? = nil, completion: ((Bool) -> Void)? = nil) {
        var urlStr = "lingxi://voice-translate?autostart=1"
        if let mode {
            urlStr += "&mode=\(mode.rawValue)"
        }
        guard let url = URL(string: urlStr) else {
            completion?(false)
            return
        }
        openURLFromExtension(url) { opened in
            completion?(opened)
        }
    }
}
