import CryptoKit
import Foundation

/// 本机交接只记录批次与配置摘要；不在状态文件或回执中保存口令、密钥或用户正文。
enum KeyboardConfigTransfer {
    static let receiptPrefix = "LXRECEIPT1:"
    static let lifetime: TimeInterval = 90
    private static let fileName = "keyboard_config_transfer.json"

    struct Receipt: Codable, Equatable {
        let transferID: UUID
        let importedAt: Date
        let hasFullAccess: Bool
        let aiConfigured: Bool

        func isValid(for transfer: Pending, now: Date = Date()) -> Bool {
            transferID == transfer.id && hasFullAccess &&
                importedAt >= transfer.createdAt.addingTimeInterval(-5) &&
                importedAt <= transfer.expiresAt &&
                importedAt <= now.addingTimeInterval(5) &&
                now.timeIntervalSince(importedAt) <= 600
        }

        var token: String? {
            guard let data = try? JSONEncoder().encode(self) else { return nil }
            return receiptPrefix + data.base64EncodedString()
        }

        var callbackURL: URL? {
            guard let token else { return nil }
            var components = URLComponents()
            components.scheme = "lingxi"
            components.host = "keyboard-receipt"
            components.queryItems = [URLQueryItem(name: "receipt", value: token)]
            return components.url
        }
    }

    struct Pending: Codable, Equatable {
        let id: UUID
        let createdAt: Date
        let expiresAt: Date
        let fingerprint: String
    }

    struct State: Codable, Equatable {
        var pending: Pending?
        var receipt: Receipt?

        func status(currentFingerprint: String, now: Date = Date()) -> Status {
            guard let pending else { return .notTransferred }
            guard pending.fingerprint == currentFingerprint else { return .changesPending }
            if let receipt, receipt.isValid(for: pending, now: receipt.importedAt) { return .confirmed }
            return now > pending.expiresAt ? .expired : .waiting
        }
    }

    enum Status: Equatable {
        case notTransferred, changesPending, waiting, expired, confirmed

        var title: String {
            switch self {
            case .notTransferred: return "尚未传递配置"
            case .changesPending: return "有新配置待传递"
            case .waiting: return "等待键盘接收与确认"
            case .expired: return "配置口令已过期"
            case .confirmed: return "键盘已确认接收"
            }
        }
    }

    static func load() -> State {
        AppGroup.readJSON(State.self, from: fileName) ?? State()
    }

    @discardableResult
    static func begin(id: UUID, createdAt: Date, expiresAt: Date) -> Bool {
        AppGroup.writeJSON(
            State(pending: Pending(id: id, createdAt: createdAt, expiresAt: expiresAt,
                                   fingerprint: configurationFingerprint())),
            to: fileName
        )
    }

    @discardableResult
    static func accept(_ receipt: Receipt, now: Date = Date()) -> Bool {
        var state = load()
        guard let pending = state.pending, receipt.isValid(for: pending, now: now) else { return false }
        state.receipt = receipt
        return AppGroup.writeJSON(state, to: fileName)
    }

    static func decodeReceipt(_ text: String) -> Receipt? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(receiptPrefix), trimmed.utf8.count < 4096,
              let data = Data(base64Encoded: String(trimmed.dropFirst(receiptPrefix.count))) else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }

    static func receipt(from url: URL) -> Receipt? {
        guard url.scheme == "lingxi", url.host == "keyboard-receipt",
              let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "receipt" })?.value else { return nil }
        return decodeReceipt(text)
    }

    static func configurationFingerprint() -> String {
        // 只对真正随口令传递的本机配置计算指纹：JSON 文件 + 有界快照（40 篇笔记、确认读音、个人理解）。
        // 不再把整个 SQLite/WAL 或临时交接文件算进去，避免「学了一个词就提示有新配置待传递」。
        let files = [
            "lingxi_settings.json", "lingxi_theme.json", "lingxi_ai_config.json",
            "lingxi_custom_words.json", "lingxi_phrases.json", "personal_fill_cards.json",
            "lingxi_custom_keymap.json", AIConfig.promptsSyncFileName, "lingxi_style_dna.json",
            "lingxi_personal_understanding.json",
            ThemeCustomization.customBackgroundImageName
        ]
        var digest = SHA256()
        for name in files {
            digest.update(data: Data(name.utf8))
            digest.update(data: Data((AppGroup.fileStamp(of: name) ?? "missing").utf8))
        }
        digest.update(data: Data("snapshot-v1".utf8))
        digest.update(data: SideloadConfigBridge.localSnapshotFingerprintData())
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
