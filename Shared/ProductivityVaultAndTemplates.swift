import CryptoKit
import Foundation
import Security

// MARK: - 1. 动态变量快捷短语引擎（借鉴 azooKey：支持 {{日期}} / {{时间}} / {{星期}} / {{剪贴板}} / {{选中文字}}）

enum DynamicTemplateEngine {
    static let availableTokens: [(token: String, label: String)] = [
        ("{{日期}}", "今日日期"),
        ("{{时间}}", "当前时间"),
        ("{{星期}}", "星期几"),
        ("{{年月}}", "当前年月"),
        ("{{当前城市}}", "实时城市"),
        ("{{当前区县}}", "实时区县"),
        ("{{当前位置}}", "实时地址"),
        ("{{剪贴板}}", "最新剪贴板"),
        ("{{选中文字}}", "选中内容"),
        ("{{随机问候}}", "时段问候"),
    ]

    private static let formatterLock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "HH:mm"; return f
    }()
    private static let ymFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy年MM月"; return f
    }()
    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let weekdays = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]

    static func containsVariables(_ text: String) -> Bool {
        text.contains("{{") && text.contains("}}")
    }

    static func render(
        _ template: String,
        clipboard: String? = nil,
        selectedText: String? = nil,
        now: Date = Date(),
        allowClipboard: Bool = true,
        allowGeo: Bool = true,
        isSecureField: Bool = false
    ) -> String {
        guard containsVariables(template) else { return template }
        var output = template

        if output.contains("{{日期}}") || output.contains("{{时间}}") || output.contains("{{年月}}") {
            formatterLock.lock()
            let dateStr = dateFormatter.string(from: now)
            let timeStr = timeFormatter.string(from: now)
            let ymStr = ymFormatter.string(from: now)
            formatterLock.unlock()
            output = output
                .replacingOccurrences(of: "{{日期}}", with: dateStr)
                .replacingOccurrences(of: "{{时间}}", with: timeStr)
                .replacingOccurrences(of: "{{年月}}", with: ymStr)
        }

        if output.contains("{{星期}}") || output.contains("{{随机问候}}") {
            let wdIdx = max(0, min(6, gregorianCalendar.component(.weekday, from: now) - 1))
            let hour = gregorianCalendar.component(.hour, from: now)
            let greeting: String
            switch hour {
            case 5..<11: greeting = "早上好"
            case 11..<14: greeting = "中午好"
            case 14..<18: greeting = "下午好"
            case 18..<23: greeting = "晚上好"
            default: greeting = "夜深了注意休息"
            }
            output = output
                .replacingOccurrences(of: "{{星期}}", with: weekdays[wdIdx])
                .replacingOccurrences(of: "{{随机问候}}", with: greeting)
        }

        if output.contains("{{剪贴板}}") {
            let clipText: String
            if let explicit = clipboard {
                clipText = explicit
            } else if allowClipboard,
                      !isSecureField,
                      PrivacyGate.allows(.readClipboardHistory, in: PrivacyContext(isFullAccess: true, isIncognito: LingxiSettings.load().incognitoModeEnabled, isSecureField: isSecureField)),
                      let candidate = ClipboardStore.items().first?.text,
                      !ClipboardClassifier.isSensitiveContent(candidate) {
                clipText = candidate
            } else {
                clipText = ""
            }
            output = output.replacingOccurrences(of: "{{剪贴板}}", with: clipText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if output.contains("{{选中文字}}") {
            let sel = (selectedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            output = output.replacingOccurrences(of: "{{选中文字}}", with: sel)
        }

        if output.contains("{{当前") {
            let geo = (allowGeo && !isSecureField) ? GeoLocationContext.load() : GeoLocationContext()
            output = output
                .replacingOccurrences(of: "{{当前城市}}", with: geo.shortCityName)
                .replacingOccurrences(of: "{{当前区县}}", with: geo.district.isEmpty ? geo.shortCityName : geo.district)
                .replacingOccurrences(of: "{{当前街道}}", with: geo.street)
                .replacingOccurrences(of: "{{当前位置}}", with: geo.fullDisplayAddress)
        }

        return output
    }
}

// MARK: - 2. 一键排版微整形工具箱（盘古空格 / 去多余空行 / 编号清单 / 财务大写金额）

enum TextFormatterToolbox {
    private static let panguRegexes: [(NSRegularExpression, String)] = {
        let defs: [(String, String)] = [
            ("([\\p{Han}])([A-Za-z0-9@#\\$%\\^&\\*\\(])", "$1 $2"),
            ("([A-Za-z0-9!\\)\\?%])([\\p{Han}])", "$1 $2"),
        ]
        return defs.compactMap { pat, rep in
            guard let rx = try? NSRegularExpression(pattern: pat) else { return nil }
            return (rx, rep)
        }
    }()

    /// 中文与英文/数字之间自动插入标准盘古空格。
    static func addPanguSpaces(_ text: String) -> String {
        var out = text
        for (regex, rep) in panguRegexes {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: rep)
        }
        return out
    }

    /// 清除复制网页/PDF 带来的碎片空行与多余首尾空白。
    static func collapseBlankLines(_ text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// 将多行文本一键整理为「1. 2. 3.」有序编号清单。
    static func toNumberedList(_ text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    /// 将多行文本一键整理为「• 」项目符号清单。
    static func toBulletList(_ text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.map { $0.hasPrefix("•") ? $0 : "• \($0)" }.joined(separator: "\n")
    }

    /// 将阿拉伯金额转换为中文财务大写（如 12800 -> 壹万贰仟捌佰元整）。
    static func amountToChineseCapital(_ rawAmount: Double) -> String {
        guard rawAmount >= 0, rawAmount < 1_000_000_000_000 else { return "" }
        let digits = ["零", "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖"]
        let smallUnits = ["", "拾", "佰", "仟"]
        let bigUnits = ["", "万", "亿"]

        let totalFen = Int64((rawAmount * 100.0).rounded())
        let yuan = totalFen / 100
        let jiao = Int((totalFen % 100) / 10)
        let fen = Int(totalFen % 10)

        var intPart = ""
        if yuan == 0 {
            intPart = "零"
        } else {
            var remaining = yuan
            var groupIndex = 0
            var needZero = false
            while remaining > 0 {
                let section = Int(remaining % 10000)
                if section > 0 {
                    var secStr = ""
                    var secZero = false
                    var s = section
                    for pos in 0..<4 {
                        let d = s % 10
                        if d == 0 {
                            if !secStr.isEmpty { secZero = true }
                        } else {
                            if secZero {
                                secStr = digits[0] + secStr
                                secZero = false
                            }
                            secStr = digits[d] + smallUnits[pos] + secStr
                        }
                        s /= 10
                        if s == 0 { break }
                    }
                    if needZero && !intPart.hasPrefix("零") {
                        intPart = "零" + intPart
                    }
                    intPart = secStr + bigUnits[groupIndex] + intPart
                    needZero = section < 1000
                } else {
                    if !intPart.isEmpty { needZero = true }
                }
                remaining /= 10000
                groupIndex += 1
            }
        }

        if jiao == 0 && fen == 0 {
            return "\(intPart)元整"
        }
        var decPart = ""
        if jiao > 0 { decPart += "\(digits[jiao])角" }
        else if yuan > 0 { decPart += "零" }
        if fen > 0 { decPart += "\(digits[fen])分" }
        return "\(intPart)元\(decPart)"
    }
}

// MARK: - 3. 本地 Face ID 敏感信息安全保险箱（100% 留存本机受保护容器，绝不上云、绝不污染剪贴板）

struct SecureVaultItem: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var category: String
    var value: String
    var updatedAt: Int = Int(Date().timeIntervalSince1970)

    init(id: String = UUID().uuidString, title: String, category: String = "证件/账务", value: String) {
        self.id = id
        self.title = title
        self.category = category
        self.value = value
        self.updatedAt = Int(Date().timeIntervalSince1970)
    }

    /// 列表预览脱敏展示（仅露首尾 2~3 字符）
    var maskedPreview: String {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count <= 4 { return String(repeating: "•", count: max(2, t.count)) }
        let head = t.prefix(2)
        let tail = t.suffix(2)
        return "\(head)••••\(tail)"
    }
}

enum SecureSnippetVault {
    private static let fileName = "lingxi_local_secure_vault.json"
    private static let magicHeader = Data("LXV1".utf8)
    private static let keychainService = "com.lingxi.ime.vault"
    private static let keychainAccount = "vault_master_key_v1"

    /// 纯函数：用 256 位对称密钥将保险箱条目数组封装为 `LXV1` + AES-256-GCM 密文信封（便于单元测试）。
    static func sealItems(_ items: [SecureVaultItem], key: SymmetricKey) throws -> Data {
        let plain = try JSONEncoder().encode(items)
        guard let combined = try AES.GCM.seal(plain, using: key).combined else {
            throw SyncCrypto.CryptoError.sealFailed
        }
        return magicHeader + combined
    }

    /// 纯函数：解密 `LXV1` 密文信封；若传入历史明文 JSON 则兼容解码，确保平滑升级零丢数据。
    static func openItems(_ raw: Data, key: SymmetricKey?) throws -> [SecureVaultItem] {
        if raw.starts(with: magicHeader) {
            guard let key else { throw SyncCrypto.CryptoError.decryptFailed }
            let boxData = Data(raw.dropFirst(magicHeader.count))
            let box = try AES.GCM.SealedBox(combined: boxData)
            let plain = try AES.GCM.open(box, using: key)
            return try JSONDecoder().decode([SecureVaultItem].self, from: plain)
        }
        // 兼容历史明文格式
        return try JSONDecoder().decode([SecureVaultItem].self, from: raw)
    }

    private static func loadOrCreateKeychainKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let keyData = item as? Data,
           keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        let fresh = SymmetricKey(size: .bits256)
        let keyData = fresh.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return status == errSecSuccess ? fresh : nil
    }

    private static func loadAllIfReadable() -> [SecureVaultItem]? {
        let url = AppGroup.fileURL(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let raw = try? Data(contentsOf: url) else { return nil }
        if raw.isEmpty { return [] }
        let key = loadOrCreateKeychainKey()
        guard let items = try? openItems(raw, key: key) else { return nil }
        if !raw.starts(with: magicHeader), key != nil {
            _ = saveAll(items)
        }
        return items
    }

    static func loadAll() -> [SecureVaultItem] {
        loadAllIfReadable() ?? []
    }

    @discardableResult
    static func saveAll(_ items: [SecureVaultItem]) -> Bool {
        let url = AppGroup.fileURL(fileName)
        guard let key = loadOrCreateKeychainKey(),
              let sealed = try? sealItems(items, key: key) else {
            // 严禁在 Keychain 不可用时降级明文落盘敏感保险箱数据
            return false
        }
        do {
            try sealed.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func upsert(_ item: SecureVaultItem) -> Bool {
        guard var list = loadAllIfReadable() else { return false }
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
        } else {
            list.insert(item, at: 0)
        }
        return saveAll(list)
    }

    @discardableResult
    static func delete(id: String) -> Bool {
        guard var list = loadAllIfReadable() else { return false }
        list.removeAll { $0.id == id }
        return saveAll(list)
    }
}

// MARK: - 4. 26 键手型触控落点偏移自学习校准器（Touch Heatmap & Auto-Hitbox Calibration）

struct KeyTouchOffsetStat: Codable, Equatable {
    var count: Int = 0
    var avgDX: Double = 0
    var avgDY: Double = 0
}

struct TouchCalibrationProfile: Codable, Equatable {
    var perKey: [String: KeyTouchOffsetStat] = [:]
    var geometryContext: String?
    var calibrationApplied: Bool = true
    var updatedAt: Int = Int(Date().timeIntervalSince1970)
}

/// 纯函数手型偏移洞察摘要（供「指尖热力星座图」与单测共用，不存任何输入内容）。
struct TouchDriftInsight: Equatable {
    struct DriftedKey: Identifiable, Equatable {
        let key: String
        let count: Int
        let avgDX: Double
        let avgDY: Double
        let magnitude: Double

        var id: String { key }

        var arrowSymbol: String {
            guard magnitude >= 0.8 else { return "•" }
            // 标准八方位等分（每扇区 45°，边界 tan(67.5°) ≈ 2.414）
            if abs(avgDX) >= abs(avgDY) * 2.414 {
                return avgDX > 0 ? "→" : "←"
            }
            if abs(avgDY) >= abs(avgDX) * 2.414 {
                return avgDY > 0 ? "↓" : "↑"
            }
            if avgDX > 0 {
                return avgDY > 0 ? "↘" : "↗"
            }
            return avgDY > 0 ? "↙" : "↖"
        }

        var directionLabel: String {
            guard magnitude >= 0.8 else { return "居中稳定" }
            var parts: [String] = []
            if abs(avgDX) >= 0.6 {
                parts.append(String(format: "向%@偏 %.1fpt", avgDX > 0 ? "右" : "左", abs(avgDX)))
            }
            if abs(avgDY) >= 0.6 {
                parts.append(String(format: "向%@偏 %.1fpt", avgDY > 0 ? "下" : "上", abs(avgDY)))
            }
            return parts.isEmpty ? "居中稳定" : parts.joined(separator: " · ")
        }
    }

    let totalSamples: Int
    let calibratedKeyCount: Int
    let averageDriftPt: Double
    let dominantBiasSummary: String
    let topDriftedKeys: [DriftedKey]

    static func analyze(_ profile: TouchCalibrationProfile, minSamples: Int = 5) -> TouchDriftInsight {
        let totalSamples = profile.perKey.values.reduce(0) { $0 + $1.count }
        let calibrated: [DriftedKey] = profile.perKey.compactMap { key, stat in
            guard key.count == 1, stat.count >= minSamples else { return nil }
            let mag = hypot(stat.avgDX, stat.avgDY)
            return DriftedKey(key: key.lowercased(), count: stat.count, avgDX: stat.avgDX, avgDY: stat.avgDY, magnitude: mag)
        }.sorted { a, b in
            if abs(a.magnitude - b.magnitude) > 0.01 { return a.magnitude > b.magnitude }
            return a.count > b.count
        }

        guard !calibrated.isEmpty else {
            let msg = totalSamples == 0
                ? "尚未采集到落点样本，日常使用 26 键打字后将自动绘制你的指尖星座。"
                : "已采集 \(totalSamples) 次击键，单键满 \(minSamples) 次后即点亮星座向量。"
            return TouchDriftInsight(
                totalSamples: totalSamples,
                calibratedKeyCount: 0,
                averageDriftPt: 0,
                dominantBiasSummary: msg,
                topDriftedKeys: []
            )
        }

        let weightedDenom = Double(calibrated.reduce(0) { $0 + $1.count })
        let meanDX = calibrated.reduce(0.0) { $0 + $1.avgDX * Double($1.count) } / max(1, weightedDenom)
        let meanDY = calibrated.reduce(0.0) { $0 + $1.avgDY * Double($1.count) } / max(1, weightedDenom)
        let avgMag = calibrated.reduce(0.0) { $0 + $1.magnitude } / Double(calibrated.count)

        let bias: String
        if hypot(meanDX, meanDY) < 0.8 {
            bias = String(format: "整体落点居中稳定（均值偏移 %.1fpt）", avgMag)
        } else {
            let h = abs(meanDX) >= 0.5 ? (meanDX > 0 ? "偏右" : "偏左") : ""
            let v = abs(meanDY) >= 0.5 ? (meanDY > 0 ? "偏下" : "偏上") : ""
            bias = String(format: "习惯落点整体%@%@（平均偏移 %.1fpt，热区已自动补偿）", h, v, avgMag)
        }

        return TouchDriftInsight(
            totalSamples: totalSamples,
            calibratedKeyCount: calibrated.count,
            averageDriftPt: avgMag,
            dominantBiasSummary: bias,
            topDriftedKeys: Array(calibrated.prefix(4))
        )
    }
}

final class TouchOffsetCalibrator {
    static let shared = TouchOffsetCalibrator()
    private static let fileName = "lingxi_touch_calibration.json"
    private let queue = DispatchQueue(label: "com.lingxi.touchcalib", qos: .utility)
    private var profile: TouchCalibrationProfile
    private var pendingWrites = 0
    private var loadedStamp: String?

    init() {
        self.profile = AppGroup.readJSON(TouchCalibrationProfile.self, from: Self.fileName) ?? TouchCalibrationProfile()
        self.loadedStamp = AppGroup.fileStamp(of: Self.fileName)
    }

    func currentProfile() -> TouchCalibrationProfile {
        queue.sync {
            refreshFromDiskIfNeeded()
            return profile
        }
    }

    private func refreshFromDiskIfNeeded() {
        guard pendingWrites == 0 else { return }
        let stamp = AppGroup.fileStamp(of: Self.fileName)
        guard stamp != loadedStamp else { return }
        profile = AppGroup.readJSON(TouchCalibrationProfile.self, from: Self.fileName) ?? TouchCalibrationProfile()
        loadedStamp = stamp
    }

    private func saveProfile() {
        if AppGroup.writeJSON(profile, to: Self.fileName) {
            pendingWrites = 0
            loadedStamp = AppGroup.fileStamp(of: Self.fileName)
        }
    }

    func setGeometryContext(_ context: String) {
        queue.sync {
            refreshFromDiskIfNeeded()
            guard profile.geometryContext != context else { return }
            let applied = profile.calibrationApplied
            profile = TouchCalibrationProfile()
            profile.geometryContext = context
            profile.calibrationApplied = applied
            pendingWrites = 0
            saveProfile()
        }
    }

    /// 记录用户点击某字母键中心点的 (dx, dy) 偏差（单位：pt），指数滑动平均收敛手型偏移。
    func recordTouch(key: String, dx: Double, dy: Double) {
        let k = key.lowercased()
        guard k.count == 1, let letter = k.first, letter >= "a", letter <= "z",
              dx.isFinite, dy.isFinite, abs(dx) <= 22, abs(dy) <= 22 else { return }
        queue.async {
            self.refreshFromDiskIfNeeded()
            var stat = self.profile.perKey[k] ?? KeyTouchOffsetStat()
            let alpha = stat.count < 12 ? (1.0 / Double(stat.count + 1)) : 0.08
            stat.count += 1
            stat.avgDX = ((stat.avgDX * (1.0 - alpha) + dx * alpha) * 100).rounded() / 100
            stat.avgDY = ((stat.avgDY * (1.0 - alpha) + dy * alpha) * 100).rounded() / 100
            self.profile.perKey[k] = stat
            self.profile.updatedAt = Int(Date().timeIntervalSince1970)
            self.pendingWrites += 1
            if self.pendingWrites >= 16 {
                self.saveProfile()
            }
        }
    }

    func flush() {
        queue.sync {
            refreshFromDiskIfNeeded()
            saveProfile()
        }
    }

    func reset() {
        queue.sync {
            profile = TouchCalibrationProfile()
            pendingWrites = 0
            saveProfile()
        }
    }

    func setApplied(_ enabled: Bool) {
        queue.sync {
            refreshFromDiskIfNeeded()
            profile.calibrationApplied = enabled
            saveProfile()
        }
    }

    /// 返回某键的微调偏移量（限制在 ±6pt 防止过度偏移）。
    func offset(for key: String) -> (dx: Double, dy: Double) {
        queue.sync {
            refreshFromDiskIfNeeded()
            guard profile.calibrationApplied, let s = profile.perKey[key.lowercased()], s.count >= 5 else {
                return (0, 0)
            }
            return (max(-6, min(6, s.avgDX)), max(-6, min(6, s.avgDY)))
        }
    }

    /// 导出当前所有已收敛字母键的轻量偏移快照（限制在 ±4.5pt），供 26 键触摸热路径零锁查表使用。
    func offsetSnapshot(minSamples: Int = 5, maxClamp: Double = 4.5) -> [Character: (dx: Double, dy: Double)] {
        queue.sync {
            refreshFromDiskIfNeeded()
            guard profile.calibrationApplied else { return [:] }
            var out: [Character: (dx: Double, dy: Double)] = [:]
            for (k, stat) in profile.perKey where k.count == 1 && stat.count >= minSamples {
                guard let ch = k.lowercased().first else { continue }
                let cx = max(-maxClamp, min(maxClamp, stat.avgDX))
                let cy = max(-maxClamp, min(maxClamp, stat.avgDY))
                if abs(cx) >= 0.35 || abs(cy) >= 0.35 {
                    out[ch] = (cx, cy)
                }
            }
            return out
        }
    }
}

// MARK: - 5. 零体积汉字四声调识别器（基于系统原生 CoreFoundation 转写，覆盖全部 20,000+ 汉字）

enum MandarinTone: Int, CaseIterable, Identifiable {
    case all = 0
    case first = 1
    case second = 2
    case third = 3
    case fourth = 4

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .first: return "一声 ¯"
        case .second: return "二声 ´"
        case .third: return "三声 ˇ"
        case .fourth: return "四声 ˋ"
        }
    }
}

enum PinyinToneClassifier {
    private static let cacheLock = NSLock()
    private static var cache: [Character: Int] = [:]

    /// 返回汉字的主读音声调（1=阴平, 2=阳平, 3=上声, 4=去声, 0=轻声/非汉字）。
    static func tone(for word: String) -> Int {
        guard word.count == 1, let ch = word.first else { return 0 }
        cacheLock.lock()
        let hit = cache[ch]
        cacheLock.unlock()
        if let hit { return hit }
        let latin = String(ch).applyingTransform(.toLatin, reverse: false) ?? ""
        let detected = detectToneFromMarkedPinyin(latin)
        cacheLock.lock()
        if cache.count < 4096 { cache[ch] = detected }
        cacheLock.unlock()
        return detected
    }

    static func detectToneFromMarkedPinyin(_ marked: String) -> Int {
        for scalar in marked.unicodeScalars {
            switch scalar {
            case "ā", "ē", "ī", "ō", "ū", "ǖ": return 1
            case "á", "é", "í", "ó", "ú", "ǘ": return 2
            case "ǎ", "ě", "ǐ", "ǒ", "ǔ", "ǚ": return 3
            case "à", "è", "ì", "ò", "ù", "ǜ": return 4
            default: break
            }
        }
        return 0
    }
}

// MARK: - 6. 拼音音节条确定性左对齐紧凑布局引擎（杜绝 UIStackView 拉宽导致音节满屏乱跑）

struct ComposingSyllableRect: Equatable {
    let x: Double
    let width: Double
}

enum ComposingSyllableLayout {
    /// 纯确定性从左向右紧凑排版：绝不随容器宽度拉伸音节或分隔符，确保拼音在任意字数下都紧贴左侧稳定显示。
    static func computeHorizontalFrames(
        itemWidths: [Double],
        spacing: Double = 1.0
    ) -> (rects: [ComposingSyllableRect], totalWidth: Double) {
        var rects: [ComposingSyllableRect] = []
        rects.reserveCapacity(itemWidths.count)
        var cursor = 0.0
        for (idx, rawW) in itemWidths.enumerated() {
            let w = max(1.0, ceil(rawW))
            if idx > 0 { cursor += spacing }
            rects.append(ComposingSyllableRect(x: cursor, width: w))
            cursor += w
        }
        return (rects, cursor)
    }
}
