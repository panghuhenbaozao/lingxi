import CommonCrypto
import CryptoKit
import Foundation

/// 端侧离线加密账号库（无自建服务器或侧载安装时，直接在 iPhone 上完成加盐哈希注册与登录，永不因无后端而卡死）。
/// P1-9：密码哈希升级为 PBKDF2-HMAC-SHA256（100,000 轮 + 每记录独立盐）；旧版单次 SHA-256 记录
/// 在首次成功登录时验证并自动迁移；存储优先使用 Keychain，不可用时回退 App Group 受保护文件。
enum LocalAccountVault {
    static let fileName = "lingxi_local_accounts.json"
    static let legacyAlgorithm = "sha256"
    static let pbkdf2Algorithm = "pbkdf2_hmac_sha256"
    static let pbkdf2Iterations: UInt32 = 100_000

    struct Record: Codable, Equatable {
        var userID: String
        var email: String
        var username: String
        var passwordSalt: String
        var passwordHash: String
        var e2eeSalt: String
        var createdAt: Date
        /// nil 或 "sha256" 表示旧版单次 SHA-256(salt + "|" + password) 记录；"pbkdf2_hmac_sha256" 表示 PBKDF2 记录。
        var hashAlgorithm: String? = nil
    }

    /// 单元测试使用隔离数据目录时固定走受保护文件回退，避免写入/清理模拟器真实钥匙串。
    private static var usesKeychain: Bool { AppGroup.testingDataDirectory == nil }

    static func loadAll() -> [Record] {
        if usesKeychain,
           let data = CloudCredentialStore.loadLocalAccountVaultBlob(),
           let list = try? JSONDecoder().decode([Record].self, from: data) {
            return list
        }
        return AppGroup.readJSON([Record].self, from: fileName) ?? []
    }

    private static let lockFileName = "lingxi_local_account_vault.lock"

    private static func saveAll(_ list: [Record]) {
        let perform = {
            guard let data = try? JSONEncoder().encode(list) else {
                Redactor.diagnose("编码本机离线账号库失败")
                return
            }
            if usesKeychain, CloudCredentialStore.saveLocalAccountVaultBlob(data) {
                // 钥匙串写入成功：删除旧版受保护文件副本，避免两份记录不一致。
                let url = AppGroup.fileURL(fileName)
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        Redactor.diagnose("清理旧版本机账号文件副本失败：\(error.localizedDescription)")
                    }
                }
                return
            }
            _ = AppGroup.writeJSON(list, to: fileName, protected: true)
        }
        do {
            try AppGroup.withCrossProcessLock(lockFileName, perform)
        } catch {
            Redactor.diagnose("锁定本机账号库失败：\(error.localizedDescription)")
            perform()
        }
    }

    private static func randomSalt() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// 旧版单次 SHA-256 哈希（仅用于校验历史记录并在成功后迁移）。
    static func legacySHA256Hash(password: String, salt: String) -> String {
        let digest = SHA256.hash(data: Data((salt + "|" + password).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// PBKDF2-HMAC-SHA256，输出 32 字节十六进制（64 字符）。
    static func pbkdf2Hash(password: String, salt: String, iterations: UInt32 = pbkdf2Iterations) -> String {
        let pwData = Data(password.utf8)
        let saltData = Data(salt.utf8)
        guard !pwData.isEmpty, !saltData.isEmpty else { return "" }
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
                        iterations,
                        derivedPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        return derived.map { String(format: "%02x", $0) }.joined()
    }

    static func isLegacyRecord(_ record: Record) -> Bool {
        (record.hashAlgorithm ?? legacyAlgorithm) != pbkdf2Algorithm
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    /// 校验密码与记录是否匹配（兼容旧版单次 SHA-256 记录与新版 PBKDF2 记录）。
    static func verifyPassword(_ password: String, record: Record) -> Bool {
        guard !record.passwordHash.isEmpty else { return false }
        if isLegacyRecord(record) {
            return constantTimeEquals(legacySHA256Hash(password: password, salt: record.passwordSalt), record.passwordHash)
        }
        let computed = pbkdf2Hash(password: password, salt: record.passwordSalt)
        return !computed.isEmpty && constantTimeEquals(computed, record.passwordHash)
    }

    static func register(email: String, username: String, password: String) throws -> Record {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@"), cleanEmail.count >= 5 else {
            throw CloudBackendError.badRequest("请输入有效的邮箱地址")
        }
        guard password.count >= 6 else {
            throw CloudBackendError.badRequest("密码长度不能少于 6 位")
        }
        var all = loadAll()
        if all.contains(where: { $0.email == cleanEmail }) {
            throw CloudBackendError.badRequest("该邮箱已在本机注册，请直接切换「登录」")
        }
        let salt = randomSalt()
        let e2ee = randomSalt()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = cleanEmail.components(separatedBy: "@").first ?? "灵犀用户"
        let passwordHash = pbkdf2Hash(password: password, salt: salt)
        guard !passwordHash.isEmpty else {
            throw CloudBackendError.badRequest("密码摘要派生失败，请重试")
        }
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? fallbackName : cleanName,
            passwordSalt: salt,
            passwordHash: passwordHash,
            e2eeSalt: e2ee,
            createdAt: Date(),
            hashAlgorithm: pbkdf2Algorithm
        )
        all.append(rec)
        saveAll(all)
        return rec
    }

    static func authenticate(account: String, password: String) throws -> Record {
        let clean = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, !password.isEmpty else {
            throw CloudBackendError.badRequest("请输入邮箱和密码")
        }
        var all = loadAll()
        guard let idx = all.firstIndex(where: { $0.email == clean || $0.username.lowercased() == clean }) else {
            throw CloudBackendError.unauthorized("未连接自建云端，且本机尚未注册该账号；请点「免费注册」或「一键创建本机账号」立即登录。")
        }
        let rec = all[idx]
        guard verifyPassword(password, record: rec) else {
            throw CloudBackendError.unauthorized("密码不正确，请重新输入")
        }
        if isLegacyRecord(rec) {
            // 旧版单次 SHA-256 记录：验证通过后立即升级为 PBKDF2-HMAC-SHA256（新随机盐）并持久化。
            let newSalt = randomSalt()
            let upgradedHash = pbkdf2Hash(password: password, salt: newSalt)
            if !upgradedHash.isEmpty {
                var upgraded = rec
                upgraded.passwordSalt = newSalt
                upgraded.passwordHash = upgradedHash
                upgraded.hashAlgorithm = pbkdf2Algorithm
                all[idx] = upgraded
                saveAll(all)
                return upgraded
            }
        }
        return rec
    }

    /// P1-9：删除指定邮箱的本机档案（用于注销云端账号后清理旧版镜像记录，以及删除本机离线档案）。
    static func remove(email: String) {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanEmail.isEmpty else { return }
        var all = loadAll()
        let before = all.count
        all.removeAll { $0.email == cleanEmail }
        guard all.count != before else { return }
        saveAll(all)
    }

    /// 清空整个本机加密账号库（Keychain 与受保护文件回退均清理）。
    static func removeAll() {
        let perform = {
            if usesKeychain {
                _ = CloudCredentialStore.saveLocalAccountVaultBlob(nil)
            }
            let url = AppGroup.fileURL(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    Redactor.diagnose("清理本机离线账号文件失败：\(error.localizedDescription)")
                }
            }
        }
        do {
            try AppGroup.withCrossProcessLock(lockFileName, perform)
        } catch {
            Redactor.diagnose("锁定本机账号库清空失败：\(error.localizedDescription)")
            perform()
        }
    }

    static func upsertQuick(username: String, email: String) -> Record {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = loadAll()
        if let existing = all.first(where: { $0.email == cleanEmail }) {
            return existing
        }
        let salt = randomSalt()
        let e2ee = randomSalt()
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? "灵犀用户" : cleanName,
            passwordSalt: salt,
            passwordHash: "",
            e2eeSalt: e2ee,
            createdAt: Date(),
            hashAlgorithm: pbkdf2Algorithm
        )
        all.append(rec)
        saveAll(all)
        return rec
    }
}
