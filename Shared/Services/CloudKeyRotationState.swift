import Foundation

// MARK: - 密码 / E2EE 密钥轮换的持久化状态

/// 密码修改 + E2EE 盐轮换的两阶段提交状态。
///
/// 轮换不是「改个密码就完事」：服务端盐一旦轮换，本地必须用新密钥把全部云端数据重加密推送，
/// 并回读校验服务端确实全部写入，否则旧密文会永久失联。这个状态就是这个阶段的账本：
/// - **确认成功前，旧盐与旧主密钥绝不丢弃**（存在这里，Keychain 里也仍然保留），
///   这样任何一步失败、甚至进程被杀掉，都能续跑或回滚，而不是把用户锁在账号外。
/// - 只有校验通过、状态文件被清空之后，旧密钥才不再需要。
///
/// 文件走 App Group 且启用 `completeUntilFirstUserAuthentication` 硬件加密，
/// 与 `CloudBackendConfig` / `CloudCredentialStore` 的回退文件同一保护级别。
public struct CloudKeyRotationState: Codable, Equatable {

    public enum Phase: String, Codable, Equatable {
        /// 已向服务端申请轮换盐，但本地还没用新密钥完成重加密推送
        case awaitingReEncrypt
        /// 已重加密推送，等待服务端回读校验
        case awaitingVerify
        /// 校验通过并已提交（提交动作 = 清空状态文件）
        case completed
        /// 校验失败，需要续跑或回滚
        case failed
    }

    public var phase: Phase = .awaitingReEncrypt
    /// 轮换前的盐（回滚用；确认成功前不丢）
    public var previousSalt: String = ""
    /// 轮换前的零知识主密钥（base64；确认成功前不丢）
    public var previousMasterSecretB64: String?
    /// 服务端返回的新盐
    public var newSalt: String = ""
    /// 新口令派生的新主密钥（base64）。存下来是为了重启续跑时不再需要用户重输新密码。
    public var newMasterSecretB64: String?
    public var updatedAt: Date = Date()

    public init() {}

    public init(
        phase: Phase,
        previousSalt: String,
        previousMasterSecretB64: String?,
        newSalt: String,
        newMasterSecretB64: String?
    ) {
        self.phase = phase
        self.previousSalt = previousSalt
        self.previousMasterSecretB64 = previousMasterSecretB64
        self.newSalt = newSalt
        self.newMasterSecretB64 = newMasterSecretB64
        self.updatedAt = Date()
    }

    public var previousMasterSecret: Data? {
        guard let raw = previousMasterSecretB64, let data = Data(base64Encoded: raw), !data.isEmpty else {
            return nil
        }
        return data
    }

    public var newMasterSecret: Data? {
        guard let raw = newMasterSecretB64, let data = Data(base64Encoded: raw), !data.isEmpty else {
            return nil
        }
        return data
    }

    /// 是否还有未完成的轮换（需要续跑，绝不能当作「没有轮换」而重新发起）。
    public var isInProgress: Bool {
        phase == .awaitingReEncrypt || phase == .awaitingVerify
    }

    private static let fileName = "lingxi_cloud_key_rotation.json"

    public static func load() -> CloudKeyRotationState? {
        AppGroup.readJSON(CloudKeyRotationState.self, from: fileName)
    }

    @discardableResult
    public static func save(_ state: CloudKeyRotationState) -> Bool {
        AppGroup.writeJSON(state, to: fileName, protected: true)
    }

    /// 提交标志：只有校验通过后才调用，此后旧密钥不再需要。
    public static func clear() {
        try? FileManager.default.removeItem(at: AppGroup.fileURL(fileName))
    }
}
