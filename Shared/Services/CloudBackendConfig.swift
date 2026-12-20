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
    /// 同步主密钥来源（nil 表示尚未配置）。用于 UI 准确显示当前密钥状态与密码派生密钥的局限性。
    public var syncKeySource: String?
    /// 当前保存的同步主密钥所属账号 userID（登出后保留独立密钥时用于校验重新登录的是同一账号）。
    public var syncKeyOwnerUserID: String = ""
    /// true 表示当前为 iPhone 端侧离线加密账号（无需电脑服务器即可注册、设头像与本地同步，接入服务器后可随时升级云同步）
    public var isLocalOnlyAccount: Bool = false
    /// 第六部分合规铁律：分析功能默认关闭（零收集），由用户显式授权开启并与登录解耦
    public var habitAnalysisEnabled: Bool = false
    public var autoSyncEnabled: Bool = true
    public var lastSyncedAt: Date?
    public var lastSyncSummary: String = ""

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
        syncKeySource = try c.decodeIfPresent(String.self, forKey: .syncKeySource)
        syncKeyOwnerUserID = try c.decodeIfPresent(String.self, forKey: .syncKeyOwnerUserID) ?? ""
        isLocalOnlyAccount = try c.decodeIfPresent(Bool.self, forKey: .isLocalOnlyAccount) ?? false
        habitAnalysisEnabled = try c.decodeIfPresent(Bool.self, forKey: .habitAnalysisEnabled) ?? false
        autoSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastSyncSummary = try c.decodeIfPresent(String.self, forKey: .lastSyncSummary) ?? ""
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

    /// 同步主密钥（256 位客户端主密钥）来源标记；仅用于 UI 展示与流程判断，不参与密钥派生。
    public enum SyncMasterKeySource: String, Codable {
        /// 密码经 PBKDF2 派生（仅兼容既有账号；原始密码会提交给服务端，不等同于独立恢复密钥）
        case passwordDerived = "password_pbkdf2"
        /// 本机随机生成的 256 位主密钥（可导出/导入恢复密钥）
        case randomRecoveryKey = "random_recovery_key"
        /// 由用户导入的恢复密钥
        case importedRecoveryKey = "imported_recovery_key"
    }

    private struct FallbackSecrets: Codable {
        var session: AuthSession?
        var apiKey: String?
        var e2eeMasterSecretB64: String?
        var hardwareKeyB64: String?
        var pendingPasskeyAuth: AuthHardening.PendingPasskeyAuth?
    }

    public static func saveSession(_ session: AuthSession?) {
        guard let session else {
            deleteKeychain(account: "auth_session")
            mutateFallbackLocked { $0.session = nil }
            return
        }
        guard let data = try? JSONEncoder().encode(session) else {
            Redactor.diagnose("编码 Cloud AuthSession 失败，保留既有会话凭证")
            return
        }
        if writeKeychain(account: "auth_session", data: data) {
            mutateFallbackLocked { $0.session = nil }
            return
        }
        // 仅在无签名测试环境 Keychain 不可用时回退受保护文件
        mutateFallbackLocked { $0.session = session }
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

    /// 客户端同步主密钥材料（256 位）：可能由密码经 PBKDF2-HMAC-SHA256 派生（兼容既有账号），
    /// 或由本机随机生成 / 从恢复密钥导入。仅存于本机钥匙串（不可用时回退受保护容器），绝不上传服务端。
    /// 它只保护同步内容机密性；命名空间、键名、Lamport 时钟、设备标识与时间戳等同步元数据仍对服务端可见。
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

    /// 待完成的 Apple 通行密钥登录上下文（state + PKCE verifier + deviceID）：仅本机暂存，
    /// 成功后立即清除；用于校验 `lingxi://auth-callback` 的 state 并在兑换授权码时提交 codeVerifier。
    public static func savePendingPasskeyAuth(_ pending: AuthHardening.PendingPasskeyAuth?) {
        guard let pending else {
            deleteKeychain(account: "pending_passkey_auth")
            mutateFallbackLocked {
                if $0.pendingPasskeyAuth != nil { $0.pendingPasskeyAuth = nil }
            }
            return
        }
        guard let data = try? JSONEncoder().encode(pending) else {
            Redactor.diagnose("编码 pending_passkey_auth 失败，保留既有凭据")
            return
        }
        if writeKeychain(account: "pending_passkey_auth", data: data) {
            mutateFallbackLocked {
                if $0.pendingPasskeyAuth != nil { $0.pendingPasskeyAuth = nil }
            }
            return
        }
        mutateFallbackLocked { $0.pendingPasskeyAuth = pending }
    }

    public static func loadPendingPasskeyAuth() -> AuthHardening.PendingPasskeyAuth? {
        if let data = readKeychain(account: "pending_passkey_auth"),
           let pending = try? JSONDecoder().decode(AuthHardening.PendingPasskeyAuth.self, from: data) {
            return pending
        }
        return loadFallback().pendingPasskeyAuth
    }

    public static func clearPendingPasskeyAuth() {
        savePendingPasskeyAuth(nil)
    }

    /// 纯函数：使用 PBKDF2-HMAC-SHA256 (100,000 轮) 从用户密码与账户盐派生 32 字节主密钥材料。
    /// 仅用于兼容既有密码账号：盐由服务端提供且密码在登录时会提交给服务端，因此该路径不能承诺
    /// “服务器看不到密码”；无密码会话应改用本机随机生成的 256 位主密钥（恢复密钥导入/导出）。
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
        clearSessionArtifacts(keepSyncMasterSecret: false)
    }

    /// P1-9：本机离线账号库（LocalAccountVault）整块 JSON 的钥匙串存取。
    /// 写入失败返回 false，由调用方回退 App Group 受保护文件；传 nil 删除钥匙串记录。
    @discardableResult
    public static func saveLocalAccountVaultBlob(_ data: Data?) -> Bool {
        guard let data, !data.isEmpty else {
            deleteKeychain(account: "local_account_vault")
            return true
        }
        return writeKeychain(account: "local_account_vault", data: data)
    }

    public static func loadLocalAccountVaultBlob() -> Data? {
        guard let data = readKeychain(account: "local_account_vault"), !data.isEmpty else { return nil }
        return data
    }

    /// 登出时清理会话与 API Key 等凭证；`keepSyncMasterSecret: true` 用于保留用户本机随机/导入的独立同步主密钥，
    /// 避免重新登录同一账号后丢失唯一副本（密码派生密钥可重新派生，仍按 `false` 清理）。
    public static func clearSessionArtifacts(keepSyncMasterSecret: Bool) {
        deleteKeychain(account: "auth_session")
        deleteKeychain(account: "customer_api_key")
        deleteKeychain(account: "pending_passkey_auth")
        if !keepSyncMasterSecret { deleteKeychain(account: "e2ee_master_secret") }
        var secrets = loadFallback()
        secrets.session = nil
        secrets.apiKey = nil
        secrets.pendingPasskeyAuth = nil
        if !keepSyncMasterSecret { secrets.e2eeMasterSecretB64 = nil }
        persistFallbackOrCleanup(secrets)
    }

    private static func loadFallback() -> FallbackSecrets {
        AppGroup.readJSON(FallbackSecrets.self, from: fallbackFileName) ?? FallbackSecrets()
    }

    private static let fallbackLockFileName = "lingxi_cloud_credentials.lock"

    private static func mutateFallbackLocked(_ update: @escaping (inout FallbackSecrets) -> Void) {
        let apply = {
            var secrets = loadFallback()
            update(&secrets)
            persistFallbackOrCleanup(secrets)
        }
        do {
            try AppGroup.withCrossProcessLock(fallbackLockFileName, apply)
        } catch {
            Redactor.diagnose("跨进程锁定凭证回退文件失败：\(error.localizedDescription)")
            apply()
        }
    }

    private static func persistFallbackOrCleanup(_ secrets: FallbackSecrets) {
        if secrets.session == nil && secrets.apiKey == nil && secrets.e2eeMasterSecretB64 == nil && secrets.hardwareKeyB64 == nil && secrets.pendingPasskeyAuth == nil {
            let url = AppGroup.fileURL(fallbackFileName)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    Redactor.diagnose("清理云凭证回退文件失败：\(error.localizedDescription)")
                }
            }
        } else {
            _ = AppGroup.writeJSON(secrets, to: fallbackFileName, protected: true)
        }
    }

    @discardableResult
    private static func writeKeychain(account: String, data: Data) -> Bool {
        // 先尝试原子更新，仅在不存在时插入，避免先删后插中途失败导致密钥永久丢失
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            let addQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account,
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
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
