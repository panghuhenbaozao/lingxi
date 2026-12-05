import Foundation

/// 数据结构版本迁移状态；遇到损坏或更高版本时进入只读安全模式，绝不静默丢弃或覆写用户原文件。
enum SchemaMigrationStatus: Equatable {
    case upToDate(version: Int)
    case migrated(from: Int, to: Int, appliedSteps: [String])
    case safeMode(reason: String, preservedBackupURL: URL?)
}

/// 版本化配置与存储架构迁移器（支持 7.0/7.1 历史格式无损升级与异常只读安全保护）。
enum SchemaMigrationEngine {
    static let currentSettingsVersion = 2

    static func migrateSettingsJSON(_ rawData: Data) -> (data: Data, status: SchemaMigrationStatus) {
        guard let obj = try? JSONSerialization.jsonObject(with: rawData),
              var dict = obj as? [String: Any] else {
            return (
                rawData,
                .safeMode(
                    reason: "设置文件无法解析为 JSON 对象，已保留原文件并进入安全保护状态。",
                    preservedBackupURL: nil
                )
            )
        }

        let existingVersion: Int
        if let num = dict["schemaVersion"] as? NSNumber,
           CFGetTypeID(num) != CFBooleanGetTypeID() {
            existingVersion = num.intValue
        } else {
            existingVersion = 0
        }

        if existingVersion > currentSettingsVersion {
            return (
                rawData,
                .safeMode(
                    reason: "设置文件版本（v\(existingVersion)）高于当前版本（v\(currentSettingsVersion)），已阻止降级覆盖。",
                    preservedBackupURL: nil
                )
            )
        }

        if existingVersion == currentSettingsVersion {
            return (rawData, .upToDate(version: currentSettingsVersion))
        }

        var steps: [String] = []
        if dict["aiAutopilotPausedKeys"] == nil {
            dict["aiAutopilotPausedKeys"] = []
            steps.append("init_autopilot_paused_keys")
        }
        if let barNum = dict["candidateBarHeight"] as? NSNumber,
           CFGetTypeID(barNum) != CFBooleanGetTypeID() {
            let clamped = min(64.0, max(44.0, barNum.doubleValue))
            if abs(clamped - barNum.doubleValue) > 0.0001 {
                dict["candidateBarHeight"] = clamped
                steps.append("clamp_candidate_bar_height")
            }
        }
        if let fontNum = dict["candidateFontSize"] as? NSNumber,
           CFGetTypeID(fontNum) != CFBooleanGetTypeID() {
            let clamped = min(22.0, max(14.0, fontNum.doubleValue))
            if abs(clamped - fontNum.doubleValue) > 0.0001 {
                dict["candidateFontSize"] = clamped
                steps.append("clamp_candidate_font_size")
            }
        }

        dict["schemaVersion"] = currentSettingsVersion
        steps.append("bump_schema_v\(currentSettingsVersion)")

        guard let encoded = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return (
                rawData,
                .safeMode(
                    reason: "设置迁移序列化失败，已保留原文件不变。",
                    preservedBackupURL: nil
                )
            )
        }

        return (encoded, .migrated(from: existingVersion, to: currentSettingsVersion, appliedSteps: steps))
    }

    @discardableResult
    static func migrateSettingsFileIfNeeded(at url: URL) -> SchemaMigrationStatus {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .upToDate(version: currentSettingsVersion)
        }
        let rawData: Data
        do {
            rawData = try Data(contentsOf: url)
        } catch {
            return .safeMode(
                reason: Redactor.redact(error.localizedDescription),
                preservedBackupURL: nil
            )
        }

        let (migratedData, status) = migrateSettingsJSON(rawData)
        switch status {
        case .upToDate:
            return status
        case .safeMode(let reason, _):
            let safeBackupURL = url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent + ".safemode.bak")
            if !FileManager.default.fileExists(atPath: safeBackupURL.path) {
                try? rawData.write(to: safeBackupURL, options: [.atomic])
            }
            return .safeMode(reason: reason, preservedBackupURL: safeBackupURL)
        case .migrated:
            let preBackupURL = url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent + ".pre-migration.bak")
            do {
                try rawData.write(to: preBackupURL, options: [.atomic])
                try migratedData.write(to: url, options: [.atomic])
                return status
            } catch {
                return .safeMode(
                    reason: Redactor.redact(error.localizedDescription),
                    preservedBackupURL: preBackupURL
                )
            }
        }
    }
}
