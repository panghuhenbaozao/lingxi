import SwiftUI
import UIKit

// MARK: - L2 工具子页 1：跨屏剪贴板接力 (6 位码)

struct CrossDeviceRelaySubView: View {
    @EnvironmentObject private var appState: AppState
    @State private var relayConfig: ClipboardRelayConfig = ClipboardRelayConfig()  // 真实配置在 onAppear 读取
    @State private var relayToast: String?
    @State private var isPushing = false
    @State private var isPulling = false
    @FocusState private var codeFocused: Bool

    private var isRelaying: Bool { isPushing || isPulling }

    private var isCodeValid: Bool {
        relayConfig.pairCode.count == 6 && !relayConfig.pairCode.contains(where: { !$0.isNumber })
    }

    private var dashboardURL: String {
        "\(appState.cloudConfig.normalizedBaseURL)/dashboard"
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    LXIconTile(icon: "laptopcomputer.and.iphone", size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("电脑和手机互传文字")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(Design.Palette.ink))
                        Text("两边输入同一个 6 位码即可，无需登录。身份证、银行卡、密码会被自动拦截。")
                            .font(.caption)
                            .foregroundStyle(Color(Design.Palette.stone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                HStack(spacing: 10) {
                    TextField("000000", text: $relayConfig.pairCode)
                        .keyboardType(.numberPad)
                        .focused($codeFocused)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .kerning(6)
                        .foregroundStyle(isCodeValid ? Color(Design.Palette.ink) : Color(Design.Palette.error))
                        .onChange(of: relayConfig.pairCode) { newValue in
                            let digits = String(newValue.filter(\.isNumber).prefix(6))
                            if digits != newValue { relayConfig.pairCode = digits }
                            if digits.count == 6 { relayConfig.save() }
                        }
                        .accessibilityLabel("6 位匹配码")

                    Spacer(minLength: 4)

                    Button {
                        UIPasteboard.general.string = relayConfig.pairCode
                        relayToast = "已复制匹配码"
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                    .disabled(!isCodeValid)
                    .accessibilityLabel("复制匹配码")

                    Button {
                        relayConfig.pairCode = ClipboardRelayService.generateSixDigitCode()
                        relayConfig.save()
                        relayToast = "已换成新的匹配码"
                    } label: {
                        Label("换码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(LXCapsuleButtonStyle(prominent: false))
                }
                .padding(.vertical, 4)
            } header: {
                Text("匹配码")
            } footer: {
                if !isCodeValid {
                    Text("匹配码需要是 6 位数字。")
                        .foregroundStyle(Color(Design.Palette.error))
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
                .disabled(isRelaying || !isCodeValid)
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
                    stepRow(2, "输入和手机上相同的 6 位匹配码")
                    stepRow(3, "手机点「发送」，或在电脑上发送后手机点「接收」")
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
                let item = try await ClipboardRelayService.shared.push(text: content, pairCode: relayConfig.pairCode)
                await MainActor.run {
                    isPushing = false
                    appState.refreshAll()
                    if let code = item.extractedCode {
                        relayToast = "已发送到匹配码 \(item.pairCode)（识别到验证码 \(code)）"
                    } else {
                        relayToast = "已发送到匹配码 \(item.pairCode)"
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
                let items = try await ClipboardRelayService.shared.pullLatest(pairCode: relayConfig.pairCode)
                await MainActor.run {
                    isPulling = false
                    appState.refreshAll()
                    if let first = items.first {
                        if first.contentText.hasPrefix(ClipboardRelayCrypto.prefix) {
                            relayToast = "收到加密剪贴板但 6 位匹配码不匹配，未能解密"
                        } else if appState.clipboardItems.contains(where: { $0.text == first.contentText }) {
                            relayToast = "已加入剪贴板记录，点记录可复制：「\(first.contentText.prefix(24))」"
                        } else {
                            relayToast = "已收到内容，但未保存在本机。请检查存储空间后重试接收。"
                        }
                    } else {
                        relayToast = "匹配码 \(relayConfig.pairCode) 上还没有内容"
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
