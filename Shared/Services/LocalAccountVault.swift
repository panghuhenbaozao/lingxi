import CryptoKit
import Foundation

/// 端侧离线加密账号库（无自建服务器或侧载安装时，直接在 iPhone 上完成加盐哈希注册与登录，永不因无后端而卡死）。
enum LocalAccountVault {
    private static let fileName = "lingxi_local_accounts.json"

    struct Record: Codable, Equatable {
        var userID: String
        var email: String
        var username: String
        var passwordSalt: String
        var passwordHash: String
        var e2eeSalt: String
        var createdAt: Date
    }

    static func loadAll() -> [Record] {
        AppGroup.readJSON([Record].self, from: fileName) ?? []
    }

    private static func saveAll(_ list: [Record]) {
        _ = AppGroup.writeJSON(list, to: fileName, protected: true)
    }

    private static func hashPassword(_ password: String, salt: String) -> String {
        let digest = SHA256.hash(data: Data((salt + "|" + password).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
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
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let e2ee = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = cleanEmail.components(separatedBy: "@").first ?? "灵犀用户"
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? fallbackName : cleanName,
            passwordSalt: salt,
            passwordHash: hashPassword(password, salt: salt),
            e2eeSalt: e2ee,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
        return rec
    }

    static func mirrorServerAccount(userID: String, email: String, username: String, password: String, e2eeSalt: String) {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanEmail.isEmpty, !password.isEmpty else { return }
        var all = loadAll()
        all.removeAll { $0.email == cleanEmail }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let rec = Record(
            userID: userID,
            email: cleanEmail,
            username: username,
            passwordSalt: salt,
            passwordHash: hashPassword(password, salt: salt),
            e2eeSalt: e2eeSalt,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
    }

    static func authenticate(account: String, password: String) throws -> Record {
        let clean = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, !password.isEmpty else {
            throw CloudBackendError.badRequest("请输入邮箱和密码")
        }
        let all = loadAll()
        guard let rec = all.first(where: { $0.email == clean || $0.username.lowercased() == clean }) else {
            throw CloudBackendError.unauthorized("未连接自建云端，且本机尚未注册该账号；请点「免费注册」或「一键创建本机账号」立即登录。")
        }
        guard hashPassword(password, salt: rec.passwordSalt) == rec.passwordHash else {
            throw CloudBackendError.unauthorized("密码不正确，请重新输入")
        }
        return rec
    }

    static func upsertQuick(username: String, email: String) -> Record {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = loadAll()
        if let existing = all.first(where: { $0.email == cleanEmail }) {
            return existing
        }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let e2ee = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let rec = Record(
            userID: "local-" + UUID().uuidString.lowercased(),
            email: cleanEmail,
            username: cleanName.isEmpty ? "灵犀用户" : cleanName,
            passwordSalt: salt,
            passwordHash: "",
            e2eeSalt: e2ee,
            createdAt: Date()
        )
        all.append(rec)
        saveAll(all)
        return rec
    }
}
