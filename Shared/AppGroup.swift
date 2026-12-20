import CoreFoundation
import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// 跨进程 Darwin 通知（主 App 与键盘扩展毫秒级双向实时同步外观、设置与字数统计，彻底消除不同步）。
enum AppGroupNotifications {
    static let themeChanged = "com.lingxi.ime.themeChanged"
    static let settingsChanged = "com.lingxi.ime.settingsChanged"
    static let statsChanged = "com.lingxi.ime.statsChanged"
    static let aiConfigChanged = "com.lingxi.ime.aiConfigChanged"
    static let cognitiveMemoryChanged = "com.lingxi.ime.cognitiveMemoryChanged"
    static let permissionsChanged = "com.lingxi.ime.permissionsChanged"
    static let voiceCommand = "com.lingxi.ime.voiceCommand"
    static let voiceState = "com.lingxi.ime.voiceState"

    static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    final class Observer {
        fileprivate let onNotify: () -> Void
        private let name: String

        init(name: String, onNotify: @escaping () -> Void) {
            self.name = name
            self.onNotify = onNotify
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterAddObserver(
                center,
                pointer,
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let box = Unmanaged<Observer>.fromOpaque(observer).takeUnretainedValue()
                    DispatchQueue.main.async {
                        box.onNotify()
                    }
                },
                name as CFString,
                nil,
                .deliverImmediately
            )
        }

        deinit {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(center, pointer, CFNotificationName(name as CFString), nil)
        }
    }
}

/// App Group 解析。
///
/// 正常签名时使用 `LingxiAppGroup`（Info.plist）中配置的标识；
/// 通过 AltStore / SideStore 侧载时，签名工具会把 App Group 改写为带 Team ID 的新标识，
/// 并写入 Info.plist 的 `ALTAppGroups` 键，因此优先读取它。
enum AppGroup {
    static let defaultIdentifier = "group.com.lingxi.ime"

    /// 当前进程实际可用的 App Group 标识与来源诊断。
    private static let resolution: (identifier: String, source: String, candidates: [String]) = resolveIdentifierWithDiagnostics()

    static var identifier: String { resolution.identifier }
    static var resolutionSource: String { resolution.source }
    static var inspectedCandidates: [String] { resolution.candidates }

    /// 共享容器目录；为 nil 表示当前签名未包含可用的 App Group 权限（例如免费个人 Apple ID 侧载）。
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var isAvailable: Bool { containerURL != nil }

    static var diagnosticSummary: String {
        if isAvailable {
            return "本机共享容器已打通（\(identifier) · \(resolutionSource)）"
        }
        return "未检测到本机 App Group 共享容器（常见于免费个人 Apple ID 侧载，系统会隔离 App 与键盘沙盒）"
    }

    /// 测试目标用于隔离文件读写；生产调用不设置此值。作用域结束后必须恢复。
    static var testingDataDirectory: URL?

    /// 数据目录：优先使用共享容器；不可用时退回进程私有目录，并由 UI 明确提示用户。
    static var dataDirectory: URL {
        if let directory = testingDataDirectory { return directory }
        if let shared = containerURL {
            return shared
        }
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LingxiLocal", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static func fileURL(_ fileName: String) -> URL {
        dataDirectory.appendingPathComponent(fileName, isDirectory: false)
    }

    static func modificationDate(of fileName: String) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(fileName).path)
        return attrs?[.modificationDate] as? Date
    }

    /// 文件内容指纹（修改时间 + 字节大小 + inode），避免 1 秒内连续读写被旧缓存误判未变更。
    static func fileStamp(of fileName: String) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(fileName).path) else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return "\(mtime)-\(size)-\(inode)"
    }

    static func readJSON<T: Decodable>(_ type: T.Type, from fileName: String) -> T? {
        let url = fileURL(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    enum LockError: Error {
        case unavailable
    }

    private static let lockRegistryGuard = NSLock()
    private static var perFileLocks: [String: NSLock] = [:]

    private static func inProcessLock(for lockFileName: String) -> NSLock {
        lockRegistryGuard.lock()
        defer { lockRegistryGuard.unlock() }
        if let existing = perFileLocks[lockFileName] {
            return existing
        }
        let created = NSLock()
        perFileLocks[lockFileName] = created
        return created
    }

    /// 跨进程独占文件锁（Darwin flock）：主 App、键盘扩展与 App Intents 对同一共享文件的读改写必须串行化。
    /// 按锁文件名独立分锁，避免不同文件锁互相阻塞或嵌套加锁死锁。
    /// 加锁失败抛出 `LockError.unavailable`，由调用方按 fail-closed 处理。
    static func withCrossProcessLock<T>(_ lockFileName: String, _ body: () throws -> T) throws -> T {
        let localLock = inProcessLock(for: lockFileName)
        localLock.lock()
        defer { localLock.unlock() }
        #if canImport(Darwin)
        let url = fileURL(lockFileName)
        let fd = url.path.withCString { open($0, O_CREAT | O_RDWR, 0o600) }
        guard fd >= 0 else { throw LockError.unavailable }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw LockError.unavailable
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
        #else
        return try body()
        #endif
    }

    /// L1 安全要求：App Group 文件统一原子启用 completeUntilFirstUserAuthentication 硬件加密保护级。
    @discardableResult
    static func writeJSON<T: Encodable>(_ value: T, to fileName: String, protected: Bool = true) -> Bool {
        let url = fileURL(fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            Redactor.diagnose("编码共享 JSON(\(fileName)) 失败：\(error.localizedDescription)")
            return false
        }
        do {
            let options: Data.WritingOptions = protected
                ? [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                : [.atomic]
            try data.write(to: url, options: options)
            return true
        } catch {
            Redactor.diagnose("写入共享 JSON(\(fileName)) 失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 4 级精准探测本机可用 App Group：
    /// 1) 自身 embedded.mobileprovision 的 com.apple.security.application-groups
    /// 2) 键盘扩展自动向上读取父包 Lingxi.app 的 embedded.mobileprovision 与 Info.plist (ALTAppGroups)
    /// 3) 自身 Info.plist (ALTAppGroups / LingxiAppGroup)
    /// 4) 基于 Bundle ID 推导的常见侧载组名 + 默认 group.com.lingxi.ime
    private static func resolveIdentifierWithDiagnostics() -> (identifier: String, source: String, candidates: [String]) {
        var ordered: [(id: String, source: String)] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String?, source: String) {
            guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  seen.insert(id).inserted else { return }
            ordered.append((id, source))
        }

        // Level 1: 自身签名描述文件 embedded.mobileprovision
        for g in readMobileProvisionAppGroups(in: Bundle.main.bundleURL) {
            appendCandidate(g, source: "自身描述文件")
        }

        // Level 2: 若当前处于 .appex 键盘扩展，向上读取宿主 Lingxi.app 的描述文件与 Info.plist
        if let hostAppURL = parentAppBundleURL() {
            for g in readMobileProvisionAppGroups(in: hostAppURL) {
                appendCandidate(g, source: "主App描述文件")
            }
            if let hostPlist = readInfoPlist(in: hostAppURL) {
                if let altGroups = hostPlist["ALTAppGroups"] as? [String] {
                    let sorted = altGroups.sorted { lhs, rhs in
                        lhs.contains("lingxi") && !rhs.contains("lingxi")
                    }
                    for g in sorted { appendCandidate(g, source: "主App ALTAppGroups") }
                }
                if let configured = hostPlist["LingxiAppGroup"] as? String {
                    appendCandidate(configured, source: "主App Info.plist")
                }
            }
        }

        // Level 3: 自身 Info.plist
        if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            let sorted = altGroups.sorted { lhs, rhs in
                lhs.contains("lingxi") && !rhs.contains("lingxi")
            }
            for g in sorted { appendCandidate(g, source: "ALTAppGroups") }
        }
        if let configured = Bundle.main.object(forInfoDictionaryKey: "LingxiAppGroup") as? String {
            appendCandidate(configured, source: "Info.plist")
        }

        // Level 4: 常见侧载推导组名 & 默认组名
        if let bid = Bundle.main.bundleIdentifier, !bid.isEmpty {
            let baseBid = bid.hasSuffix(".keyboard") ? String(bid.dropLast(".keyboard".count)) : bid
            appendCandidate("group.\(baseBid)", source: "BundleID推导")
        }
        appendCandidate(defaultIdentifier, source: "默认标识")

        let allIDs = ordered.map(\.id)
        for item in ordered
        where FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: item.id) != nil {
            return (item.id, item.source, allIDs)
        }
        let fallback = ordered.first ?? (defaultIdentifier, "未匹配")
        return (fallback.id, fallback.source, allIDs)
    }

    private static func parentAppBundleURL() -> URL? {
        let url = Bundle.main.bundleURL
        guard url.pathExtension.lowercased() == "appex" else { return nil }
        let candidate = url.deletingLastPathComponent().deletingLastPathComponent()
        return candidate.pathExtension.lowercased() == "app" ? candidate : nil
    }

    private static func readInfoPlist(in bundleURL: URL) -> [String: Any]? {
        let plistURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return obj
    }

    /// 解析当前包（或键盘扩展对应的宿主主 App）的 embedded.mobileprovision 描述文件。
    static func currentProvisioningProfile() -> ProvisioningProfileInfo? {
        if let own = readMobileProvisionProfile(in: Bundle.main.bundleURL) {
            return own
        }
        if let hostURL = parentAppBundleURL() {
            return readMobileProvisionProfile(in: hostURL)
        }
        return nil
    }

    /// 从 iOS embedded.mobileprovision 二进制 CMS 包中解析 XML plist，提取 App Groups、团队与有效期元数据。
    static func parseProvisioningProfile(from data: Data) -> ProvisioningProfileInfo? {
        let startRange = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8))
        guard let start = startRange,
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else {
            return nil
        }
        let xmlData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let entitlements = plist["Entitlements"] as? [String: Any]
        let rawGroups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        let sortedGroups = rawGroups.sorted { lhs, rhs in
            lhs.contains("lingxi") && !rhs.contains("lingxi")
        }
        let name = (plist["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let teamName = (plist["TeamName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProvisioningProfileInfo(
            appGroups: sortedGroups,
            profileName: (name?.isEmpty == false) ? name : nil,
            teamName: (teamName?.isEmpty == false) ? teamName : nil,
            creationDate: plist["CreationDate"] as? Date,
            expirationDate: plist["ExpirationDate"] as? Date
        )
    }

    /// 从 iOS embedded.mobileprovision 二进制 CMS 包中解析 XML plist 并提取 com.apple.security.application-groups。
    static func parseAppGroupsFromMobileProvisionData(_ data: Data) -> [String] {
        parseProvisioningProfile(from: data)?.appGroups ?? []
    }

    private static func readMobileProvisionProfile(in bundleURL: URL) -> ProvisioningProfileInfo? {
        let provURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: provURL) else { return nil }
        return parseProvisioningProfile(from: data)
    }

    private static func readMobileProvisionAppGroups(in bundleURL: URL) -> [String] {
        readMobileProvisionProfile(in: bundleURL)?.appGroups ?? []
    }
}

/// 个人签名与描述文件健康状态元数据（纯本机解析 embedded.mobileprovision，不联网、不上传）。
public struct ProvisioningProfileInfo: Equatable {
    public enum HealthLevel: String, Equatable {
        case healthy
        case expiringSoon
        case expired
        case unknown

        public var badgeTitle: String {
            switch self {
            case .healthy: return "签名有效"
            case .expiringSoon: return "即将到期"
            case .expired: return "已过期"
            case .unknown: return "未检出描述文件"
            }
        }
    }

    public let appGroups: [String]
    public let profileName: String?
    public let teamName: String?
    public let creationDate: Date?
    public let expirationDate: Date?

    public init(
        appGroups: [String],
        profileName: String?,
        teamName: String?,
        creationDate: Date?,
        expirationDate: Date?
    ) {
        self.appGroups = appGroups
        self.profileName = profileName
        self.teamName = teamName
        self.creationDate = creationDate
        self.expirationDate = expirationDate
    }

    /// 免费个人 Apple ID 侧载证书有效期通常为 7 天（留出 1.5 天时区与签发窗口容差）。
    public var isLikelyFreePersonalSigning: Bool {
        guard let created = creationDate, let expires = expirationDate else { return false }
        let lifespan = expires.timeIntervalSince(created)
        return lifespan > 0 && lifespan <= 8.5 * 86_400
    }

    public func remainingInterval(from now: Date = Date()) -> TimeInterval? {
        expirationDate.map { $0.timeIntervalSince(now) }
    }

    public func remainingDays(from now: Date = Date()) -> Int? {
        guard let interval = remainingInterval(from: now) else { return nil }
        if interval <= 0 { return 0 }
        return Int(floor(interval / 86_400))
    }

    public func remainingHours(from now: Date = Date()) -> Int? {
        guard let interval = remainingInterval(from: now) else { return nil }
        if interval <= 0 { return 0 }
        return Int(ceil(interval / 3_600))
    }

    public func healthLevel(from now: Date = Date()) -> HealthLevel {
        guard let interval = remainingInterval(from: now) else { return .unknown }
        if interval <= 0 { return .expired }
        if interval <= 48 * 3_600 { return .expiringSoon }
        return .healthy
    }

    public func remainingSummary(from now: Date = Date()) -> String {
        guard let interval = remainingInterval(from: now) else { return "未检出到期时间" }
        if interval <= 0 { return "已过期，请先备份再续签" }
        let hours = Int(ceil(interval / 3_600))
        if hours < 24 {
            return "剩余约 \(max(1, hours)) 小时"
        }
        let days = Int(floor(interval / 86_400))
        let remHours = Int(floor((interval.truncatingRemainder(dividingBy: 86_400)) / 3_600))
        if remHours > 0 && days < 14 {
            return "剩余 \(days) 天 \(remHours) 小时"
        }
        return "剩余 \(days) 天"
    }
}

/// 键盘扩展权限与状态心跳（由于 iOS 禁止主 App 直接探测键盘的 hasFullAccess，由键盘在 viewWillAppear 写入共享容器供主 App 实时感知）。
struct KeyboardPermissionHeartbeat: Codable, Equatable {
    var hasFullAccess: Bool = false
    var appGroupAvailable: Bool = false
    var aiConfigured: Bool = false
    var updatedAt: Date = Date()

    static let fileName = "lingxi_keyboard_heartbeat.json"

    static func load() -> KeyboardPermissionHeartbeat? {
        AppGroup.readJSON(KeyboardPermissionHeartbeat.self, from: fileName)
    }

    @discardableResult
    static func record(hasFullAccess: Bool, aiConfigured: Bool) -> Bool {
        let heartbeat = KeyboardPermissionHeartbeat(
            hasFullAccess: hasFullAccess,
            appGroupAvailable: AppGroup.isAvailable,
            aiConfigured: aiConfigured,
            updatedAt: Date()
        )
        let ok = AppGroup.writeJSON(heartbeat, to: fileName, protected: false)
        if ok {
            AppGroupNotifications.post(AppGroupNotifications.permissionsChanged)
        }
        return ok
    }
}
