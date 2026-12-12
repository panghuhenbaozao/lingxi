import CommonCrypto
import CryptoKit
import Foundation
import Security

// MARK: - 云端配置与安全凭证存储

/// 云端服务与 API 接入配置（持久化于 App Group；敏感 Token 与 API Key 走 Keychain + 沙盒保护回退）。
public struct CloudBackendConfig: Codable, Equatable {
    /// 中国大陆免代理直连 Cloudflare Pages + D1 全球边缘主节点（规避 *.workers.dev 境内 DNS 污染）
    public static let defaultCloudServerURL = "https://lingxi-ime.pages.dev"
    /// 备用 Cloudflare Workers 节点（海外或代理环境自动容灾）
    public static let fallbackCloudServerURL = "https://lingxi-cloud.1455952.workers.dev"
    /// 经中国大陆三大运营商实测直通的 Cloudflare Pages Anycast IPv4 优选节点（用于规避 5G IPv6 黑洞与偶发丢包节点）
    public static let chinaDirectIPv4Edges: [String] = [
        "104.18.14.19",
        "172.66.44.59",
        "172.66.47.197",
        "104.21.48.1",
        "162.159.135.42"
    ]

    private static func shouldAutoMigrateToDefaultCloud(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if lower.contains("lingxi-cloud.1455952.workers.dev") { return true }
        return false
    }

    public var serverBaseURL: String = CloudBackendConfig.defaultCloudServerURL
    public var userID: String = ""
    public var email: String = ""
    public var username: String = ""
    public var avatarThemeIndex: Int = 0
    public var apiKeyPrefix: String = ""
    public var e2eeSalt: String = ""
    /// true 表示当前为 iPhone 端侧离线加密账号（无需电脑服务器即可注册、设头像与本地同步，接入服务器后可随时升级云同步）
    public var isLocalOnlyAccount: Bool = false
    /// 第六部分合规铁律：分析功能默认关闭（零收集），由用户显式授权开启并与登录解耦
    public var habitAnalysisEnabled: Bool = false
    public var autoSyncEnabled: Bool = true
    public var lastSyncedAt: Date?
    public var lastSyncSummary: String = ""
    /// 最近一次同步里「服务端存在本机无法解密的密文」的告警。非空即表示有云端数据可能失联，
    /// 必须在同步页明确展示，不能被「同步完成」掩盖。
    public var lastSyncWarning: String?

    private static let fileName = "lingxi_cloud_config.json"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var decodedURL = (try c.decodeIfPresent(String.self, forKey: .serverBaseURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while decodedURL.hasSuffix("/") { decodedURL.removeLast() }
        if Self.shouldAutoMigrateToDefaultCloud(decodedURL) {
            serverBaseURL = Self.defaultCloudServerURL
        } else {
            serverBaseURL = decodedURL
        }
        userID = try c.decodeIfPresent(String.self, forKey: .userID) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        avatarThemeIndex = try c.decodeIfPresent(Int.self, forKey: .avatarThemeIndex) ?? 0
        apiKeyPrefix = try c.decodeIfPresent(String.self, forKey: .apiKeyPrefix) ?? ""
        e2eeSalt = try c.decodeIfPresent(String.self, forKey: .e2eeSalt) ?? ""
        isLocalOnlyAccount = try c.decodeIfPresent(Bool.self, forKey: .isLocalOnlyAccount) ?? false
        habitAnalysisEnabled = try c.decodeIfPresent(Bool.self, forKey: .habitAnalysisEnabled) ?? false
        autoSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastSyncSummary = try c.decodeIfPresent(String.self, forKey: .lastSyncSummary) ?? ""
        lastSyncWarning = try c.decodeIfPresent(String.self, forKey: .lastSyncWarning)
    }

    public static func load() -> CloudBackendConfig {
        AppGroup.readJSON(CloudBackendConfig.self, from: fileName) ?? CloudBackendConfig()
    }

    @discardableResult
    public func save() -> Bool {
        AppGroup.writeJSON(self, to: Self.fileName, protected: true)
    }

    public var normalizedBaseURL: String {
        var trimmed = serverBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if Self.shouldAutoMigrateToDefaultCloud(trimmed) {
            return Self.defaultCloudServerURL
        }
        return trimmed
    }
}

/// 钥匙串 + 受保护容器双保险凭证管理器（兼容未签名模拟器测试环境与真机 Keychain）。
public enum CloudCredentialStore {
    private static let serviceName = "com.lingxi.ime.cloud"
    private static let fallbackFileName = "lingxi_cloud_credentials.json"

    private struct FallbackSecrets: Codable {
        var session: AuthSession?
        var apiKey: String?
        var e2eeMasterSecretB64: String?
        var hardwareKeyB64: String?
    }

    public static func saveSession(_ session: AuthSession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            if writeKeychain(account: "auth_session", data: data) {
                var secrets = loadFallback()
                secrets.session = nil
                persistFallbackOrCleanup(secrets)
                return
            }
            // 仅在无签名测试环境 Keychain 不可用时回退受保护文件
            var secrets = loadFallback()
            secrets.session = session
            _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
        } else {
            deleteKeychain(account: "auth_session")
            var secrets = loadFallback()
            secrets.session = nil
            persistFallbackOrCleanup(secrets)
        }
    }

    public static func loadSession() -> AuthSession? {
        if let data = readKeychain(account: "auth_session"),
           let session = try? JSONDecoder().decode(AuthSession.self, from: data) {
            return session
        }
        return loadFallback().session
    }

    public static func saveAPIKey(_ apiKey: String?) {
        let cleaned = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleaned, !cleaned.isEmpty, let data = cleaned.data(using: .utf8) {
            if writeKeychain(account: "customer_api_key", data: data) {
                var secrets = loadFallback()
                secrets.apiKey = nil
                persistFallbackOrCleanup(secrets)
                return
            }
            var secrets = loadFallback()
            secrets.apiKey = cleaned
            _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
        } else {
            deleteKeychain(account: "customer_api_key")
            var secrets = loadFallback()
            secrets.apiKey = nil
            persistFallbackOrCleanup(secrets)
        }
    }

    public static func loadAPIKey() -> String? {
        if let data = readKeychain(account: "customer_api_key"),
           let str = String(data: data, encoding: .utf8),
           !str.isEmpty {
            return str
        }
        return loadFallback().apiKey
    }

    /// 端侧零知识 E2EE 主密钥材料（由用户口令经 PBKDF2-HMAC-SHA256 派生，仅存于本机钥匙串，绝不上传服务端）。
    public static func saveE2EEMasterSecret(_ secret: Data?) {
        if let secret, !secret.isEmpty {
            if writeKeychain(account: "e2ee_master_secret", data: secret) {
                var secrets = loadFallback()
                secrets.e2eeMasterSecretB64 = nil
                persistFallbackOrCleanup(secrets)
                return
            }
            var secrets = loadFallback()
            secrets.e2eeMasterSecretB64 = secret.base64EncodedString()
            _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
        } else {
            deleteKeychain(account: "e2ee_master_secret")
            var secrets = loadFallback()
            secrets.e2eeMasterSecretB64 = nil
            persistFallbackOrCleanup(secrets)
        }
    }

    /// 免密登录（Passkey / Face ID 硬件密钥）没有用户口令可派生主密钥。
    /// 这类账号的密钥写入**同步到 iCloud 钥匙串**，换机或重装后仍可恢复，
    /// 从而走真正的 LXE2 零知识加密，而不是静默降级成服务端可解密的 LXE1。
    public static func saveKeylessE2EEMasterSecret(_ secret: Data) {
        guard !secret.isEmpty else { return }
        if writeKeychain(account: "e2ee_master_secret", data: secret, synchronizable: true) {
            var secrets = loadFallback()
            secrets.e2eeMasterSecretB64 = nil
            persistFallbackOrCleanup(secrets)
            return
        }
        var secrets = loadFallback()
        secrets.e2eeMasterSecretB64 = secret.base64EncodedString()
        _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
    }

    public static func loadE2EEMasterSecret() -> Data? {
        if let data = readKeychain(account: "e2ee_master_secret"), !data.isEmpty {
            return data
        }
        if let b64 = loadFallback().e2eeMasterSecretB64, let data = Data(base64Encoded: b64), !data.isEmpty {
            return data
        }
        return nil
    }

    /// Face ID / 触控 ID 本机 ECDSA P-256 硬件私钥（优先写入本机专属 Keychain，侧载无钥匙串权限时才回退受保护文件）。
    public static func saveHardwareSigningKey(_ rawKeyData: Data) {
        guard !rawKeyData.isEmpty else { return }
        if writeKeychain(account: "apple_hw_p256_key", data: rawKeyData) {
            var secrets = loadFallback()
            if secrets.hardwareKeyB64 != nil {
                secrets.hardwareKeyB64 = nil
                persistFallbackOrCleanup(secrets)
            }
            return
        }
        var secrets = loadFallback()
        secrets.hardwareKeyB64 = rawKeyData.base64EncodedString()
        _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
    }

    public static func loadHardwareSigningKey() -> Data? {
        if let data = readKeychain(account: "apple_hw_p256_key"), !data.isEmpty {
            return data
        }
        if let b64 = loadFallback().hardwareKeyB64, let data = Data(base64Encoded: b64), !data.isEmpty {
            return data
        }
        return nil
    }

    /// 纯函数：使用 PBKDF2-HMAC-SHA256 (100,000 轮) 从用户密码与账户盐派生 32 字节端侧主密钥材料。
    public static func deriveClientMasterSecret(password: String, salt: String, rounds: UInt32 = 100_000) -> Data? {
        let pwData = Data(password.utf8)
        let saltData = Data(("lingxi-zk-e2ee|" + salt).utf8)
        guard !pwData.isEmpty, !saltData.isEmpty else { return nil }
        var derived = Data(count: 32)
        let status = derived.withUnsafeMutableBytes { derivedPtr in
            saltData.withUnsafeBytes { saltPtr in
                pwData.withUnsafeBytes { pwPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                        pwData.count,
                        saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        saltData.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        rounds,
                        derivedPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }

    public static func clearAll() {
        deleteKeychain(account: "auth_session")
        deleteKeychain(account: "customer_api_key")
        deleteKeychain(account: "e2ee_master_secret")
        var secrets = loadFallback()
        secrets.session = nil
        secrets.apiKey = nil
        secrets.e2eeMasterSecretB64 = nil
        persistFallbackOrCleanup(secrets)
    }

    private static func loadFallback() -> FallbackSecrets {
        AppGroup.readJSON(FallbackSecrets.self, from: fallbackFileName) ?? FallbackSecrets()
    }

    private static func persistFallbackOrCleanup(_ secrets: FallbackSecrets) {
        if secrets.session == nil && secrets.apiKey == nil && secrets.e2eeMasterSecretB64 == nil && secrets.hardwareKeyB64 == nil {
            try? FileManager.default.removeItem(at: AppGroup.fileURL(fallbackFileName))
        } else {
            _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
        }
    }

    @discardableResult
    private static func writeKeychain(account: String, data: Data, synchronizable: Bool = false) -> Bool {
        deleteKeychain(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: synchronizable
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func readKeychain(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
