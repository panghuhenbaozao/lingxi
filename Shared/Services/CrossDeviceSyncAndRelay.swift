import CryptoKit
import Darwin
import Foundation
import NaturalLanguage
import Network

// MARK: - 0. 第一部分：同步层可插拔三实现运行时路由器 (LocalNoop | LAN 局域网 | E2EE Cloud)

public enum SyncTransportMode: String, Codable, CaseIterable, Identifiable {
    case localNoop = "local_noop"
    case lan = "lan_p2p"
    case e2eeCloud = "e2ee_cloud"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localNoop: return "LocalNoop · 默认纯离线"
        case .lan: return "LAN · 局域网双机直连 (M2)"
        case .e2eeCloud: return "E2EE Cloud · 内容加密云同步 (M3)"
        }
    }

    public var subtitle: String {
        switch self {
        case .localNoop:
            return "零网络请求，所有数据 100% 留存本机 App Group 加密容器"
        case .lan:
            return "同 Wi-Fi 双机通过 NWListener + 6 位配对码 ChaCha20-Poly1305 直连互导"
        case .e2eeCloud:
            return "端侧 LXE2 内容加密封装（客户端持有主密钥，缺少密钥时拒绝上传），支持官方云与自托管"
        }
    }

    public var iconName: String {
        switch self {
        case .localNoop: return "lock.shield"
        case .lan: return "wifi.router"
        case .e2eeCloud: return "icloud.and.arrow.up"
        }
    }
}

public enum OpenCorePlanTier: String, Codable, CaseIterable, Identifiable {
    case free = "free"
    case selfHosted = "self_hosted"
    case pro = "pro"
    case enterprise = "enterprise"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .free: return "Community Free · 永久免费开源版"
        case .selfHosted: return "Self-Hosted · 极客自托管版"
        case .pro: return "Lingxi Pro · 内容加密云端增强版"
        case .enterprise: return "Enterprise B2B · 企业画像授权版"
        }
    }

    public var badgeText: String {
        switch self {
        case .free: return "MIT 永久免费"
        case .selfHosted: return "自建服务端"
        case .pro: return "Pro 订阅"
        case .enterprise: return "B2B 商业授权"
        }
    }

    public var summary: String {
        switch self {
        case .free:
            return "全拼/双拼/五笔/九键、39.6万词库、滑行输入、加密备份、局域网同步 100% 完整开放，零功能阉割。"
        case .selfHosted:
            return "同步协议完全公开，支持 Docker / Python 一键自建 Server，无限设备 E2EE 同步与私有 Web 控制台。"
        case .pro:
            return "官方托管高可用 E2EE 内容加密云同步、跨屏实时剪贴板秒传、多端实时打字习惯画像与 AI 调优。"
        case .enterprise:
            return "面向 B 端客户签发 lxb_live_... 凭证，经用户显式授权后查询脱敏群体打字画像，含 180 天不可变审计。"
        }
    }
}

// MARK: - 1. 跨设备实时剪贴板接力 (6 位匹配码免登录秒传，对标微信输入法跨屏剪贴板)

public struct RelayedClipboardItem: Codable, Equatable, Identifiable {
    public let id: Int
    /// 客户端生成的 32 位小写十六进制随机 ID，参与 LXRL2 AAD 绑定。
    public let itemId: String
    /// 服务端只存储/转发的 `LXRL2:` AES-256-GCM 密文（含 12 字节 nonce 与 16 字节 tag）。
    public let ciphertext: String
    public let senderDevice: String
    public let createdAt: Int
    public let expiresAt: Int
    /// 以下字段仅在客户端解密后填充，不参与服务端传输。
    public let contentText: String
    public let category: String
    public let extractedCode: String?

    public init(
        id: Int,
        itemId: String,
        ciphertext: String,
        senderDevice: String,
        createdAt: Int,
        expiresAt: Int,
        contentText: String = "",
        category: String = "text",
        extractedCode: String? = nil
    ) {
        self.id = id
        self.itemId = itemId
        self.ciphertext = ciphertext
        self.senderDevice = senderDevice
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.contentText = contentText
        self.category = category
        self.extractedCode = extractedCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        itemId = try c.decodeIfPresent(String.self, forKey: .itemId) ?? ""
        ciphertext = try c.decodeIfPresent(String.self, forKey: .ciphertext) ?? ""
        senderDevice = try c.decodeIfPresent(String.self, forKey: .senderDevice) ?? ""
        createdAt = try c.decodeIfPresent(Int.self, forKey: .createdAt) ?? Int(Date().timeIntervalSince1970)
        expiresAt = try c.decodeIfPresent(Int.self, forKey: .expiresAt) ?? 0
        contentText = try c.decodeIfPresent(String.self, forKey: .contentText) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "text"
        extractedCode = try c.decodeIfPresent(String.self, forKey: .extractedCode)
    }
}

/// 灵犀 8.0 · 电脑浏览器 E2EE 反向键盘信封协议（嵌套在 `LXRL2:` 端到端加密载荷内部，云端零明文）。
public enum ReverseKeyboardEnvelope {
    public static let prefix = "LXKB1:"
    public static let deviceLabel = "⌨️ 电脑反向键盘"

    public static func wrap(_ text: String) -> String {
        guard !text.hasPrefix(prefix) else { return text }
        return prefix + text
    }

    public static func unwrap(_ raw: String) -> (text: String, isReverseKeyboard: Bool) {
        guard raw.hasPrefix(prefix) else { return (raw, false) }
        return (String(raw.dropFirst(prefix.count)), true)
    }
}

/// 跨屏剪贴板 v2 端到端加密信封（高熵 32 字节通道密钥 + HKDF-SHA256 + AES-256-GCM + AAD 绑定；强制加密，无明文回退）
public enum ClipboardRelayCrypto {
    public static let prefix = "LXRL2:"
    public static let pairingTokenPrefix = "LXR2"
    public static let channelDomain = "lingxi-relay-channel.v2|"
    public static let aadPrefix = "LXRL2-AAD|v2"
    public static let hkdfSaltText = "lingxi-relay-kdf-salt.v2"
    public static let hkdfInfoText = "lingxi-relay-aes256gcm.v2"
    public static let channelSecretBytes = 32
    public static let maxPlaintextBytes = 8192
    public static let maxCiphertextChars = 16384
    public static let defaultTTLSeconds = 600

    public enum RelayCryptoError: Error, Equatable {
        case invalidSecret
        case invalidBinding
        case plaintextTooLarge
        case sealFailed
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ text: String) -> Data? {
        guard !text.isEmpty else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let remainder = text.count % 4
        if remainder == 1 { return nil }
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: padded), base64URLEncode(data) == text else { return nil }
        return data
    }

    /// 生成 32 字节高熵通道密钥（base64url 无填充，43 字符）
    public static func generateChannelSecret() -> String {
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        return base64URLEncode(data)
    }

    public static func isValidChannelSecret(_ secret: String) -> Bool {
        guard let data = base64URLDecode(secret), data.count == channelSecretBytes else { return false }
        return true
    }

    /// 生成 16 字节随机 itemId（32 位小写十六进制）
    public static func generateItemId() -> String {
        let key = SymmetricKey(size: .bits128)
        let bytes = key.withUnsafeBytes { Data($0) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func isValidItemId(_ itemId: String) -> Bool {
        guard itemId.utf8.count == 32 else { return false }
        return itemId.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func isValidSenderDevice(_ senderDevice: String) -> Bool {
        guard !senderDevice.isEmpty, senderDevice.count <= 64, !senderDevice.contains("|") else { return false }
        return !senderDevice.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public static func parsePairingToken(_ token: String) -> (pairCode: String, secret: String)? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.components(separatedBy: ".")
        guard parts.count == 3, parts[0] == pairingTokenPrefix,
              ClipboardRelayService.isValidPairCode(parts[1]),
              isValidChannelSecret(parts[2]) else { return nil }
        return (parts[1], parts[2])
    }

    public static func makePairingToken(pairCode: String, secret: String) -> String? {
        guard ClipboardRelayService.isValidPairCode(pairCode), isValidChannelSecret(secret) else { return nil }
        return "\(pairingTokenPrefix).\(pairCode).\(secret)"
    }

    /// channelId = base64url(SHA-256("lingxi-relay-channel.v2|" || secretRawBytes))
    public static func channelId(forSecret secret: String) -> String? {
        guard let secretBytes = base64URLDecode(secret), secretBytes.count == channelSecretBytes else { return nil }
        var input = Data(channelDomain.utf8)
        input.append(secretBytes)
        let digest = SHA256.hash(data: input)
        return base64URLEncode(Data(digest))
    }

    /// HKDF-SHA256(IKM=32 字节通道密钥, salt="lingxi-relay-kdf-salt.v2", info="lingxi-relay-aes256gcm.v2")
    public static func deriveKey(secret: String) -> SymmetricKey? {
        guard let secretBytes = base64URLDecode(secret), secretBytes.count == channelSecretBytes else { return nil }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secretBytes),
            salt: Data(hkdfSaltText.utf8),
            info: Data(hkdfInfoText.utf8),
            outputByteCount: 32
        )
    }

    /// AAD = "LXRL2-AAD|v2|ch=<channelId>|item=<itemId>|sender=<senderDevice>|exp=<expiresAt>"
    public static func buildAAD(channelId: String, itemId: String, senderDevice: String, expiresAt: Int) -> Data {
        Data("\(aadPrefix)|ch=\(channelId)|item=\(itemId)|sender=\(senderDevice)|exp=\(expiresAt)".utf8)
    }

    public static func seal(_ text: String, secret: String, itemId: String, senderDevice: String, expiresAt: Int) throws -> String {
        guard let channelId = channelId(forSecret: secret), let key = deriveKey(secret: secret) else {
            throw RelayCryptoError.invalidSecret
        }
        guard isValidItemId(itemId), isValidSenderDevice(senderDevice), expiresAt > 0 else {
            throw RelayCryptoError.invalidBinding
        }
        let plaintext = Data(text.utf8)
        guard plaintext.count <= maxPlaintextBytes else { throw RelayCryptoError.plaintextTooLarge }
        let aad = buildAAD(channelId: channelId, itemId: itemId, senderDevice: senderDevice, expiresAt: expiresAt)
        let nonce = AES.GCM.Nonce()
        guard let sealed = try? AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad),
              let combined = sealed.combined else {
            throw RelayCryptoError.sealFailed
        }
        return prefix + combined.base64EncodedString()
    }

    /// 解密并校验 LXRL2 密文与 AAD 绑定；任何失败返回 nil（绝不回退为明文）。
    public static func open(_ payload: String, secret: String, itemId: String, senderDevice: String, expiresAt: Int) -> String? {
        guard payload.hasPrefix(prefix),
              let channelId = channelId(forSecret: secret),
              let key = deriveKey(secret: secret),
              isValidItemId(itemId),
              isValidSenderDevice(senderDevice),
              expiresAt > 0 else { return nil }
        let b64 = String(payload.dropFirst(prefix.count))
        guard b64.utf8.count <= maxCiphertextChars,
              let raw = Data(base64Encoded: b64),
              raw.count >= 12 + 16 + 1,
              raw.count <= 12 + maxPlaintextBytes + 16,
              raw.base64EncodedString() == b64,
              let box = try? AES.GCM.SealedBox(combined: raw) else { return nil }
        let aad = buildAAD(channelId: channelId, itemId: itemId, senderDevice: senderDevice, expiresAt: expiresAt)
        guard let plain = try? AES.GCM.open(box, using: key, authenticating: aad),
              let text = String(data: plain, encoding: .utf8) else { return nil }
        return text
    }

    public static func openForImport(_ payload: String, secret: String, itemId: String, senderDevice: String, expiresAt: Int) -> String? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 128 * 1024,
              let text = open(trimmed, secret: secret, itemId: itemId, senderDevice: senderDevice, expiresAt: expiresAt),
              !text.hasPrefix(prefix),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.contains(SideloadConfigBridge.tokenPrefix),
              !text.contains(KeyboardConfigTransfer.receiptPrefix),
              !ClipboardClassifier.isSensitiveContent(text) else { return nil }
        return text
    }
}

public struct ClipboardRelayConfig: Codable, Equatable {
    /// 旧版本所有用户共用的默认匹配码。所有没改过码的人都在同一个通道里，
    /// 会互相收到对方的剪贴板内容，因此读取时自动换成本机随机码。
    public static let legacySharedPairCode = "886699"

    /// 新安装默认生成随机匹配码，不再共用固定值（仅作显示/局域网互传配对码，绝不作为云端通道密钥）
    public var pairCode: String = ClipboardRelayService.generateSixDigitCode()
    /// 32 字节高熵通道密钥（base64url 无填充）；用于派生 channelId 与 AES-256-GCM 密钥
    public var channelSecret: String = ClipboardRelayCrypto.generateChannelSecret()
    public var autoRelayEnabled: Bool = true
    public var lastPulledID: Int = 0
    public var syncTransportMode: SyncTransportMode = .e2eeCloud
    public var planTier: OpenCorePlanTier = .free
    public var lanPeerHost: String = "127.0.0.1"
    public var lanPort: Int = 18787

    private static let fileName = "lingxi_relay_config.json"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pairCode = try c.decodeIfPresent(String.self, forKey: .pairCode) ?? ClipboardRelayService.generateSixDigitCode()
        channelSecret = try c.decodeIfPresent(String.self, forKey: .channelSecret) ?? ""
        autoRelayEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoRelayEnabled) ?? true
        lastPulledID = try c.decodeIfPresent(Int.self, forKey: .lastPulledID) ?? 0
        syncTransportMode = try c.decodeIfPresent(SyncTransportMode.self, forKey: .syncTransportMode) ?? .e2eeCloud
        planTier = try c.decodeIfPresent(OpenCorePlanTier.self, forKey: .planTier) ?? .free
        lanPeerHost = try c.decodeIfPresent(String.self, forKey: .lanPeerHost) ?? "127.0.0.1"
        lanPort = try c.decodeIfPresent(Int.self, forKey: .lanPort) ?? 18787
        // 旧版 relayEncryptEnabled 字段被忽略：v2 始终强制端到端加密，不存在明文回退。
    }

    /// 配对令牌：`LXR2.<pairCode>.<channelSecret>`；仅整串令牌可建立高熵通道，6 位码不能单独使用。
    public var pairingToken: String {
        ClipboardRelayCrypto.makePairingToken(pairCode: pairCode, secret: channelSecret) ?? ""
    }

    public var hasValidChannelSecret: Bool {
        ClipboardRelayCrypto.isValidChannelSecret(channelSecret)
    }

    /// 生成新的 6 位显示码与高熵通道密钥（旧令牌立即失效）
    public mutating func rotateChannel() {
        pairCode = ClipboardRelayService.generateSixDigitCode()
        channelSecret = ClipboardRelayCrypto.generateChannelSecret()
        lastPulledID = 0
    }

    public static func load() -> ClipboardRelayConfig {
        guard let stored = AppGroup.readJSON(ClipboardRelayConfig.self, from: fileName) else {
            // 首次使用：生成随机码与高熵通道密钥并立即保存，保证 App 与键盘读到同一配置
            let fresh = ClipboardRelayConfig()
            fresh.save()
            return fresh
        }
        var migrated = stored
        var changed = false
        if needsPrivatePairCode(migrated.pairCode) {
            migrated.pairCode = ClipboardRelayService.generateSixDigitCode()
            changed = true
        }
        if !migrated.hasValidChannelSecret {
            migrated.channelSecret = ClipboardRelayCrypto.generateChannelSecret()
            changed = true
        }
        if changed {
            migrated.lastPulledID = 0
            // 只有写入成功才以迁移结果为准（例如键盘未开完全访问时写不进共享目录）
            if migrated.save() { return migrated }
            // 写入失败但旧码是共用/无效码时必须返回内存迁移结果，绝不退回共用通道；
            // 仅通道密钥缺失时返回旧配置，由服务层 fail-closed 提示重新生成，避免每次读取换新密钥。
            if needsPrivatePairCode(stored.pairCode) { return migrated }
            return stored
        }
        return migrated
    }

    /// 空码或旧版共用码都需要换成本机私有码
    public static func needsPrivatePairCode(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return !ClipboardRelayService.isValidPairCode(trimmed) || trimmed == legacySharedPairCode
    }

    @discardableResult
    public func save() -> Bool {
        AppGroup.writeJSON(self, to: Self.fileName)
    }
}

public final class ClipboardRelayService {
    public static let shared = ClipboardRelayService()

    private let session: URLSession
    private let sseSession: URLSession

    public init(timeout: TimeInterval = 10) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 5
        self.session = URLSession(configuration: cfg)

        let sseCfg = URLSessionConfiguration.ephemeral
        sseCfg.timeoutIntervalForRequest = 35
        sseCfg.timeoutIntervalForResource = 90
        self.sseSession = URLSession(configuration: sseCfg)
    }

    /// 单元测试注入拦截会话，普通请求与 SSE 均不得绕过该会话。
    internal init(session: URLSession, sseSession: URLSession) {
        self.session = session
        self.sseSession = sseSession
    }

    private static func enforceRelayPrivacy() throws {
        guard PrivacyGate.enforce(.syncToCloud, in: PrivacyContext(
            isFullAccess: true,
            isIncognito: LingxiSettings.load().incognitoModeEnabled,
            isCloudSyncEnabled: true
        )) else {
            throw CloudBackendError.badRequest(PrivacyGate.message(for: .incognito))
        }
    }

    /// 生成随机 6 位数字跨屏匹配码
    public static func generateSixDigitCode() -> String {
        String(format: "%06d", Int.random(in: 100_000...999_999))
    }

    public static func isValidPairCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func importable(_ item: RelayedClipboardItem, secret: String) -> RelayedClipboardItem? {
        guard item.id > 0,
              let opened = ClipboardRelayCrypto.openForImport(
                  item.ciphertext,
                  secret: secret,
                  itemId: item.itemId,
                  senderDevice: item.senderDevice,
                  expiresAt: item.expiresAt
              ) else { return nil }
        let unwrapped = ReverseKeyboardEnvelope.unwrap(opened)
        let text = unwrapped.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !ClipboardClassifier.isSensitiveContent(text) else { return nil }
        let deviceLabel = unwrapped.isReverseKeyboard ? ReverseKeyboardEnvelope.deviceLabel : item.senderDevice
        return RelayedClipboardItem(
            id: item.id,
            itemId: item.itemId,
            ciphertext: item.ciphertext,
            senderDevice: deviceLabel,
            createdAt: item.createdAt,
            expiresAt: item.expiresAt,
            contentText: text,
            category: ClipboardClassifier.classify(text).rawValue,
            extractedCode: ClipboardClassifier.extractVerificationCode(from: text)
        )
    }

    /// 强制端到端加密秒传文本或验证码到高熵配对通道（无明文回退；端侧先过 L1 敏感形态拦截）
    @discardableResult
    public func push(text: String, channelSecret: String, senderDevice: String = "iPhone") async throws -> RelayedClipboardItem {
        try Self.enforceRelayPrivacy()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CloudBackendError.badRequest("要秒传的剪贴板内容不能为空")
        }
        guard !ClipboardClassifier.isSensitiveContent(trimmed) else {
            throw CloudBackendError.badRequest("L1 安全防线：检测到身份证号/银行卡/私钥/密码，已自动拦截跨屏传输")
        }
        let secret = channelSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClipboardRelayCrypto.isValidChannelSecret(secret) else {
            throw CloudBackendError.badRequest("配对令牌无效，请重新生成并配对")
        }
        let sender = senderDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClipboardRelayCrypto.isValidSenderDevice(sender) else {
            throw CloudBackendError.badRequest("发送设备名称无效")
        }
        let itemId = ClipboardRelayCrypto.generateItemId()
        let expiresAt = Int(Date().timeIntervalSince1970) + ClipboardRelayCrypto.defaultTTLSeconds
        let wireText: String
        do {
            wireText = try ClipboardRelayCrypto.seal(
                trimmed,
                secret: secret,
                itemId: itemId,
                senderDevice: sender,
                expiresAt: expiresAt
            )
        } catch ClipboardRelayCrypto.RelayCryptoError.plaintextTooLarge {
            throw CloudBackendError.badRequest("跨屏传输文本不得超过 8192 字节")
        } catch {
            throw CloudBackendError.badRequest("端到端加密失败，已取消发送")
        }

        let baseURL = CloudBackendConfig.load().normalizedBaseURL
        guard let url = URL(string: baseURL + "/api/v1/relay/clipboard") else {
            throw CloudBackendError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(secret, forHTTPHeaderField: "X-Relay-Channel-Secret")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "itemId": itemId,
            "ciphertext": wireText,
            "senderDevice": sender,
            "expiresAt": expiresAt
        ])

        try Self.enforceRelayPrivacy()
        NetworkAuditTracker.record(.relay)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudBackendError.serverError("跨屏秒传失败，请检查后端连接")
        }
        if http.statusCode == 401 {
            throw CloudBackendError.unauthorized("配对令牌无效或已失效，请重新生成并配对")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudBackendError.serverError("跨屏秒传失败，请检查后端连接")
        }
        let decodedItem = try JSONDecoder().decode(RelayedClipboardItem.self, from: data)
        let rawItem = RelayedClipboardItem(
            id: decodedItem.id,
            itemId: decodedItem.itemId,
            ciphertext: decodedItem.ciphertext,
            senderDevice: decodedItem.senderDevice,
            createdAt: decodedItem.createdAt,
            expiresAt: decodedItem.expiresAt
        )
        guard rawItem.itemId == itemId, rawItem.ciphertext == wireText,
              rawItem.senderDevice == sender, rawItem.expiresAt == expiresAt,
              let item = Self.importable(rawItem, secret: secret) else {
            throw CloudBackendError.badRequest("接力内容校验或解密失败，未保存")
        }
        let sourceTag = item.senderDevice == ReverseKeyboardEnvelope.deviceLabel
            ? ClipboardItem.reverseKeyboardSourceTag
            : nil
        _ = ClipboardStore.record(item.contentText, changeCount: nil, sourceTag: sourceTag)
        return item
    }

    /// 从高熵配对通道拉取跨端剪贴板/验证码（仅 LXRL2 密文，全部解密校验后写入本地 ClipboardStore）
    public func pullLatest(channelSecret: String) async throws -> [RelayedClipboardItem] {
        try Self.enforceRelayPrivacy()
        let secret = channelSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClipboardRelayCrypto.isValidChannelSecret(secret) else {
            throw CloudBackendError.badRequest("配对令牌无效，请重新生成并配对")
        }
        let baseURL = CloudBackendConfig.load().normalizedBaseURL
        guard let url = URL(string: baseURL + "/api/v1/relay/clipboard") else {
            throw CloudBackendError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(secret, forHTTPHeaderField: "X-Relay-Channel-Secret")
        try Self.enforceRelayPrivacy()
        NetworkAuditTracker.record(.relay)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudBackendError.serverError("拉取跨屏剪贴板失败")
        }
        if http.statusCode == 401 {
            throw CloudBackendError.unauthorized("配对令牌无效或已失效，请重新生成并配对")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudBackendError.serverError("拉取跨屏剪贴板失败")
        }
        struct Wrapper: Decodable {
            let items: [RelayedClipboardItem]
        }
        let wrapper = try JSONDecoder().decode(Wrapper.self, from: data)
        let decryptedItems = wrapper.items.compactMap { Self.importable($0, secret: secret) }.sorted { $0.id > $1.id }
        if !wrapper.items.isEmpty && decryptedItems.isEmpty {
            throw CloudBackendError.badRequest("接力内容校验或解密失败，未保存")
        }
        var relayCfg = ClipboardRelayConfig.load()
        guard relayCfg.channelSecret == secret else {
            throw CloudBackendError.badRequest("配对令牌已变化，未保存旧通道内容，请重新接收")
        }
        if let newest = decryptedItems.first {
            // 手动接收可恢复已删除的旧记录，但不能倒退实时接收游标。
            let sourceTag = newest.senderDevice == ReverseKeyboardEnvelope.deviceLabel
                ? ClipboardItem.reverseKeyboardSourceTag
                : nil
            guard ClipboardStore.record(newest.contentText, changeCount: nil, sourceTag: sourceTag) != nil else {
                throw CloudBackendError.serverError("已收到内容，但本机保存失败，请检查存储空间后重试")
            }
            if newest.id > relayCfg.lastPulledID {
                relayCfg.lastPulledID = newest.id
                relayCfg.save()
            }
        }
        return decryptedItems
    }

    /// 实时接收并保存到本地记录与顶栏待展示队列，不修改系统剪贴板（密钥仅走请求头，绝不进入 URL）。
    public func subscribeRealtimeStream(
        channelSecret: String,
        onUpdate: @escaping @MainActor ([RelayedClipboardItem]) -> Void
    ) -> Task<Void, Never> {
        let secret = channelSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let streamSession = self.sseSession
        return Task {
            while !Task.isCancelled && ClipboardRelayCrypto.isValidChannelSecret(secret) {
                // 每次重连重新裁决；无痕拒绝或用户关闭自动接力应立即终止任务，避免空转重连。
                do { try Self.enforceRelayPrivacy() } catch { return }
                let preflightCfg = ClipboardRelayConfig.load()
                guard preflightCfg.autoRelayEnabled, preflightCfg.channelSecret == secret else { return }
                let baseURL = CloudBackendConfig.load().normalizedBaseURL
                guard let url = URL(string: baseURL + "/api/v1/relay/stream") else {
                    break
                }
                var req = URLRequest(url: url)
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                req.setValue(secret, forHTTPHeaderField: "X-Relay-Channel-Secret")
                req.timeoutInterval = 30
                do {
                    NetworkAuditTracker.record(.relay)
                    let (bytes, resp) = try await streamSession.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        let codeStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        if codeStatus == 401 || codeStatus == 403 { return }
                        let waitSec: UInt64 = codeStatus == 429 ? 15 : 5
                        try? await Task.sleep(nanoseconds: waitSec * 1_000_000_000)
                        continue
                    }
                    struct SSEWrapper: Decodable { let items: [RelayedClipboardItem] }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        do { try Self.enforceRelayPrivacy() } catch { return }
                        guard line.hasPrefix("data:") else { continue }
                        let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        guard let data = jsonStr.data(using: .utf8),
                              let parsed = try? JSONDecoder().decode(SSEWrapper.self, from: data),
                              !parsed.items.isEmpty else { continue }

                        let opened = parsed.items.compactMap { Self.importable($0, secret: secret) }.sorted { $0.id > $1.id }
                        var relayCfg = ClipboardRelayConfig.load()
                        guard relayCfg.autoRelayEnabled, relayCfg.channelSecret == secret else { return }
                        if let newest = opened.first, newest.id > relayCfg.lastPulledID {
                            let sourceTag = newest.senderDevice == ReverseKeyboardEnvelope.deviceLabel
                                ? ClipboardItem.reverseKeyboardSourceTag
                                : nil
                            if ClipboardStore.record(newest.contentText, changeCount: nil, sourceTag: sourceTag) != nil {
                                relayCfg.lastPulledID = newest.id
                                relayCfg.save()
                                guard !Task.isCancelled else { return }
                                await onUpdate(opened)
                            }
                        }
                    }
                    // 兼容无服务器边缘节点（Cloudflare Worker 单次推流后即关闭 HTTP 200），休眠后再重连防止 429 风暴
                    if !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                    }
                } catch {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
        }
    }
}

// MARK: - 2. M2 局域网直连同步服务 (LANSyncService —— 基于 Network.framework NWListener/NWConnection + 6 位配对码加密)

/// 同步层三大可插拔实现之二：同 Wi-Fi 双机点对点加密互导（零云端依赖，学 Hamster 仓输入法，使用原生 Network 框架）。
public struct DiscoveredLANPeer: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let endpoint: NWEndpoint
}

public final class LANSyncService: SyncService {
    public static let shared = LANSyncService()

    private let stateLock = NSLock()
    private var _pairCode: String
    public var pairCode: String {
        get {
            stateLock.lock()
            let v = _pairCode
            stateLock.unlock()
            return v
        }
        set {
            stateLock.lock()
            _pairCode = newValue
            stateLock.unlock()
        }
    }
    public var hostEndpoint: String
    public var port: UInt16
    private var localVault: [String: [SyncChange]] = [:]
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var _isListening: Bool = false
    public var isListening: Bool {
        stateLock.lock()
        let v = _isListening
        stateLock.unlock()
        return v
    }
    private var _receivedPacketCount: Int = 0
    public var receivedPacketCount: Int {
        stateLock.lock()
        let v = _receivedPacketCount
        stateLock.unlock()
        return v
    }

    public init(pairCode: String = ClipboardRelayService.generateSixDigitCode(), hostEndpoint: String = "127.0.0.1", port: UInt16 = 18787) {
        self._pairCode = pairCode
        self.hostEndpoint = hostEndpoint
        self.port = port
    }

    /// 由指定 6 位配对码经 HKDF-SHA256 派生局域网会话密钥（ChaCha20-Poly1305 密封）
    public static func symmetricKey(forPairCode code: String) -> SymmetricKey {
        SyncCrypto.deriveSyncKey(from: Data(("lingxi-lan-pair.v1|" + code).utf8))
    }

    /// 由当前默认 6 位配对码经 HKDF-SHA256 派生局域网会话密钥（ChaCha20-Poly1305 密封）
    public var pairingSymmetricKey: SymmetricKey {
        Self.symmetricKey(forPairCode: pairCode)
    }

    /// 将同步批次用配对码派生的密钥加密为局域网传输帧
    public func encodeEncryptedFrame(_ changes: [SyncChange], pairCode overrideCode: String? = nil) throws -> Data {
        let plain = try JSONEncoder().encode(changes)
        let key = overrideCode.map(Self.symmetricKey(forPairCode:)) ?? pairingSymmetricKey
        return try SyncCrypto.sealChaChaPoly(plain, key: key)
    }

    /// 解密局域网对端发来的同步帧
    public func decodeEncryptedFrame(_ frame: Data, pairCode overrideCode: String? = nil) throws -> [SyncChange] {
        let key = overrideCode.map(Self.symmetricKey(forPairCode:)) ?? pairingSymmetricKey
        let plain = try SyncCrypto.openChaChaPoly(frame, key: key)
        return try JSONDecoder().decode([SyncChange].self, from: plain)
    }

    private final class LANCancelBridge {
        private let lock = NSLock()
        private var isCancelled = false
        private var onCancelHandler: (() -> Void)?

        func bind(_ handler: @escaping () -> Void) {
            lock.lock()
            if isCancelled {
                lock.unlock()
                handler()
                return
            }
            onCancelHandler = handler
            lock.unlock()
        }

        func trigger() {
            lock.lock()
            isCancelled = true
            let handler = onCancelHandler
            onCancelHandler = nil
            lock.unlock()
            handler?()
        }
    }

    private static let maxFrameBytes = 4 * 1024 * 1024

    /// 4 字节大端长度前缀封帧，避免 TCP 分包截断导致 ChaCha20-Poly1305 解密失败
    public static func wrapFramed(_ payload: Data) -> Data {
        var len = UInt32(payload.count).bigEndian
        var out = Data(bytes: &len, count: 4)
        out.append(payload)
        return out
    }

    /// 拆解 4 字节大端长度前缀帧（供测试与协议校验复用）
    public static func unwrapFramed(_ framed: Data) -> Data? {
        guard framed.count >= 4 else { return nil }
        let length = framed.prefix(4).withUnsafeBytes { Int(UInt32(bigEndian: $0.load(as: UInt32.self))) }
        guard length > 0, length <= maxFrameBytes, framed.count == 4 + length else { return nil }
        return Data(framed.dropFirst(4))
    }

    /// 获取本机 Wi-Fi (en0/en1) 的局域网 IPv4 地址，便于另一台设备直填
    public static func currentLocalWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let family = interface.ifa_addr?.pointee.sa_family
            if family == UInt8(AF_INET), let addr = interface.ifa_addr {
                let name = String(cString: interface.ifa_name)
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(interface.ifa_addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostBuffer)
                    if !ip.isEmpty && ip != "127.0.0.1" && !ip.hasPrefix("169.254.") {
                        if name == "en0" { return ip }
                        if fallback == nil && (name.hasPrefix("en") || name.hasPrefix("bridge")) {
                            fallback = ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return fallback
    }

    /// 扫描同一 Wi-Fi 下开启了「允许对方连接」的灵犀设备（Bonjour `_lingxi-sync._tcp`）
    public func startBrowsingPeers(onUpdate: @escaping ([DiscoveredLANPeer]) -> Void) {
        stopBrowsingPeers()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_lingxi-sync._tcp", domain: nil)
        let params = NWParameters.tcp
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { results, _ in
            let peers: [DiscoveredLANPeer] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredLANPeer(id: name, name: name, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name }
            DispatchQueue.main.async { onUpdate(peers) }
        }
        browser.start(queue: DispatchQueue(label: "com.lingxi.lan.browser"))
        self.browser = browser
    }

    public func stopBrowsingPeers() {
        browser?.cancel()
        browser = nil
    }

    private static func receiveExact(_ conn: NWConnection, count: Int, buffer: Data = Data(), completion: @escaping (Data?) -> Void) {
        if buffer.count >= count {
            completion(Data(buffer.prefix(count)))
            return
        }
        let remaining = count - buffer.count
        conn.receive(minimumIncompleteLength: 1, maximumLength: min(remaining, 65_536)) { chunk, _, isComplete, error in
            if error != nil {
                completion(nil)
                return
            }
            var next = buffer
            if let chunk, !chunk.isEmpty { next.append(chunk) }
            if next.count >= count {
                completion(Data(next.prefix(count)))
            } else if isComplete {
                completion(nil)
            } else {
                receiveExact(conn, count: count, buffer: next, completion: completion)
            }
        }
    }

    private static func receiveFramed(_ conn: NWConnection, completion: @escaping (Data?) -> Void) {
        receiveExact(conn, count: 4) { header in
            guard let header, header.count == 4 else { completion(nil); return }
            let length = header.withUnsafeBytes { Int(UInt32(bigEndian: $0.load(as: UInt32.self))) }
            guard length > 0, length <= maxFrameBytes else { completion(nil); return }
            receiveExact(conn, count: length, completion: completion)
        }
    }

    /// 启动局域网 NWListener 监听对端连接，并广播 Bonjour (_lingxi-sync._tcp) 服务实现双机双向 LWW 加密互导
    public func startListening() throws {
        guard PrivacyGate.enforce(
            .syncToCloud,
            in: PrivacyContext(
                isFullAccess: true,
                isIncognito: LingxiSettings.load().incognitoModeEnabled,
                isCloudSyncEnabled: true
            )
        ) else { return }
        stopListening()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let listenerPairCode = pairCode
        let listener = try NWListener(using: .tcp, on: nwPort)
        // 严禁把配对密钥明文广播到 Bonjour mDNS 名称中；仅广播非敏感设备短标识
        let deviceTag = String(SyncInfra.deviceIdentity().deviceID.prefix(6))
        listener.service = NWListener.Service(name: "Lingxi-\(deviceTag)", type: "_lingxi-sync._tcp")
        listener.newConnectionHandler = { [weak self] conn in
            let inboundQueue = DispatchQueue(label: "com.lingxi.lan.inbound.\(UUID().uuidString)")
            let inboundTimeout = DispatchWorkItem {
                conn.cancel()
            }
            inboundQueue.asyncAfter(deadline: .now() + 15, execute: inboundTimeout)
            conn.start(queue: inboundQueue)
            Self.receiveFramed(conn) { data in
                guard let self, let data, let incoming = try? self.decodeEncryptedFrame(data, pairCode: listenerPairCode) else {
                    inboundTimeout.cancel()
                    conn.cancel()
                    return
                }
                let ledgerStore = SyncLedgerStore()
                let source = SyncEngine.makeFullSyncSource()
                var ledger = ledgerStore.load()
                let deviceID = SyncInfra.deviceIdentity().deviceID
                _ = source.collectChanges(deviceID: deviceID, clock: .shared, ledger: &ledger)
                let outcome = LWWMergeEngine.merge(local: Array(ledger.records.values), remote: incoming)
                for c in outcome.toApply { LamportClock.shared.observe(remote: c.lamportTS) }
                _ = source.apply(outcome.toApply)
                var mergedLedger = ledger
                mergedLedger.records = Dictionary(uniqueKeysWithValues: outcome.merged.map { ($0.namespace.rawValue + "/" + $0.key, $0) })
                ledgerStore.save(mergedLedger)
                _ = self.applyToLocalBuffer(outcome.merged)
                self.stateLock.lock()
                self._receivedPacketCount += incoming.count
                self.stateLock.unlock()

                if let replyFrame = try? self.encodeEncryptedFrame(outcome.merged, pairCode: listenerPairCode) {
                    conn.send(content: Self.wrapFramed(replyFrame), completion: .contentProcessed { _ in
                        inboundTimeout.cancel()
                        conn.cancel()
                    })
                } else {
                    inboundTimeout.cancel()
                    conn.cancel()
                }
            }
        }
        listener.start(queue: DispatchQueue(label: "com.lingxi.lan.listener"))
        stateLock.lock()
        self.listener = listener
        self._isListening = true
        stateLock.unlock()
    }

    public func stopListening() {
        stateLock.lock()
        let active = listener
        listener = nil
        _isListening = false
        stateLock.unlock()
        active?.cancel()
    }

    /// 通过局域网 TCP 向对端主机真实双向交换 ChaCha20-Poly1305 长度前缀加密帧（带 10 秒超时与 LWW 合并，不可达时报错而非假成功）
    public func performPeerSync(peerHost: String, peerPort: UInt16, pairCode: String) async throws -> SyncRunReport {
        let cleanHost = peerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, let nwPort = NWEndpoint.Port(rawValue: peerPort) else {
            throw CloudBackendError.badRequest("请输入有效的局域网对端 IP 与端口")
        }
        self.hostEndpoint = cleanHost
        self.port = peerPort
        return try await performPeerSync(
            to: .hostPort(host: NWEndpoint.Host(cleanHost), port: nwPort),
            displayLabel: "\(cleanHost):\(peerPort)",
            pairCode: pairCode
        )
    }

    /// 通过 Bonjour 发现的 NWEndpoint 或手动地址与对端执行双向加密 LWW 同步
    public func performPeerSync(to endpoint: NWEndpoint, displayLabel: String, pairCode: String) async throws -> SyncRunReport {
        let sessionPairCode = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)

        let ledgerStore = SyncLedgerStore()
        let source = SyncEngine.makeFullSyncSource()
        var ledger = ledgerStore.load()
        let deviceID = SyncInfra.deviceIdentity().deviceID
        let localDelta = source.collectChanges(deviceID: deviceID, clock: .shared, ledger: &ledger)
        let localRecords = Array(ledger.records.values)
        let wireFrame = Self.wrapFramed(try encodeEncryptedFrame(localRecords, pairCode: sessionPairCode))
        let cancelBridge = LANCancelBridge()

        let replyChanges: [SyncChange] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "com.lingxi.lan.peer.\(UUID().uuidString)")
                let connection = NWConnection(to: endpoint, using: .tcp)
                let finishLock = NSLock()
                var finished = false
                var activeTimeout: DispatchWorkItem?

                func finish(_ result: Result<[SyncChange], Error>) {
                    finishLock.lock()
                    if finished {
                        finishLock.unlock()
                        return
                    }
                    finished = true
                    let work = activeTimeout
                    activeTimeout = nil
                    finishLock.unlock()
                    work?.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(with: result)
                }

                let scheduledTimeout = DispatchWorkItem {
                    finish(.failure(CloudBackendError.serverError("连接局域网对端超时（\(displayLabel)），请确认对端已开启监听且在同一 Wi-Fi")))
                }
                finishLock.lock()
                activeTimeout = scheduledTimeout
                finishLock.unlock()

                cancelBridge.bind {
                    finish(.failure(CancellationError()))
                }
                queue.asyncAfter(deadline: .now() + 10, execute: scheduledTimeout)

                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        connection.send(content: wireFrame, completion: .contentProcessed { sendErr in
                            if let sendErr {
                                finish(.failure(CloudBackendError.serverError("局域网发送失败：\(sendErr.localizedDescription)")))
                                return
                            }
                            Self.receiveFramed(connection) { replyData in
                                guard let self, let replyData else {
                                    finish(.failure(CloudBackendError.serverError("未收到对端回传帧（可能配对码不一致或对端已断开）")))
                                    return
                                }
                                do {
                                    let decoded = try self.decodeEncryptedFrame(replyData, pairCode: sessionPairCode)
                                    finish(.success(decoded))
                                } catch {
                                    finish(.failure(CloudBackendError.badRequest("对端加密帧解密失败，请核对两端 6 位配对码是否一致")))
                                }
                            }
                        })
                    case .failed(let err):
                        finish(.failure(CloudBackendError.serverError("无法连接局域网对端：\(err.localizedDescription)")))
                    case .cancelled:
                        finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            cancelBridge.trigger()
        }

        let outcome = LWWMergeEngine.merge(local: localRecords, remote: replyChanges)
        for c in outcome.toApply { LamportClock.shared.observe(remote: c.lamportTS) }
        let applied = source.apply(outcome.toApply)
        var newLedger = ledger
        newLedger.records = Dictionary(uniqueKeysWithValues: outcome.merged.map { ($0.namespace.rawValue + "/" + $0.key, $0) })
        ledgerStore.save(newLedger)
        let conflicts = applyToLocalBuffer(outcome.merged)
        return SyncRunReport(pushed: max(localDelta.count, localRecords.count), pulled: replyChanges.count, applied: applied, conflicts: conflicts.count)
    }

    @discardableResult
    public func applyToLocalBuffer(_ changes: [SyncChange]) -> [SyncConflict] {
        stateLock.lock()
        defer { stateLock.unlock() }
        var conflicts: [SyncConflict] = []
        for change in changes {
            var list = localVault[change.namespace.rawValue] ?? []
            if let idx = list.firstIndex(where: { $0.key == change.key }) {
                let existing = list[idx]
                if change.wins(over: existing) {
                    list[idx] = change
                } else if existing != change {
                    conflicts.append(SyncConflict(namespace: change.namespace, key: change.key, serverRecord: existing))
                }
            } else {
                list.append(change)
            }
            localVault[change.namespace.rawValue] = list
        }
        return conflicts
    }

    private func snapshotLocalVault(for namespaceKey: String) -> [SyncChange] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return localVault[namespaceKey] ?? []
    }

    public func pull(namespace: SyncNamespace, since: UInt64) async throws -> SyncPage {
        let snapshot = snapshotLocalVault(for: namespace.rawValue)
        let list = snapshot.filter { $0.lamportTS > since }
        let maxTS = list.map(\.lamportTS).max() ?? since
        return SyncPage(changes: list, nextCursor: maxTS, hasMore: false)
    }

    public func push(_ changes: [SyncChange]) async throws -> [SyncConflict] {
        // 先经过 ChaCha20-Poly1305 配对码加密校验，再合并入局域网缓冲区
        let encryptedFrame = try encodeEncryptedFrame(changes)
        let verified = try decodeEncryptedFrame(encryptedFrame)
        return applyToLocalBuffer(verified)
    }
}

// MARK: - 3. M4 词库社区仓库订阅服务 (CommunityLexiconService —— 对标 HeliBoard 词典仓 & WowType TSV)

public struct CommunityLexiconPack: Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let category: String
    public let author: String
    public let version: String
    public let description: String
    public let wordCount: Int
    public let tsv: String
    public var sourceURL: String?

    public init(id: String, name: String, category: String, author: String, version: String, description: String, tsv: String, sourceURL: String? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.author = author
        self.version = version
        self.description = description
        self.tsv = tsv
        self.sourceURL = sourceURL
        self.wordCount = max(1, tsv.split(whereSeparator: \.isNewline).filter {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && !line.hasPrefix("#")
        }.count)
    }
}

public final class CommunityLexiconService {
    public static let shared = CommunityLexiconService()
    private static let subscribedFileName = "lingxi_community_subscriptions.json"
    private let remoteSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        return URLSession(configuration: cfg)
    }()
    private static let customPacksFileName = "lingxi_community_custom_packs.json"
    private static let remotePacksFileName = "lingxi_community_remote_packs.json"
    private static let canonicalIDAliases: [String: String] = [
        "tech_dev": "ai_llm_tech",
        "business_office": "biz_office"
    ]

    /// 内置离线可用的开源社区 TSV 词包目录（即使未联网也能在 App 内一键订阅并注入引擎）
    public static let builtInPacks: [CommunityLexiconPack] = [
        CommunityLexiconPack(
            id: "ai_llm_tech",
            name: "AI 大模型与程序员高频词包",
            category: "科技研发",
            author: "Lingxi Open Community",
            version: "1.5.0",
            description: "涵盖大模型、云原生、微服务、iOS/Swift、Python 研发高频术语与快捷短语",
            tsv: """
            # 编码\t词条
            llm\t大语言模型
            rag\t检索增强生成
            e2ee\t端到端加密
            lww\t最后写入胜出
            k8s\tKubernetes集群
            cicd\t持续集成与持续交付
            api\t应用程序接口
            jwt\tJSON访问令牌
            """,
            sourceURL: "https://github.com/lingxi-ime/community-lexicons/raw/main/ai_llm_tech.tsv"
        ),
        CommunityLexiconPack(
            id: "biz_office",
            name: "现代商务与职场高效沟通包",
            category: "商务职场",
            author: "Lingxi Open Community",
            version: "1.3.0",
            description: "高频职场邮件、排期对齐、会议纪要与高情商商务礼貌用语",
            tsv: """
            # 编码\t词条
            sd\t收到，我马上处理并同步进展。
            hy\t正在会议中，稍后第一时间回复您。
            pq\t烦请确认一下本周的开发排期与交付节点。
            fp\t项目阶段性复盘与指标对齐
            ht\t合同法务审批流程
            """,
            sourceURL: "https://github.com/lingxi-ime/community-lexicons/raw/main/biz_office.tsv"
        ),
        CommunityLexiconPack(
            id: "acg_hotwords",
            name: "流行热词与冲浪新词包",
            category: "日常社交",
            author: "WowType & Rime Ice Sync",
            version: "2.1.0",
            description: "同步雾凇拼音与社交平台年度高频流行词、情绪表达短语",
            tsv: """
            # 编码\t词条
            hsh\t黑神话
            yyds\t永远的神
            my\t摸鱼划水
            qxz\t情绪价值
            zbr\t嘴替本替
            """,
            sourceURL: "https://github.com/lingxi-ime/community-lexicons/raw/main/acg_hotwords.tsv"
        ),
        CommunityLexiconPack(
            id: "medical_bio",
            name: "医学与生命科学专业术语包",
            category: "学术专业",
            author: "Lingxi BioMed Group",
            version: "1.2.0",
            description: "临床医学、基因组学、蛋白质结构与药理学高频专业词汇",
            tsv: """
            # 编码\t词条
            pcr\t聚合酶链式反应
            mrna\t信使核糖核酸
            ct\t计算机断层扫描
            lcms\t液相色谱质谱联用
            """,
            sourceURL: "https://github.com/lingxi-ime/community-lexicons/raw/main/medical_bio.tsv"
        )
    ]

    public init() {}

    public func customPacks() -> [CommunityLexiconPack] {
        AppGroup.readJSON([CommunityLexiconPack].self, from: Self.customPacksFileName) ?? []
    }

    public func remotePacks() -> [CommunityLexiconPack] {
        AppGroup.readJSON([CommunityLexiconPack].self, from: Self.remotePacksFileName) ?? []
    }

    public func allAvailablePacks() -> [CommunityLexiconPack] {
        var seen = Set<String>()
        var result: [CommunityLexiconPack] = []
        for pack in Self.builtInPacks + customPacks() + remotePacks() {
            let canonical = Self.canonicalIDAliases[pack.id] ?? pack.id
            if seen.insert(canonical).inserted {
                result.append(pack)
            }
        }
        return result
    }

    public func subscribedPackIDs() -> Set<String> {
        let arr = AppGroup.readJSON([String].self, from: Self.subscribedFileName) ?? []
        return Set(arr)
    }

    public func isSubscribed(_ packID: String) -> Bool {
        let subs = subscribedPackIDs()
        if subs.contains(packID) { return true }
        if let mapped = Self.canonicalIDAliases[packID], subs.contains(mapped) { return true }
        return false
    }

    /// 一键订阅/更新社区词包：将 WowType 格式 TSV 导入 CustomWordStore 并持久化订阅状态
    @discardableResult
    public func subscribe(pack: CommunityLexiconPack) -> Int {
        let imported = CustomWordStore.importTSV(pack.tsv)
        var subs = subscribedPackIDs()
        subs.insert(pack.id)
        _ = AppGroup.writeJSON(Array(subs).sorted(), to: Self.subscribedFileName)
        return imported
    }

    /// 按词包 ID 订阅（支持单元测试与快捷调用）
    @discardableResult
    public func subscribe(packID: String) -> Int {
        let normalizedID = Self.canonicalIDAliases[packID] ?? packID
        if let pack = allAvailablePacks().first(where: { $0.id == normalizedID || $0.id == packID }) {
            return subscribe(pack: pack)
        }
        return 0
    }

    /// 添加自定义开源 Git / TSV 词库源并立即订阅导入
    @discardableResult
    public func addCustomPack(name: String, category: String, author: String = "自定义社区源", description: String, tsv: String, sourceURL: String? = nil) -> CommunityLexiconPack {
        let cleanID = "custom_" + String(UUID().uuidString.prefix(8)).lowercased()
        let pack = CommunityLexiconPack(
            id: cleanID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category.isEmpty ? "自定义专题" : category,
            author: author,
            version: "1.0.0",
            description: description.isEmpty ? "用户自定义订阅的 TSV 词库源" : description,
            tsv: tsv,
            sourceURL: sourceURL
        )
        var list = customPacks()
        list.insert(pack, at: 0)
        _ = AppGroup.writeJSON(list, to: Self.customPacksFileName)
        _ = subscribe(pack: pack)
        return pack
    }

    /// 离线一键重导全部已订阅的词库包
    @discardableResult
    public func updateAllSubscribedPacks() -> Int {
        let subs = subscribedPackIDs()
        var total = 0
        for pack in allAvailablePacks() where subs.contains(pack.id) {
            total += CustomWordStore.importTSV(pack.tsv)
        }
        return total
    }

    public struct CommunityPackUpdateOutcome: Equatable {
        public let imported: Int
        public let refreshedFromURL: Int
    }

    /// 联网更新全部已订阅的词库包：凡填写了 https:// sourceURL 的词包会先拉取最新 TSV 再合并导入
    public func updateAllSubscribedPacksOnline() async -> CommunityPackUpdateOutcome {
        let subs = subscribedPackIDs()
        var customs = customPacks()
        var total = 0
        var refreshed = 0
        for pack in allAvailablePacks() where subs.contains(pack.id) {
            var tsvToImport = pack.tsv
            if let rawURL = pack.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               rawURL.lowercased().hasPrefix("https://"),
               let url = URL(string: rawURL),
               let (data, resp) = try? await remoteSession.data(from: url),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               data.count <= 2 * 1024 * 1024,
               let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tsvToImport = text
                refreshed += 1
                if let idx = customs.firstIndex(where: { $0.id == pack.id }) {
                    customs[idx] = CommunityLexiconPack(
                        id: pack.id, name: pack.name, category: pack.category, author: pack.author,
                        version: pack.version, description: pack.description, tsv: text, sourceURL: pack.sourceURL
                    )
                }
            }
            total += CustomWordStore.importTSV(tsvToImport)
        }
        if refreshed > 0 {
            _ = AppGroup.writeJSON(customs, to: Self.customPacksFileName)
        }
        return CommunityPackUpdateOutcome(imported: total, refreshedFromURL: refreshed)
    }

    /// 从后端社区词典仓 (`/api/v1/community/packs`) 拉取最新公开词库列表（写入独立远端缓存，绝不覆写用户自建自定义词包）
    public func SyncRemotePacksFromServer() async throws -> [CommunityLexiconPack] {
        let baseURL = CloudBackendConfig.load().normalizedBaseURL
        guard let url = URL(string: baseURL + "/api/v1/community/packs") else {
            throw CloudBackendError.invalidURL
        }
        let (data, resp) = try await remoteSession.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CloudBackendError.serverError("拉取社区词典仓失败")
        }
        struct Wrapper: Decodable {
            let packs: [CommunityLexiconPack]
        }
        let wrapper = try JSONDecoder().decode(Wrapper.self, from: data)
        if !wrapper.packs.isEmpty {
            _ = AppGroup.writeJSON(wrapper.packs, to: Self.remotePacksFileName)
        }
        return wrapper.packs
    }
}

// MARK: - 4. 第六部分合规服务 (个保法 / GDPR 双覆盖：独立授权审计流水、全量数据可携带导出、一键注销)

public struct ConsentAuditRecord: Codable, Equatable, Identifiable {
    public let id: String
    public let scope: String
    public let granted: Bool
    public let at: Int
    public let policyVersion: String

    public init(id: String = UUID().uuidString, scope: String, granted: Bool, at: Int = Int(Date().timeIntervalSince1970), policyVersion: String = "2026.11-v1") {
        self.id = id
        self.scope = scope
        self.granted = granted
        self.at = at
        self.policyVersion = policyVersion
    }
}

public final class ComplianceService {
    public static let shared = ComplianceService()
    private static let ledgerFile = "lingxi_consent_ledger.json"

    public init() {}

    public func consentHistory() -> [ConsentAuditRecord] {
        AppGroup.readJSON([ConsentAuditRecord].self, from: Self.ledgerFile) ?? []
    }

    @discardableResult
    public func recordConsent(scope: String, granted: Bool, policyVersion: String = "2026.11-v1") -> ConsentAuditRecord {
        var list = consentHistory()
        let rec = ConsentAuditRecord(scope: scope, granted: granted, policyVersion: policyVersion)
        list.insert(rec, at: 0)
        if list.count > 100 { list = Array(list.prefix(100)) }
        _ = AppGroup.writeJSON(list, to: Self.ledgerFile)

        var cfg = CloudBackendConfig.load()
        if scope == "typing_analytics" {
            cfg.habitAnalysisEnabled = granted
            cfg.save()
        }
        return rec
    }

    /// GDPR / 个保法『导出我的全部数据』JSON（包含同步设置/词库明文+密文账本、授权审计流水与打字习惯画像聚合数据）
    public func exportAllPortableDataJSON() -> String {
        let settings = LingxiSettings.load()
        let theme = ThemeCustomization.load()
        let customWords = CustomWordStore.load()
        let quickPhrases = QuickPhraseStore.load()
        let userLexiconTSV = UserLexicon().exportTSV()
        let habitProfile = TypingHabitTracker.shared.currentProfile()
        let syncLedger = SyncLedgerStore().load()
        let consents = consentHistory()

        struct PortableExportBundle: Codable {
            let format: String
            let exportedAt: Int
            let policyVersion: String
            let settingsPlaintext: LingxiSettings
            let themePlaintext: ThemeCustomization
            let customWordsPlaintext: [CustomWordEntry]
            let quickPhrasesPlaintext: [QuickPhrase]
            let userLexiconTSV: String
            let syncCiphertextLedger: SyncLedger
            let consentAuditLedger: [ConsentAuditRecord]
            let consentAuditTrail: [ConsentAuditRecord]
            let typingHabitAggregate: UserTypingHabitProfile
        }

        let bundle = PortableExportBundle(
            format: "LINGXI-GDPR-PORTABLE-EXPORT-v1",
            exportedAt: Int(Date().timeIntervalSince1970),
            policyVersion: "2026.11-v1",
            settingsPlaintext: settings,
            themePlaintext: theme,
            customWordsPlaintext: customWords,
            quickPhrasesPlaintext: quickPhrases,
            userLexiconTSV: userLexiconTSV,
            syncCiphertextLedger: syncLedger,
            consentAuditLedger: consents,
            consentAuditTrail: consents,
            typingHabitAggregate: habitProfile
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(bundle),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

// MARK: - 5. 可持续发展与引擎健康自愈巡检服务 (EngineHealthAndSustainabilityService)

public struct EngineHealthReport: Equatable {
    public let healthScore: Int
    public let userWordCount: Int
    public let pinnedWordCount: Int
    public let lowFreqNoiseCount: Int
    public let customPhraseCount: Int
    public let clipboardItemCount: Int
    public let syncLedgerRecordCount: Int
    public let tombstoneCount: Int
    public let appGroupAvailable: Bool
    public let fileProtectionEnabled: Bool
    public let activeTransport: SyncTransportMode
    public let activePlan: OpenCorePlanTier
    public let suggestions: [String]
}

extension EngineHealthReport {
    /// 页面首次出现前的轻量占位（不读盘），真实结果由 `diagnose()` 在页面出现后计算
    static let placeholder = EngineHealthReport(
        healthScore: 100,
        userWordCount: 0,
        pinnedWordCount: 0,
        lowFreqNoiseCount: 0,
        customPhraseCount: 0,
        clipboardItemCount: 0,
        syncLedgerRecordCount: 0,
        tombstoneCount: 0,
        appGroupAvailable: AppGroup.isAvailable,
        fileProtectionEnabled: true,
        activeTransport: ClipboardRelayConfig().syncTransportMode,
        activePlan: ClipboardRelayConfig().planTier,
        suggestions: []
    )
}

public struct SelfHealingOutcome: Equatable {
    public let removedNoiseWords: Int
    public let cleanedTombstones: Int
    public let trimmedClipboardItems: Int
    public let newHealthScore: Int
    public let summaryMessage: String
}

public final class EngineHealthAndSustainabilityService {
    public static let shared = EngineHealthAndSustainabilityService()

    public init() {}

    /// 全面诊断输入引擎、词库噪点、App Group 安全等级与同步账本健康度
    public func diagnose() -> EngineHealthReport {
        let lexicon = UserLexicon()
        let userWords = lexicon.allEntries(limit: 2000)
        let pinnedCount = userWords.filter(\.isPinned).count
        let lowFreqNoise = userWords.filter { !$0.isPinned && $0.freq <= 1 }.count
        let customWords = CustomWordStore.load()
        let clips = ClipboardStore.items()
        let ledger = SyncLedgerStore().load()
        let tombstones = ledger.records.values.filter(\.tombstone).count
        let relayCfg = ClipboardRelayConfig.load()

        var score = 100
        var tips: [String] = []

        if lowFreqNoise > 15 {
            score -= min(18, lowFreqNoise / 3)
            tips.append("检测到 \(lowFreqNoise) 条单次偶然上屏的低频词，可执行「半衰期瘦身自愈」保持首选精准度。")
        }
        if tombstones > 10 {
            score -= 6
            tips.append("同步账本存在 \(tombstones) 条历史墓碑记录，可一键压缩账本。")
        }
        if clips.count > 35 {
            score -= 5
            tips.append("剪贴板历史已累积 \(clips.count) 条，建议清理未置顶旧记录以降低扩展内存峰值。")
        }
        if tips.isEmpty {
            tips.append("引擎状态极佳：39.6 万系统词库与个人词库索引紧凑，L1–L4 安全防线全部就绪。")
        }

        return EngineHealthReport(
            healthScore: max(60, score),
            userWordCount: userWords.count,
            pinnedWordCount: pinnedCount,
            lowFreqNoiseCount: lowFreqNoise,
            customPhraseCount: customWords.count,
            clipboardItemCount: clips.count,
            syncLedgerRecordCount: ledger.records.count,
            tombstoneCount: tombstones,
            appGroupAvailable: AppGroup.isAvailable,
            fileProtectionEnabled: true,
            activeTransport: relayCfg.syncTransportMode,
            activePlan: relayCfg.planTier,
            suggestions: tips
        )
    }

    /// 一键执行引擎半衰期词频自愈、低频误学词清理与同步账本瘦身
    @discardableResult
    public func performSelfHealing() -> SelfHealingOutcome {
        let lexicon = UserLexicon()
        lexicon.pruneStaleEntries()
        let allWords = lexicon.allEntries(limit: 2000)
        var removedWords = 0
        for entry in allWords where !entry.isPinned && entry.freq <= 1 && entry.word.count >= 4 {
            lexicon.forget(word: entry.word, py: entry.py)
            removedWords += 1
        }
        lexicon.checkpointForBackup()

        // LWW 同步协议禁止单方面丢弃本地墓碑（否则远端旧记录会在下次 pull 时“诈尸复活”）
        let cleanedTombstones = 0

        // 清理超过 20 条之外的未置顶旧剪贴板记录
        let clips = ClipboardStore.items()
        var trimmedClips = 0
        if clips.count > 20 {
            let unpinned = clips.filter { !$0.isPinned }
            for old in unpinned.dropFirst(15) {
                ClipboardStore.delete(id: old.id)
                trimmedClips += 1
            }
        }

        let after = diagnose()
        let msg = "自愈完成：清理 \(removedWords) 条偶然噪音词、压缩 \(cleanedTombstones) 条账本墓碑、回收 \(trimmedClips) 条旧剪贴板，引擎健康分 \(after.healthScore)/100。"
        return SelfHealingOutcome(
            removedNoiseWords: removedWords,
            cleanedTombstones: cleanedTombstones,
            trimmedClipboardItems: trimmedClips,
            newHealthScore: after.healthScore,
            summaryMessage: msg
        )
    }
}

// MARK: - 6. App 内剪贴板 BigBang 炸词分词提取器

public enum BigBangTokenizer {
    /// 将任意剪贴板长文本智能拆分为可点按复制/造词的词块序列（限制前 400 字与 48 个词块以兼顾键盘扩展内存）
    public static func tokenize(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let limited = String(trimmed.prefix(400))
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = limited
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: limited.startIndex..<limited.endIndex) { range, _ in
            let piece = String(limited[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty {
                tokens.append(piece)
            }
            return tokens.count < 48
        }
        if tokens.isEmpty {
            return limited.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
        return tokens
    }
}
