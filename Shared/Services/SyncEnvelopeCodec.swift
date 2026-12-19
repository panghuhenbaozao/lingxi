import CryptoKit
import Foundation

/// 同步载荷信封编解码器（P0-2 fail-closed）。
///
/// 安全边界：
/// - `LXE2` 是正常同步唯一允许的读写信封：AES-256-GCM（combined）密文，密钥由客户端持有的 32 字节
///   主密钥材料经 HKDF-SHA256 派生（为兼容既有记录，输入仍拼接 `|e2eeSalt|userID` 做账号绑定；
///   仅凭服务端可见的 salt/userID 无法派生出密钥）。
/// - `LXE1` 是历史遗留信封：旧版密钥仅由服务端可见的 `e2eeSalt|userID`（或旧 API Key）派生。
///   正常 `seal`/`open` 永不回退或接受 LXE1；缺少主密钥时 `seal` 抛出可操作错误；
///   `open` 对 LXE1、无头明文、未知格式或密钥不匹配一律返回 nil。
/// - 仅 `SyncLegacyMigration.makeMigrationPlan`（由显式默认关闭的迁移 API 调用）允许只读解密 LXE1，
///   并立即用当前客户端主密钥重新封装为 LXE2。
///
/// 只保护 value 内容机密性；namespace / key / Lamport 时钟 / deviceID / 时间戳 / 墓碑等协议元数据
/// 仍以明文存在于服务端。
public struct SyncEnvelopeCipher {
    public static let legacyMagicHeader = Data("LXE1".utf8)
    public static let v2MagicHeader = Data("LXE2".utf8)
    public static let missingMasterSecretMessage = "端到端同步密钥未配置：请先到「灵犀账号 → 云同步」生成随机同步主密钥或导入恢复密钥。配置前不会上传任何同步内容。"

    public let masterSecret: Data?
    public let e2eeSalt: String
    public let userID: String

    public init(masterSecret: Data?, e2eeSalt: String, userID: String) {
        self.masterSecret = masterSecret
        self.e2eeSalt = e2eeSalt
        self.userID = userID
    }

    public var hasMasterSecret: Bool {
        guard let masterSecret else { return false }
        return !masterSecret.isEmpty
    }

    /// 兼容既有 LXE2 记录的密钥材料格式；没有主密钥时返回 nil（绝不回退到服务端可见材料）。
    private var keyMaterial: Data? {
        guard let masterSecret, !masterSecret.isEmpty else { return nil }
        var material = masterSecret
        material.append(Data(("|" + e2eeSalt + "|" + userID).utf8))
        return material
    }

    /// 将任意非墓碑 value 封装为 LXE2。空数据、恰好以 `LXE1`/`LXE2` 开头的明文同样完整加密，
    /// 绝不透传魔数头。缺少客户端主密钥时抛出 `CloudBackendError.badRequest`。
    public func seal(_ plaintext: Data) throws -> Data {
        guard let material = keyMaterial else {
            throw CloudBackendError.badRequest(Self.missingMasterSecretMessage)
        }
        let key = SyncCrypto.deriveSyncKey(from: material)
        let sealed = try SyncCrypto.seal(plaintext, key: key)
        return Self.v2MagicHeader + sealed
    }

    /// 正常读取：只接受当前主密钥可解的 LXE2。LXE1、无头明文、未知格式或认证失败返回 nil。
    public func open(_ payload: Data) -> Data? {
        guard payload.starts(with: Self.v2MagicHeader), let material = keyMaterial else {
            return nil
        }
        let body = Data(payload.dropFirst(Self.v2MagicHeader.count))
        let key = SyncCrypto.deriveSyncKey(from: material)
        return try? SyncCrypto.open(body, key: key)
    }

    /// 显式迁移专用：只读解密 LXE1，正常读取路径永不调用（仅 `SyncLegacyMigration` 与显式迁移测试使用）。
    /// - Parameter legacyKeyMaterial: 旧版服务端可见材料派生的 key material（例如 `e2eeSalt|userID`）。
    ///   它只用于解密旧记录，绝不能用于任何写入路径。
    func openLegacyLXE1(_ payload: Data, legacyKeyMaterial: Data) -> Data? {
        guard payload.starts(with: Self.legacyMagicHeader) else { return nil }
        let body = Data(payload.dropFirst(Self.legacyMagicHeader.count))
        let key = SyncCrypto.deriveSyncKey(from: legacyKeyMaterial)
        return try? SyncCrypto.open(body, key: key)
    }
}

/// 客户端同步主密钥与一次性恢复密钥（Crockford Base32，`LXS1-` 前缀）。
/// 恢复密钥只编码 32 字节主密钥，不含账号信息；可离线保管并在新设备导入。
public enum SyncMasterKey {
    public static let masterSecretByteCount = 32
    public static let recoveryKeyPrefix = "LXS1"
    private static let base32Alphabet: [Character] = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let recoveryGroupSize = 4

    /// 生成密码学安全的 256 位随机主密钥。
    public static func generateMasterSecret() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0) }
    }

    /// 将主密钥编码为分组显示的恢复密钥，例如 `LXS1-ABCD-EFGH-...`。
    public static func encodeRecoveryKey(_ secret: Data) -> String {
        var body = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in secret {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                let idx = Int((buffer >> UInt32(bits)) & 0x1F)
                body.append(base32Alphabet[idx])
                if bits == 0 {
                    buffer = 0
                } else {
                    buffer &= (UInt32(1) << UInt32(bits)) - 1
                }
            }
        }
        if bits > 0 {
            let idx = Int((buffer << UInt32(5 - bits)) & 0x1F)
            body.append(base32Alphabet[idx])
        }
        var groups: [String] = []
        var start = body.startIndex
        while start < body.endIndex {
            let end = body.index(start, offsetBy: recoveryGroupSize, limitedBy: body.endIndex) ?? body.endIndex
            groups.append(String(body[start..<end]))
            start = end
        }
        return recoveryKeyPrefix + "-" + groups.joined(separator: "-")
    }

    /// 解析恢复密钥（忽略大小写、空格、换行与连字符）；必须是合法的 `LXS1` 格式并解出 32 字节主密钥。
    public static func decodeRecoveryKey(_ input: String) -> Data? {
        var normalized = ""
        for ch in input.uppercased() where ch.isLetter || ch.isNumber {
            normalized.append(ch)
        }
        guard normalized.hasPrefix(recoveryKeyPrefix) else { return nil }
        let body = normalized.dropFirst(recoveryKeyPrefix.count)
        guard !body.isEmpty else { return nil }
        var bytes: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for ch in body {
            guard let value = base32Value(ch) else { return nil }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
                if bits == 0 {
                    buffer = 0
                } else {
                    buffer &= (UInt32(1) << UInt32(bits)) - 1
                }
            }
        }
        if bits > 0 {
            let mask = (UInt32(1) << UInt32(bits)) - 1
            guard (buffer & mask) == 0 else { return nil }
        }
        guard bytes.count == masterSecretByteCount else { return nil }
        return Data(bytes)
    }

    /// 与 `decodeRecoveryKey` 相同，但格式无效时抛出可操作错误。
    public static func decodeRecoveryKeyThrowing(_ input: String) throws -> Data {
        guard let secret = decodeRecoveryKey(input) else {
            throw CloudBackendError.badRequest("恢复密钥格式无效：请检查是否为 LXS1- 开头的完整恢复密钥（大小写、空格和连字符会被忽略）。")
        }
        return secret
    }

    private static func base32Value(_ ch: Character) -> UInt32? {
        let mapped: Character
        switch ch {
        case "I", "L": mapped = "1"
        case "O": mapped = "0"
        default: mapped = ch
        }
        guard let idx = base32Alphabet.firstIndex(of: mapped) else { return nil }
        return UInt32(idx)
    }
}

/// 显式历史 LXE1 迁移的纯函数计划生成器。
/// 默认不执行；只有 `CloudBackendClient.migrateLegacyLXE1Records(allowLegacyRead: true)` 显式开启后才会调用。
public enum SyncLegacyMigration {
    /// 服务端原始同步记录（密文保持原始信封字节，可能是 LXE1 / LXE2 / 无头明文）。
    public struct RawRecord: Equatable {
        public let namespace: SyncNamespace
        public let key: String
        public let ciphertext: Data
        public let lamportTS: UInt64
        public let deviceID: String
        public let tombstone: Bool
        public let schemaVersion: Int

        public init(namespace: SyncNamespace, key: String, ciphertext: Data,
                    lamportTS: UInt64, deviceID: String, tombstone: Bool, schemaVersion: Int) {
            self.namespace = namespace
            self.key = key
            self.ciphertext = ciphertext
            self.lamportTS = lamportTS
            self.deviceID = deviceID
            self.tombstone = tombstone
            self.schemaVersion = schemaVersion
        }
    }

    public struct Plan: Equatable {
        public let changes: [SyncChange]
        public let scanned: Int
        public let migrated: Int
        public let skippedNonLegacy: Int
        public let failed: Int

        public init(changes: [SyncChange], scanned: Int, migrated: Int, skippedNonLegacy: Int, failed: Int) {
            self.changes = changes
            self.scanned = scanned
            self.migrated = migrated
            self.skippedNonLegacy = skippedNonLegacy
            self.failed = failed
        }
    }

    /// 只读解密 LXE1 并用当前客户端主密钥重封装为 LXE2，同时把 Lamport 时钟 +1 以便覆盖服务端旧记录。
    /// 墓碑、已是 LXE2 的记录跳过；无头明文、未知信封、解密失败记录计入 failed，绝不猜测或当明文迁移。
    public static func makeMigrationPlan(
        records: [RawRecord],
        cipher: SyncEnvelopeCipher,
        legacyKeyMaterial: Data,
        deviceID: String
    ) throws -> Plan {
        guard cipher.hasMasterSecret else {
            throw CloudBackendError.badRequest(SyncEnvelopeCipher.missingMasterSecretMessage)
        }
        var changes: [SyncChange] = []
        var skippedNonLegacy = 0
        var failed = 0
        for record in records {
            if record.tombstone || record.ciphertext.starts(with: SyncEnvelopeCipher.v2MagicHeader) {
                skippedNonLegacy += 1
                continue
            }
            guard record.ciphertext.starts(with: SyncEnvelopeCipher.legacyMagicHeader),
                  let plaintext = cipher.openLegacyLXE1(record.ciphertext, legacyKeyMaterial: legacyKeyMaterial),
                  let sealedV2 = try? cipher.seal(plaintext) else {
                failed += 1
                continue
            }
            let bumpedLamport = record.lamportTS == UInt64.max ? record.lamportTS : record.lamportTS + 1
            changes.append(SyncChange(
                namespace: record.namespace,
                key: record.key,
                ciphertext: sealedV2,
                lamportTS: bumpedLamport,
                deviceID: deviceID,
                tombstone: false,
                schemaVersion: record.schemaVersion
            ))
        }
        return Plan(changes: changes, scanned: records.count, migrated: changes.count,
                    skippedNonLegacy: skippedNonLegacy, failed: failed)
    }
}

public extension SyncNamespace {
    /// 云同步当前使用的全部已知命名空间，供显式历史迁移 API 默认遍历。
    static let allCloudSyncNamespaces: [SyncNamespace] = [
        .settings, .phrases, .quickPhrases, .recentEmojis, .typingStats, .lexicon, .theme,
        .aiPrompts, .keymap, .styleDNA, .aiUsage, .writingLibrary, .fillCards
    ]
}

/// 显式历史 LXE1 迁移结果摘要。
public struct LegacySyncMigrationReport: Equatable {
    /// 服务端扫描到的原始记录总数
    public let scanned: Int
    /// 已只读解密并重封装为 LXE2、被服务端接受的记录数
    public let migrated: Int
    /// 非 LXE1（墓碑或已是 LXE2）而跳过的记录数
    public let skippedNonLegacy: Int
    /// 无头明文、未知格式、解密失败或迁移推送冲突的记录数（不会猜测迁移）
    public let failed: Int

    public init(scanned: Int, migrated: Int, skippedNonLegacy: Int, failed: Int) {
        self.scanned = scanned
        self.migrated = migrated
        self.skippedNonLegacy = skippedNonLegacy
        self.failed = failed
    }
}
