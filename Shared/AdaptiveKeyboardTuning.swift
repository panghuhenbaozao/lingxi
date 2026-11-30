import Foundation
import CoreFoundation

extension AIAutopilotController {
    static let geometryKeys: Set<String> = ["keyboardHeightOffset", "keySpacingScale", "candidateFontSize"]

    private struct SizingTrial: Codable {
        let previousValue: String
        let adjustedValue: String
        let baselineEventID: Int64
        let baselineBackspaceRate: Double
        let context: String
    }

    private static func sizingContext(_ settings: LingxiSettings) -> String {
        "\(settings.inputScheme.rawValue)|\(settings.layoutMode.rawValue)|\(settings.heightPreset.rawValue)|\(settings.handedness.rawValue)|\(settings.showNumberRow)|\(settings.keyboardHeightOffset)|\(settings.keySpacingScale)|\(settings.candidateFontSize)"
    }

    static func readSettingValue(_ key: String, from settings: LingxiSettings) -> String? {
        if let value = readSettingBool(key, from: settings) { return value ? "开" : "关" }
        switch key {
        case "keyboardHeightOffset": return String(settings.keyboardHeightOffset)
        case "keySpacingScale": return String(settings.keySpacingScale)
        case "candidateFontSize": return String(settings.candidateFontSize)
        default: return nil
        }
    }

    @discardableResult
    static func writeSettingValue(_ key: String, value: String, into settings: inout LingxiSettings) -> Bool {
        if readSettingBool(key, from: settings) != nil {
            guard ["开", "关", "true", "false"].contains(value) else { return false }
            return writeSettingBool(key, value: value == "开" || value == "true", into: &settings)
        }
        guard let number = Double(value), number.isFinite else { return false }
        switch key {
        case "keyboardHeightOffset" where (-12...24).contains(number): settings.keyboardHeightOffset = number
        case "keySpacingScale" where (0.75...1.25).contains(number): settings.keySpacingScale = number
        case "candidateFontSize" where (14...22).contains(number): settings.candidateFontSize = number
        default: return false
        }
        return true
    }

    static func jsonSettingValue(_ value: Any?) -> String? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "开" : "关" }
            return number.doubleValue.isFinite ? number.stringValue : nil
        }
        return value as? String
    }

    static func canAdjust(_ key: String, settings: LingxiSettings, db: AICognitiveMemoryDB) -> Bool {
        guard settings.aiAutopilotMode != .off, settings.userLearningEnabled, !settings.incognitoModeEnabled,
              !settings.aiAutopilotPausedKeys.contains(key),
              db.getMeta("autopilot_paused_\(key)") != "1" else { return false }
        if geometryKeys.contains(key) {
            guard !settings.elderCareModeEnabled else { return false }
            let last = Double(db.getMeta("last_geometry_adjustment_at") ?? "0") ?? 0
            return Date().timeIntervalSince1970 - last >= 86400
        }
        return true
    }

    static func boundedAutomaticValue(_ value: String, key: String, settings: LingxiSettings) -> String? {
        var probe = settings
        guard writeSettingValue(key, value: value, into: &probe) else { return nil }
        guard geometryKeys.contains(key), let target = Double(value),
              let currentString = readSettingValue(key, from: settings), let current = Double(currentString) else {
            return readSettingValue(key, from: probe)
        }
        let step: Double = key == "keyboardHeightOffset" ? 4 : (key == "keySpacingScale" ? 0.05 : 1)
        let next = (max(current - step, min(current + step, target)) * 100).rounded() / 100
        return String(next)
    }

    static func recordAppliedChange(_ change: AutopilotProposedChange, db: AICognitiveMemoryDB, source: String,
                                    settings: LingxiSettings? = nil) {
        db.insertDecision(AutopilotDecisionRecord(
            settingKey: change.settingKey, settingTitle: change.settingTitle,
            oldValue: change.currentValue, newValue: change.targetValue, reason: change.reason,
            evidence: change.evidence, confidence: change.confidence, source: source
        ))
        if geometryKeys.contains(change.settingKey) {
            db.setMeta("last_geometry_adjustment_at", value: String(Date().timeIntervalSince1970))
            if change.isTrialRollback {
                db.setMeta("geometry_trial_\(change.settingKey)", value: "")
                db.setMeta("autopilot_paused_\(change.settingKey)", value: "1")
            } else if let settings, let baseline = db.typingObservationWindow(), baseline.chars >= 200 {
                let trial = SizingTrial(previousValue: change.currentValue, adjustedValue: change.targetValue,
                    baselineEventID: baseline.lastID, baselineBackspaceRate: Double(baseline.backspaces) / Double(baseline.chars),
                    context: sizingContext(settings))
                if let data = try? JSONEncoder().encode(trial), let encoded = String(data: data, encoding: .utf8) {
                    db.setMeta("geometry_trial_\(change.settingKey)", value: encoded)
                }
            }
        }
    }

    static func reviewGeometryTrials(settings: LingxiSettings, db: AICognitiveMemoryDB) -> [AutopilotProposedChange] {
        guard settings.aiAutopilotMode != .off, settings.userLearningEnabled,
              !settings.incognitoModeEnabled, !settings.elderCareModeEnabled else { return [] }
        var proposals: [AutopilotProposedChange] = []
        for key in geometryKeys.sorted() {
            guard let encoded = db.getMeta("geometry_trial_\(key)"), !encoded.isEmpty else { continue }
            guard let data = encoded.data(using: .utf8),
                  let trial = try? JSONDecoder().decode(SizingTrial.self, from: data) else {
                db.setMeta("geometry_trial_\(key)", value: "")
                continue
            }
            guard trial.context == sizingContext(settings), readSettingValue(key, from: settings) == trial.adjustedValue,
                  !settings.aiAutopilotPausedKeys.contains(key), db.getMeta("autopilot_paused_\(key)") != "1",
                  let recent = db.typingObservationWindow(afterID: trial.baselineEventID) else {
                db.setMeta("geometry_trial_\(key)", value: "")
                continue
            }
            guard recent.chars >= 200,
                  canAdjust(key, settings: settings, db: db) else { continue }
            let recentRate = Double(recent.backspaces) / Double(recent.chars)
            let worseThreshold = trial.baselineBackspaceRate + max(0.03, trial.baselineBackspaceRate * 0.2)
            if recentRate >= worseThreshold {
                proposals.append(.init(settingKey: key, settingTitle: settingTitles[key] ?? key,
                    currentValue: trial.adjustedValue, targetValue: trial.previousValue,
                    reason: "试调后新样本的退格率上升，恢复原值并暂停此项自动调整",
                    evidence: "新增 \(recent.chars) 字；退格率参考 \(Int((trial.baselineBackspaceRate * 100).rounded()))%，观察期 \(Int((recentRate * 100).rounded()))%（仅作代理指标）",
                    confidence: 0.8, isTrialRollback: true))
            } else {
                db.setMeta("geometry_trial_\(key)", value: "")
            }
        }
        return proposals
    }

    static func mergingChanges(from original: LingxiSettings, proposed: LingxiSettings,
                               into current: LingxiSettings) -> LingxiSettings {
        guard current.aiAutopilotMode == original.aiAutopilotMode, current.aiAutopilotMode != .off,
              current.userLearningEnabled, !current.incognitoModeEnabled, current.inputScheme == original.inputScheme,
              current.layoutMode == original.layoutMode, current.heightPreset == original.heightPreset,
              current.showNumberRow == original.showNumberRow,
              current.handedness == original.handedness else { return current }
        var result = current
        for key in settingTitles.keys {
            guard let before = readSettingValue(key, from: original),
                  let after = readSettingValue(key, from: proposed), before != after,
                  readSettingValue(key, from: current) == before,
                  !current.aiAutopilotPausedKeys.contains(key),
                  !(current.elderCareModeEnabled && geometryKeys.contains(key)) else { continue }
            _ = writeSettingValue(key, value: after, into: &result)
        }
        return result
    }

    static func geometryProposals(settings: LingxiSettings, habit: UserTypingHabitProfile,
                                  touch: TouchCalibrationProfile, db: AICognitiveMemoryDB) -> [AutopilotProposedChange] {
        guard settings.layoutMode == .qwerty26, !settings.elderCareModeEnabled,
              habit.totalSessions >= 3, habit.totalChars >= 200,
              habit.backspaceRate.isFinite, habit.backspaceRate >= 0.15,
              (db.typingObservationWindow()?.chars ?? 0) >= 200,
              !geometryKeys.contains(where: { !(db.getMeta("geometry_trial_\($0)") ?? "").isEmpty }) else { return [] }
        let samples = touch.perKey.values.filter { $0.count >= 8 && $0.avgDX.isFinite && $0.avgDY.isFinite }
        let count = samples.reduce(0) { $0 + $1.count }
        // Aggregate offsets describe reach, not proven wrong-key selections.
        guard count >= 120 else { return [] }
        let dx = samples.reduce(0.0) { $0 + abs($1.avgDX) * Double($1.count) } / Double(count)
        let dy = samples.reduce(0.0) { $0 + abs($1.avgDY) * Double($1.count) } / Double(count)
        let evidence = "有效触点 \(count) 次，退格率 \(Int(habit.backspaceRate * 100))%"
        var proposals: [AutopilotProposedChange] = []
        func propose(_ key: String, target: Double, reason: String) {
            guard canAdjust(key, settings: settings, db: db),
                  let current = readSettingValue(key, from: settings),
                  let next = boundedAutomaticValue(String(target), key: key, settings: settings),
                  Double(next) != Double(current) else { return }
            proposals.append(.init(settingKey: key, settingTitle: settingTitles[key] ?? key,
                                   currentValue: current, targetValue: next, reason: reason,
                                   evidence: evidence, confidence: 0.8))
        }
        if dy >= 3, settings.keyboardHeightOffset < 8 {
            propose("keyboardHeightOffset", target: 8, reason: "触点纵向偏移且退格较多，逐步增高按键供你试用")
        }
        if dx >= 3, settings.keySpacingScale > 0.9 {
            propose("keySpacingScale", target: 0.9, reason: "触点横向偏移且退格较多，略减间距以扩大键面")
        }
        // Keep one dimension stable while observing another.
        return Array(proposals.prefix(1))
    }
}
