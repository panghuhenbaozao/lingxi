import Foundation

/// 设置页顶部账号卡片的标题和副标题（未登录、本机档案、云端账号三种状态）。
struct AccountSummaryText: Equatable {
    let title: String
    let subtitle: String

    static func make(
        isCloudSignedIn: Bool,
        isLocalAccount: Bool,
        username: String,
        email: String,
        lastSyncedAt: Date?,
        now: Date = Date()
    ) -> AccountSummaryText {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCloudSignedIn {
            let sync: String
            if let lastSyncedAt {
                let formatter = RelativeDateTimeFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.unitsStyle = .full
                sync = "上次同步 " + formatter.localizedString(for: lastSyncedAt, relativeTo: now)
            } else {
                sync = "还没有同步过"
            }
            let lead = mail.isEmpty ? "云端已连接" : mail
            return AccountSummaryText(title: name.isEmpty ? "灵犀用户" : name, subtitle: "\(lead) · \(sync)")
        }
        if isLocalAccount {
            return AccountSummaryText(title: name.isEmpty ? "本机档案" : name, subtitle: "本机档案 · 未开启云同步")
        }
        return AccountSummaryText(title: "登录灵犀", subtitle: "云同步与跨设备接力；不登录也能使用全部打字功能")
    }
}
