import SwiftUI
import UIKit

// MARK: - L2 工具子页 1：跨屏剪贴板接力 (高熵配对令牌 LXR2)

struct CrossDeviceRelaySubView: View {
    @EnvironmentObject private var appState: AppState
    @State private var relayConfig: ClipboardRelayConfig = ClipboardRelayConfig()  // 真实配置在 onAppear 读取
    @State private var relayToast: String?
    @State private var isPushing = false
    @State private var isPulling = false
    @FocusState private var codeFocused: Bool

    private var isRelaying: Bool { isPushing || isPulling }

    /// 只有高熵通道密钥有效时才允许云端接力；6 位码仅作显示与局域网互传，不能单独建立通道
    private var isCodeValid: Bool {
        relayConfig.pairCode.count == 6 && !relayConfig.pairCode.contains(where: { !$0.isNumber })
    }
    private var isTokenValid: Bool { relayConfig.hasValidChannelSecret && !relayConfig.pairingToken.isEmpty }

    private var dashboardURL: String {
        "\(appState.cloudConfig.normalizedBaseURL)/dashboard"
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "laptopcomputer.and.iphone", size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("跨屏剪贴板与电脑反向键盘")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("复制下方配对令牌到电脑浏览器，即可秒传文字或直接当外接键盘按 Enter 端到端加密打字，实时落入手机顶栏「落入光标」。全程强制加密，敏感证件号与密码自动拦截。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("配对码")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .frame(width: 52, alignment: .leading)
                        TextField("000000", text: $relayConfig.pairCode)
                            .keyboardType(.numberPad)
                            .focused($codeFocused)
                            .font(.title3.weight(.bold).monospaced())
                            .kerning(4)
                            .foregroundStyle(isCodeValid ? Color(Design.Palette.ink) : Color(Design.Palette.error))
                            .onChange(of: relayConfig.pairCode) { newValue in
                                let digits = String(newValue.filter(\.isNumber).prefix(6))
                                if digits != newValue { relayConfig.pairCode = digits }
                                if digits.count == 6 { relayConfig.save() }
                            }
                            .accessibilityLabel("配对码")

                        Button {
                            relayConfig.rotateChannel()
                            relayConfig.save()
                            relayToast = "已换成新的配对码与通道密钥"
                        } label: {
                            Label("换码", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("配对令牌（电脑端粘贴用）")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                        Text(relayConfig.pairingToken)
                            .font(.caption2.monospaced())
                            .foregroundStyle(Color(Design.Palette.charcoal))
                            .lineLimit(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
                        Button {
                            UIPasteboard.general.string = relayConfig.pairingToken
                            relayToast = "已复制配对令牌，粘贴到电脑浏览器即可配对"
                        } label: {
                            Label("复制配对令牌", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                        .disabled(!isTokenValid)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("配对令牌")
            } footer: {
                if !isCodeValid {
                    Text("配对码需要是 6 位数字。")
                        .foregroundStyle(Color(Design.Palette.error))
                } else if !isTokenValid {
                    Text("通道密钥缺失，请点「换码」重新生成配对令牌。")
                        .foregroundStyle(Color(Design.Palette.error))
                } else {
                    Text("配对令牌包含高熵通道密钥，仅保存在本机；请勿分享给他人。")
                }
            }

            Section {
                HStack(spacing: 10) {
                    Button {
                        pushClipboardToRelay()
                    } label: {
                        HStack(spacing: 6) {
                            if isPushing {
                                ProgressView().controlSize(.small).tint(Color.white)
                            } else {
                                Image(systemName: "arrow.up.circle.fill")
                            }
                            Text(isPushing ? "发送中…" : "发送本机剪贴板")
                        }
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: true, wide: true))

                    Button {
                        pullClipboardFromRelay()
                    } label: {
                        HStack(spacing: 6) {
                            if isPulling {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.circle")
                            }
                            Text(isPulling ? "接收中…" : "接收电脑内容")
                        }
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false, wide: true))
                }
                .disabled(isRelaying || !isTokenValid)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))

                LXToggleRow(
                    "打开「工具」页时自动接收",
                    subtitle: "内容保存到剪贴板记录，点按后复制，不覆盖系统剪贴板",
                    isOn: $relayConfig.autoRelayEnabled
                )
                .onChange(of: relayConfig.autoRelayEnabled) { _ in
                    relayConfig.save()
                }
            } header: {
                Text("传输")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(1, "在电脑浏览器打开下面的地址")
                    HStack(spacing: 8) {
                        Text(dashboardURL)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color(Design.Palette.charcoal))
                            .lineLimit(2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            UIPasteboard.general.string = dashboardURL
                            relayToast = "已复制控制台地址"
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                        .accessibilityLabel("复制控制台地址")
                    }
                    .padding(10)
                    .background(Color(Design.Palette.surface), in: RoundedRectangle(cornerRadius: Design.Radius.input, style: .continuous))
                    stepRow(2, "在「跨屏剪贴板」粘贴手机上复制的配对令牌（LXR2 开头）")
                    stepRow(3, "用「电脑反向键盘」按 Enter 直接加密推送，或在手机点「接收」后在键盘顶栏点「落入光标」一键上屏")
                }
                .padding(.vertical, 4)
            } header: {
                Text("电脑端怎么用")
            }
        }
        .navigationTitle("跨屏剪贴板接力")
        .navigationBarTitleDisplayMode(.inline)
        .lxToast($relayToast)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { codeFocused = false }
            }
        }
        .onAppear { relayConfig = ClipboardRelayConfig.load() }
    }

    private func stepRow(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(Color(Design.Palette.accent))
                .frame(width: 22, height: 22)
                .background(Color(Design.Palette.accentSoft), in: Circle())
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color(Design.Palette.charcoal))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func pushClipboardToRelay() {
        if ConcealedPasteboard.isConcealed() {
            relayToast = "检测到保险箱受保护剪贴板，已拦截跨屏上传"
            return
        }
        let content = ConcealedPasteboard.readNonConcealedStringForUserPaste() ?? appState.clipboardItems.first?.text ?? ""
        guard !content.isEmpty else {
            relayToast = "本机剪贴板是空的，先复制一段内容"
            return
        }
        isPushing = true
        relayConfig.save()
        Task {
            do {
                let item = try await ClipboardRelayService.shared.push(text: content, channelSecret: relayConfig.channelSecret)
                await MainActor.run {
                    isPushing = false
                    appState.refreshAll()
                    if let code = item.extractedCode {
                        relayToast = "已加密发送到配对通道 \(relayConfig.pairCode)（识别到验证码 \(code)）"
                    } else {
                        relayToast = "已加密发送到配对通道 \(relayConfig.pairCode)"
                    }
                }
            } catch {
                await MainActor.run {
                    isPushing = false
                    relayToast = "发送失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func pullClipboardFromRelay() {
        isPulling = true
        relayConfig.save()
        Task {
            do {
                let items = try await ClipboardRelayService.shared.pullLatest(channelSecret: relayConfig.channelSecret)
                await MainActor.run {
                    isPulling = false
                    appState.refreshAll()
                    if let first = items.first {
                        if appState.clipboardItems.contains(where: { $0.text == first.contentText }) {
                            relayToast = "已加入剪贴板记录，点记录可复制：「\(first.contentText.prefix(24))」"
                        } else {
                            relayToast = "已收到内容，但未保存在本机。请检查存储空间后重试接收。"
                        }
                    } else {
                        relayToast = "配对通道 \(relayConfig.pairCode) 上还没有内容"
                    }
                }
            } catch {
                await MainActor.run {
                    isPulling = false
                    relayToast = "接收失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
