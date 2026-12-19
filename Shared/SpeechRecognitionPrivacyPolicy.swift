import Foundation

/// 语音识别端侧隐私策略（纯逻辑，不依赖 Speech / UIKit，可供主 App、键盘扩展与单元测试复用）：
/// - 设备支持本机离线语音模型时，始终强制 `requiresOnDeviceRecognition = true`，音频不出设备；
/// - 隐私护盾开启且没有离线模型时 fail closed（不创建 SFSpeech 请求，绝不把音频交给 Apple 在线识别）；
/// - 隐私护盾关闭且没有离线模型时才允许 Apple 在线识别，并给出明确披露文案。
enum SpeechRecognitionPrivacyPolicy {
    enum Decision: Equatable {
        case allowed(requiresOnDeviceRecognition: Bool)
        case blocked(reason: String)

        /// 允许识别时是否必须使用本机离线模型；被拦截时为 nil。
        var requiresOnDeviceRecognition: Bool? {
            if case .allowed(let value) = self { return value }
            return nil
        }

        /// 被拦截时的原因；允许识别时为 nil。
        var blockedReason: String? {
            if case .blocked(let reason) = self { return reason }
            return nil
        }
    }

    /// 隐私护盾开启且本机无离线语音模型时的拦截原因（中文用户可读）。
    static let blockedReasonNoOnDeviceModel = "未检测到本机离线语音模型，隐私护盾开启时不会把音频发送给 Apple 在线识别。请在系统设置下载离线语音模型或关闭隐私护盾后重试。"

    /// 隐私护盾关闭且本机无离线语音模型、改用 Apple 在线识别时的非阻塞披露文案。
    static let onlineFallbackDisclosure = "未检测到本机离线语音模型，隐私护盾已关闭：将使用 Apple 在线语音识别，音频会发送给 Apple 服务器处理。"

    static func decision(
        supportsOnDeviceRecognition: Bool,
        privacyShieldEnabled: Bool
    ) -> Decision {
        if supportsOnDeviceRecognition {
            return .allowed(requiresOnDeviceRecognition: true)
        }
        if privacyShieldEnabled {
            return .blocked(reason: blockedReasonNoOnDeviceModel)
        }
        return .allowed(requiresOnDeviceRecognition: false)
    }
}
