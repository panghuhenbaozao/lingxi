import Foundation
import XCTest

/// 引擎评测测试类：在真实 Swift PinyinEngine + SQLite 词库上跑 Tools/eval/out/inputs.tsv，
/// 产出与 Python 原型同 schema 的指标 JSON / Markdown，作为「打字聪明程度」的权威基线。
///
/// 设计要点：
/// - 默认跳过（不影响现有 LingxiTests 速度）；仅当环境变量 LINGXI_EVAL_FULL=1 时执行全量评测。
/// - 输出目录由 LINGXI_EVAL_OUT 指定，缺省写到仓库 build/eval-out/。
/// - 只做测量，不改排序、不改语言模型；指标退化由 CI 的 compare_baseline 步骤判定，不在此硬断言。
/// - 配置（重要，避免数字失真）：
///   * 干净方案（quanpin/xiaohe/t9/jianpin）：用 LingxiSettings() 默认值，仅关 userLearningEnabled（冷启动）。
///     不擅自打开任何模糊音开关，与用户开箱默认一致，也与 Python 原型对齐。
///   * 错拼行跑两种配置各一遍：(a) 默认配置（typoCorrection/fuzzyFallback，开箱即用）；
///     (b) 只开与该行混淆类型对应的那一个模糊音开关（衡量用户开启该模糊音后的上限）。
///     键盘误触类（adjacent/drop）无对应模糊音开关，(b) 记 N/A。
///   * 所有改动过的字段与配置说明写入 JSON 的 config 字段。
final class EngineEvalTests: XCTestCase {

    private static let schemeQuanpin: InputScheme = .quanpin
    private static let schemeXiaohe: InputScheme = .xiaohe

    // MARK: - 路径定位

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/
            .deletingLastPathComponent()   // repo root
    }

    private func findInputsTSV() -> URL? {
        let candidates: [URL?] = [
            repoRoot().appendingPathComponent("Tools/eval/out/inputs.tsv"),
            Bundle(for: PinyinEngine.self).url(forResource: "inputs", withExtension: "tsv"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    private func findTestDBURL() -> URL? {
        if let bundled = Bundle(for: PinyinEngine.self).url(forResource: "pinyin", withExtension: "sqlite") {
            return bundled
        }
        let repoRelative = repoRoot().appendingPathComponent("Keyboard/Resources/pinyin.sqlite")
        return FileManager.default.fileExists(atPath: repoRelative.path) ? repoRelative : nil
    }

    private func evalOutDir() -> URL {
        if let env = ProcessInfo.processInfo.environment["LINGXI_EVAL_OUT"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return repoRoot().appendingPathComponent("build/eval-out")
    }

    // MARK: - 配置

    /// 干净方案配置：LingxiSettings 默认值，仅关 userLearningEnabled（冷启动，不引入个人学习词）。
    /// 不改动任何模糊音开关，贴近用户开箱默认。
    private func defaultSettings() -> LingxiSettings {
        var s = LingxiSettings()
        s.userLearningEnabled = false
        return s
    }

    /// 错拼配置 (b)：默认配置基础上，只开与该混淆类型对应的那一个模糊音开关。
    /// 键盘误触类（adjacent/drop）无对应开关，返回 nil（(b) 记 N/A）。
    private func fuzzySingleSettings(ftype: String) -> LingxiSettings? {
        var s = defaultSettings()
        switch ftype {
        case "zh_z": s.fuzzy.zhZ = true
        case "ch_c": s.fuzzy.chC = true
        case "sh_s": s.fuzzy.shS = true
        case "n_l": s.fuzzy.nl = true
        case "in_ing": s.fuzzy.inIng = true
        case "en_eng": s.fuzzy.enEng = true
        default: return nil   // adjacent / drop：无模糊音开关
        }
        return s
    }

    private static func configDescription(clean: Bool, ftype: String) -> String {
        if clean { return "default" }
        if let _ = EngineEvalTests().fuzzySingleSettings(ftype: ftype) {
            return "fuzzy_single:\(ftype)"
        }
        return "default(no_switch:\(ftype))"
    }

    // MARK: - 解码

    private func decode(engine: PinyinEngine, scheme: String, raw: String, settings: LingxiSettings) -> [String] {
        if scheme == "t9" {
            return engine.queryT9(digits: raw, lockedSyllables: [], settings: settings, limit: 30).candidates.map(\.word)
        }
        let effective = (scheme == "xiaohe") ? EngineEvalTests.schemeXiaohe : EngineEvalTests.schemeQuanpin
        var s = settings
        s.inputScheme = effective
        return engine.query(raw: raw, settings: s, limit: 30).candidates.map(\.word)
    }

    // MARK: - 指标

    private static func isHan(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
    }

    private static func targetHan(_ sentence: String) -> String {
        String(sentence.filter(isHan))
    }

    /// 最长匹配分段选词模拟：返回 (选词次数, 是否拼完)。
    private func selectionsToType(engine: PinyinEngine, scheme: String, input: String,
                                  sylLens: [Int], target: String, settings: LingxiSettings) -> (Int, Bool) {
        var pos = 0
        let n = target.count
        var selections = 0
        while pos < n {
            let inputPos = sylLens.prefix(pos).reduce(0, +)
            let start = input.index(input.startIndex, offsetBy: inputPos)
            guard start < input.endIndex else {
                return (selections + (n - pos), false)
            }
            let remaining = String(input[start...])
            let cands = decode(engine: engine, scheme: scheme, raw: remaining, settings: settings)
            let remainingTarget = String(target[target.index(target.startIndex, offsetBy: pos)...])
            var best = ""
            for w in cands where !w.isEmpty && remainingTarget.hasPrefix(w) && w.count > best.count {
                best = w
            }
            if !best.isEmpty {
                pos += best.count
                selections += 1
            } else {
                return (n + 1, false)
            }
        }
        return (selections, true)
    }

    // MARK: - 测试

    private struct Rec {
        let category: String
        let scheme: String
        let bucket: String
        let fuzzyType: String
        let config: String
        let top1: Int
        let top5: Int
        let selections: Int
        let completion: Int
        let latency: Double
    }

    private static func roundDigits(_ value: Double, _ digits: Int) -> Double {
        let factor = pow(10.0, Double(digits))
        return (value * factor).rounded() / factor
    }

    func testEngineEvalBaselineSweep() throws {
        guard ProcessInfo.processInfo.environment["LINGXI_EVAL_FULL"] == "1" else {
            throw XCTSkip("设置 LINGXI_EVAL_FULL=1 以运行全量引擎评测（默认跳过，保持测试套件速度）")
        }
        let inputsURL = try XCTUnwrap(findInputsTSV(), "找不到 Tools/eval/out/inputs.tsv，请先运行 Tools/eval/gen_inputs.py")
        let dbURL = try XCTUnwrap(findTestDBURL(), "找不到 pinyin.sqlite 测试词库")

        let raw = try String(contentsOf: inputsURL, encoding: .utf8)
        let engine = PinyinEngine(databaseURL: dbURL)

        var records: [Rec] = []
        var parsed = 0

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "\t")
            if parts.count < 7 { continue }
            let sentence = parts[0]
            let category = parts[1]
            let scheme = parts[2]
            let input = parts[3]
            let bucket = parts[4]
            let ftype = parts[5]
            let sylLens = parts[6].split(separator: ",").compactMap { Int($0) }

            let target = EngineEvalTests.targetHan(sentence)
            if target.isEmpty || input.isEmpty { continue }

            // 自检：音节长度列之和必须等于输入串长度（输入串为纯 ASCII，每字符 1 键）。
            let lensSum = sylLens.reduce(0, +)
            if lensSum != input.count {
                XCTFail("音节长度列之和(\(lensSum)) != 输入串长度(\(input.count))：\(sentence) 方案=\(scheme)")
                return
            }

            if scheme == "quanpin_fuzzy" {
                // 错拼行：配置 (a) 默认 + 配置 (b) 单一模糊音（若有开关）
                let def = defaultSettings()
                let t0a = Date()
                let candsA = decode(engine: engine, scheme: scheme, raw: input, settings: def)
                let latA = Date().timeIntervalSince(t0a)
                let (selA, compA) = selectionsToType(engine: engine, scheme: scheme, input: input,
                                                    sylLens: sylLens, target: target, settings: def)
                records.append(Rec(category: category, scheme: scheme, bucket: bucket, fuzzyType: ftype,
                                   config: "default", top1: (candsA.first == target) ? 1 : 0,
                                   top5: candsA.prefix(5).contains(target) ? 1 : 0,
                                   selections: selA, completion: compA ? 1 : 0, latency: latA))

                if let single = fuzzySingleSettings(ftype: ftype) {
                    let t0b = Date()
                    let candsB = decode(engine: engine, scheme: scheme, raw: input, settings: single)
                    let latB = Date().timeIntervalSince(t0b)
                    let (selB, compB) = selectionsToType(engine: engine, scheme: scheme, input: input,
                                                        sylLens: sylLens, target: target, settings: single)
                    records.append(Rec(category: category, scheme: scheme, bucket: bucket, fuzzyType: ftype,
                                       config: "fuzzy_single:\(ftype)", top1: (candsB.first == target) ? 1 : 0,
                                       top5: candsB.prefix(5).contains(target) ? 1 : 0,
                                       selections: selB, completion: compB ? 1 : 0, latency: latB))
                }
                parsed += 1
            } else {
                // 干净方案：默认配置
                let def = defaultSettings()
                let t0 = Date()
                let cands = decode(engine: engine, scheme: scheme, raw: input, settings: def)
                let latency = Date().timeIntervalSince(t0)
                let (sel, comp) = selectionsToType(engine: engine, scheme: scheme, input: input,
                                                   sylLens: sylLens, target: target, settings: def)
                records.append(Rec(category: category, scheme: scheme, bucket: bucket, fuzzyType: "",
                                   config: "default", top1: (cands.first == target) ? 1 : 0,
                                   top5: cands.prefix(5).contains(target) ? 1 : 0,
                                   selections: sel, completion: comp ? 1 : 0, latency: latency))
                parsed += 1
            }
        }

        XCTAssertGreaterThan(parsed, 0, "评测输入为空，未产生任何记录")

        let result = buildResult(records: records, totalParsed: parsed)
        writeOutputs(result: result)
    }

    // MARK: - 聚合与输出

    private struct Agg {
        var n = 0
        var top1Sum = 0
        var top5Sum = 0
        var compSum = 0
        var selectionsSum = 0.0
        var latencies: [Double] = []
        func metrics() -> [String: Any] {
            guard n > 0 else { return [:] }
            let latencies = self.latencies.sorted()
            let p50 = latencies[latencies.count / 2]
            let p95Index = min(latencies.count - 1, Int(Double(latencies.count - 1) * 0.95))
            let p95 = latencies[p95Index]
            return [
                "n": n,
                "top1": EngineEvalTests.roundDigits(Double(top1Sum) / Double(n), 4),
                "top5": EngineEvalTests.roundDigits(Double(top5Sum) / Double(n), 4),
                "completion": EngineEvalTests.roundDigits(Double(compSum) / Double(n), 4),
                "avg_selections": EngineEvalTests.roundDigits(selectionsSum / Double(n), 3),
                "latency_p50_us": Int(p50 * 1_000_000),
                "latency_p95_us": Int(p95 * 1_000_000),
            ]
        }
    }

    private func aggregate(_ recs: [Rec]) -> Agg {
        var a = Agg()
        for r in recs {
            a.n += 1
            a.top1Sum += r.top1
            a.top5Sum += r.top5
            a.compSum += r.completion
            a.selectionsSum += Double(r.selections)
            a.latencies.append(r.latency)
        }
        return a
    }

    private func buildResult(records: [Rec], totalParsed: Int) -> [String: Any] {
        // 干净方案：仅 default 配置
        var byScheme: [String: [Rec]] = [:]
        var byCategory: [String: [Rec]] = [:]
        var byGroup: [String: [Rec]] = [:]
        // 错拼：按 混淆类型 × 配置 分组
        var fuzzyByKey: [String: [Rec]] = [:]
        for r in records {
            if r.scheme == "quanpin_fuzzy" {
                fuzzyByKey["\(r.fuzzyType)|\(r.config)", default: []].append(r)
                continue
            }
            byScheme[r.scheme, default: []].append(r)
            byCategory[r.category, default: []].append(r)
            byGroup["\(r.category)\t\(r.scheme)\t\(r.bucket)", default: []].append(r)
        }

        let groupList = byGroup.map { (key, recs) -> [String: Any] in
            let parts = key.components(separatedBy: "\t")
            var g: [String: Any] = ["category": parts[0], "scheme": parts[1], "bucket": parts[2]]
            for (k, v) in aggregate(recs).metrics() { g[k] = v }
            return g
        }.sorted { lhs, rhs in
            if lhs["category"] as? String ?? "" != rhs["category"] as? String ?? "" {
                return (lhs["category"] as? String ?? "") < (rhs["category"] as? String ?? "")
            }
            if lhs["scheme"] as? String ?? "" != rhs["scheme"] as? String ?? "" {
                return (lhs["scheme"] as? String ?? "") < (rhs["scheme"] as? String ?? "")
            }
            return (lhs["bucket"] as? String ?? "") < (rhs["bucket"] as? String ?? "")
        }

        let fuzzyTypeList = fuzzyByKey.map { (key, recs) -> [String: Any] in
            let parts = key.components(separatedBy: "|")
            var g: [String: Any] = ["fuzzy_type": parts[0], "config": parts[1]]
            for (k, v) in aggregate(recs).metrics() { g[k] = v }
            return g
        }.sorted { $0["fuzzy_type"] as? String ?? "" < $1["fuzzy_type"] as? String ?? "" }

        return [
            "engine": "swift",
            "engine_note": "Swift PinyinEngine v4 + pinyin.sqlite，权威基线数字。",
            "config": [
                "clean_schemes": "LingxiSettings 默认值，仅 userLearningEnabled=false（冷启动）；未改动任何模糊音开关",
                "fuzzy_config_a": "默认配置（typoCorrection/fuzzyFallback，开箱即用）",
                "fuzzy_config_b": "只开与该行混淆类型对应的单一模糊音开关；键盘误触类(adjacent/drop)无开关，记 N/A",
            ],
            "db": "Keyboard/Resources/pinyin.sqlite",
            "total_rows": totalParsed,
            "overall": aggregate(records).metrics(),
            "by_scheme": byScheme.mapValues { aggregate($0).metrics() },
            "by_category": byCategory.mapValues { aggregate($0).metrics() },
            "groups": groupList,
            "fuzzy_by_type": fuzzyTypeList,
        ]
    }

    private func writeOutputs(result: [String: Any]) {
        let dir = evalOutDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let jsonData = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? jsonData.write(to: dir.appendingPathComponent("metrics_swift.json"))

        var lines: [String] = ["# Swift 引擎评测指标（权威基线）", "",
                               "- 引擎：swift PinyinEngine v4",
                               "- 评测行数：\(result["total_rows"] as? Int ?? 0)", ""]
        lines.append("## 干净方案（默认配置）")
        lines.append("| 方案 | n | Top-1 | Top-5 | 完成率 | 平均选词 | p50(µs) | p95(µs) |")
        lines.append("|---|---|---|---|---|---|---|---|")
        if let byScheme = result["by_scheme"] as? [String: [String: Any]] {
            for (k, v) in byScheme.sorted(by: { $0.key < $1.key }) {
                lines.append(metricRow(scheme: k, v: v))
            }
        }
        lines.append("")
        lines.append("## 错拼按混淆类型 × 配置")
        lines.append("| 混淆类型 | 配置 | n | Top-1 | Top-5 | 完成率 | 平均选词 |")
        lines.append("|---|---|---|---|---|---|---|")
        if let fuzzy = result["fuzzy_by_type"] as? [[String: Any]] {
            for g in fuzzy {
                let t = g["fuzzy_type"] as? String ?? ""
                let c = g["config"] as? String ?? ""
                let n = g["n"] as? Int ?? 0
                let top1 = g["top1"] as? Double ?? 0
                let top5 = g["top5"] as? Double ?? 0
                let comp = g["completion"] as? Double ?? 0
                let sel = g["avg_selections"] as? Double ?? 0
                lines.append("| \(t) | \(c) | \(n) | \(String(format: "%.3f", top1)) | \(String(format: "%.3f", top5)) | \(String(format: "%.3f", comp)) | \(String(format: "%.2f", sel)) |")
            }
        }
        try? lines.joined(separator: "\n").appending("\n").write(
            to: dir.appendingPathComponent("metrics_swift.md"), atomically: true, encoding: .utf8)
    }

    private func metricRow(scheme: String, v: [String: Any]) -> String {
        let n = v["n"] as? Int ?? 0
        let top1 = v["top1"] as? Double ?? 0
        let top5 = v["top5"] as? Double ?? 0
        let comp = v["completion"] as? Double ?? 0
        let sel = v["avg_selections"] as? Double ?? 0
        let p50 = v["latency_p50_us"] as? Int ?? 0
        let p95 = v["latency_p95_us"] as? Int ?? 0
        return "| \(scheme) | \(n) | \(String(format: "%.3f", top1)) | \(String(format: "%.3f", top5)) | \(String(format: "%.3f", comp)) | \(String(format: "%.2f", sel)) | \(p50) | \(p95) |"
    }
}
