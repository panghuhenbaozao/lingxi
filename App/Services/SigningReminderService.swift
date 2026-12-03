import Foundation
import UserNotifications

/// 个人签名到期前的本机提醒调度器（完全离线，不申请额外 Entitlement，仅在用户主动打开开关时请求本机通知权限）。
enum SigningReminderService {
    static let defaultsKey = "lingxi.signingExpiryReminderEnabled"
    private static let reminder48hID = "lingxi.signing.expiry.48h"
    private static let reminder12hID = "lingxi.signing.expiry.12h"
    private static let allReminderIDs = [reminder48hID, reminder12hID]

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    /// 切换续签提醒开关；返回最终开关状态与清晰可读的反馈说明。
    @MainActor
    static func setEnabled(_ enabled: Bool, profile: ProvisioningProfileInfo?) async -> (enabled: Bool, message: String) {
        let center = UNUserNotificationCenter.current()
        if !enabled {
            center.removePendingNotificationRequests(withIdentifiers: allReminderIDs)
            isEnabled = false
            return (false, "已关闭签名到期本机提醒")
        }

        let granted: Bool
        do {
            granted = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            isEnabled = false
            return (false, "无法请求通知权限：\(error.localizedDescription)")
        }

        guard granted else {
            isEnabled = false
            return (false, "系统通知权限未开启，请到「设置 > 通知 > 灵犀」允许通知后再试")
        }

        isEnabled = true
        let count = await scheduleReminders(for: profile, center: center)
        guard let expiration = profile?.expirationDate else {
            return (true, "已开启提醒；当前环境未检出签名描述文件，真机个人签名安装后会自动排程")
        }
        if expiration <= Date() {
            return (true, "当前签名已过期，请先导出备份再使用原 Bundle ID 重新签名")
        }
        if count == 0 {
            return (true, "已开启提醒；签名即将于数小时内到期，建议现在就备份并续签")
        }
        return (true, "已排程 \(count) 条到期前本机续签提醒（48 小时 / 12 小时前）")
    }

    /// 每次 App 回到前台或重新签名安装后，若用户已开启提醒则自动按最新到期时间刷新排程。
    static func refreshScheduledRemindersIfEnabled(profile: ProvisioningProfileInfo? = AppGroup.currentProvisioningProfile()) async {
        guard isEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }
        _ = await scheduleReminders(for: profile, center: center)
    }

    @discardableResult
    private static func scheduleReminders(
        for profile: ProvisioningProfileInfo?,
        center: UNUserNotificationCenter
    ) async -> Int {
        center.removePendingNotificationRequests(withIdentifiers: allReminderIDs)
        guard let expiration = profile?.expirationDate else { return 0 }
        let now = Date()
        guard expiration > now else { return 0 }

        let schedules: [(id: String, leadSeconds: TimeInterval, title: String, body: String)] = [
            (
                reminder48hID,
                48 * 3_600,
                "灵犀个人签名将在 2 天内到期",
                "建议先在「设置 → 同步与备份」导出本机资料，续签时保留原 Bundle ID 可无损保留词库。"
            ),
            (
                reminder12hID,
                12 * 3_600,
                "灵犀个人签名将在 12 小时内到期",
                "请尽快使用原签名工具续签，避免过期后无法打开键盘。"
            )
        ]

        var scheduled = 0
        for item in schedules {
            let fireDate = expiration.addingTimeInterval(-item.leadSeconds)
            let interval = fireDate.timeIntervalSince(now)
            guard interval > 60 else { continue }

            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            do {
                try await center.add(request)
                scheduled += 1
            } catch {
                // 单条通知排程失败不影响其他提醒
            }
        }
        return scheduled
    }
}
