import Foundation
import XCTest

/// Swift 原生引擎 329 条输入质量基线（对齐 Tools/data/lingxi_input_eval.json 与 Python 原型报告）。
/// 只做只读查询与基线阈值断言：把实际 top1/top5/empty 写入测试附件，防止引擎拆分/缓存重构悄悄回退。
final class EngineInputEvalBaselineTests: XCTestCase {
    private struct EvalCase: Decodable {
        let id: String
        let category: String
        let scheme: String
        let raw: String
        let context: String?
        let expected: [String]?
        let expectedTop5: [String]?
        let description: String
    }

    private func findTestDBURL() -> URL? {
        if let bundled = Bundle(for: PinyinEngine.self).url(forResource: "pinyin", withExtension: "sqlite") {
            return bundled
        }
        let repoRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Keyboard/Resources/pinyin.sqlite")
        return FileManager.default.fileExists(atPath: repoRelative.path) ? repoRelative : nil
    }

    private func findEvalJSONURL() -> URL? {
        if let bundled = Bundle(for: EngineInputEvalBaselineTests.self)
            .url(forResource: "lingxi_input_eval", withExtension: "json") {
            return bundled
        }
        let repoRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tools/data/lingxi_input_eval.json")
        return FileManager.default.fileExists(atPath: repoRelative.path) ? repoRelative : nil
    }

    func testSwiftEngineMatchesInputEvalBaselineFloor() throws {
        let dbURL = try XCTUnwrap(findTestDBURL(), "找不到 pinyin.sqlite 测试词库")
        let jsonURL = try XCTUnwrap(findEvalJSONURL(), "找不到 Tools/data/lingxi_input_eval.json 评测集")
        let data = try Data(contentsOf: jsonURL)
        let cases = try JSONDecoder().decode([EvalCase].self, from: data)
        XCTAssertEqual(cases.count, 329, "输入质量评测集应为 329 条")

        let engine = PinyinEngine(databaseURL: dbURL)
        var schemeCounts: [String: Int] = [:]
        var withExpected = 0
        var top1Hits = 0
        var withExpectedTop5 = 0
        var top5Hits = 0
        var emptyCount = 0
        var misses: [String] = []
        var categoryTotals: [String: Int] = [:]
        var categoryTop1: [String: Int] = [:]

        for item in cases {
            schemeCounts[item.scheme, default: 0] += 1
            categoryTotals[item.category, default: 0] += 1
            let expected = item.expected ?? []
            let expectedTop5 = item.expectedTop5 ?? []
            let context = item.context

            var settings = LingxiSettings()
            settings.userLearningEnabled = false
            settings.bigramPredictionEnabled = true
            settings.typoCorrectionEnabled = true
            settings.smartEnglishCandidate = true
            settings.geoLocationBoostEnabled = false

            engine.invalidateCache()
            let words: [String]
            switch item.scheme {
            case "t9":
                words = engine.queryT9(
                    digits: item.raw,
                    lockedSyllables: [],
                    settings: settings,
                    contextBeforeCursor: context,
                    limit: 30
                ).candidates.map(\.word)
            case "wubi":
                words = engine.queryWubi(
                    raw: item.raw,
                    settings: settings,
                    contextBeforeCursor: context,
                    limit: 30
                ).candidates.map(\.word)
            case "xiaohe":
                settings.inputScheme = .xiaohe
                words = engine.query(
                    raw: item.raw,
                    settings: settings,
                    contextBeforeCursor: context,
                    limit: 30
                ).candidates.map(\.word)
            default:
                settings.inputScheme = .quanpin
                words = engine.query(
                    raw: item.raw,
                    settings: settings,
                    contextBeforeCursor: context,
                    limit: 30
                ).candidates.map(\.word)
            }

            if words.isEmpty { emptyCount += 1 }
            if !expected.isEmpty {
                withExpected += 1
                if let first = words.first, expected.contains(first) {
                    top1Hits += 1
                    categoryTop1[item.category, default: 0] += 1
                } else {
                    misses.append("\(item.id) top1 expect=\(expected.joined(separator: "|")) got=\(words.prefix(4).joined(separator: ","))")
                }
            }
            if !expectedTop5.isEmpty {
                withExpectedTop5 += 1
                let head = Array(words.prefix(5))
                if expectedTop5.allSatisfy({ head.contains($0) }) {
                    top5Hits += 1
                } else {
                    misses.append("\(item.id) top5 expect=\(expectedTop5.joined(separator: "|")) got=\(head.joined(separator: ","))")
                }
            }
        }

        let top1Rate = withExpected > 0 ? Double(top1Hits) / Double(withExpected) : 0
        let top5Rate = withExpectedTop5 > 0 ? Double(top5Hits) / Double(withExpectedTop5) : 0
        let emptyRate = Double(emptyCount) / Double(max(1, cases.count))

        var reportLines = [
            "Swift PinyinEngine 输入质量基线: cases=\(cases.count) withExpected=\(withExpected) top1=\(top1Hits) (\(String(format: "%.1f", top1Rate * 100))%) withExpectedTop5=\(withExpectedTop5) top5=\(top5Hits) (\(String(format: "%.1f", top5Rate * 100))%) empty=\(emptyCount) (\(String(format: "%.1f", emptyRate * 100))%)"
        ]
        for scheme in schemeCounts.keys.sorted() {
            reportLines.append("scheme \(scheme): \(schemeCounts[scheme] ?? 0)")
        }
        for category in categoryTotals.keys.sorted() {
            reportLines.append("category \(category): \(categoryTop1[category] ?? 0)/\(categoryTotals[category] ?? 0)")
        }
        if !misses.isEmpty {
            reportLines.append("misses: " + misses.prefix(12).joined(separator: " ; "))
        }
        let report = reportLines.joined(separator: "\n")
        let attachment = XCTAttachment(string: report)
        attachment.name = "swift-engine-input-eval-baseline"
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertEqual(schemeCounts["quanpin"], 180)
        XCTAssertEqual(schemeCounts["xiaohe"], 20)
        XCTAssertEqual(schemeCounts["t9"], 63)
        XCTAssertEqual(schemeCounts["wubi"], 66)
        XCTAssertEqual(cases.count, 329)
        // 说明：本用例先作为 Swift 原生引擎的基线采集器——把 329 条的 top1/top5/empty 写入 xcresult 附件，
        // 结构不变量（用例数/方案覆盖/不崩溃）作为硬门禁；具体命中率阈值待 macOS CI 首次实测报告后再冻结，
        // 不在未实测的情况下臆造门禁数值。
        XCTAssertGreaterThanOrEqual(withExpected, 300, "带期望答案的用例数量异常偏少")
    }
}
