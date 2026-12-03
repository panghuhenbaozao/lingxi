import Foundation
import XCTest

/// 使用真实 Swift PinyinEngine + SQLite 词库全量跑通 Tools/data/wowtype/regress.tsv 黄金回归集。
/// 保证 Swift 原生引擎与 Python 原型在精确词保护、儿化音、中英混排、上文消歧、纠错、双拼和热词上完全一致。
final class EngineGoldenTests: XCTestCase {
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

    private func findRegressTSVURL() -> URL? {
        if let bundled = Bundle(for: EngineGoldenTests.self).url(forResource: "regress", withExtension: "tsv") {
            return bundled
        }
        let repoRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tools/data/wowtype/regress.tsv")
        return FileManager.default.fileExists(atPath: repoRelative.path) ? repoRelative : nil
    }

    func testWowTypeGoldenRegressSuiteAllCasesPassOnSwiftEngine() throws {
        let dbURL = try XCTUnwrap(findTestDBURL(), "找不到 pinyin.sqlite 测试词库")
        let tsvURL = try XCTUnwrap(findRegressTSVURL(), "找不到 Tools/data/wowtype/regress.tsv 回归集")
        let rawContent = try String(contentsOf: tsvURL, encoding: .utf8)

        let engine = PinyinEngine(databaseURL: dbURL)
        var total = 0
        var failures: [String] = []

        for rawLine in rawContent.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 2 else { continue }
            let input = parts[0]
            let expects = parts[1].components(separatedBy: "|").filter { !$0.isEmpty }
            let context = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
            let attr = parts.count > 3 ? parts[3] : ""

            var scheme: InputScheme = .quanpin
            var topN = 1
            var exactAt: Int?
            var beforeSingle = false

            for token in attr.split(whereSeparator: { $0.isWhitespace }) {
                let tok = String(token)
                if tok.hasPrefix("top="), let n = Int(tok.dropFirst(4)) {
                    topN = max(1, n)
                } else if tok.hasPrefix("at="), let n = Int(tok.dropFirst(3)) {
                    exactAt = max(1, n)
                } else if tok == "before-single" {
                    beforeSingle = true
                } else if tok.hasPrefix("sp=") {
                    let schemeID = String(tok.dropFirst(3))
                    if let parsed = InputScheme(rawValue: schemeID) {
                        scheme = parsed
                    }
                }
            }

            var settings = LingxiSettings()
            settings.inputScheme = scheme
            settings.userLearningEnabled = false
            settings.bigramPredictionEnabled = true
            settings.typoCorrectionEnabled = true
            settings.smartEnglishCandidate = true

            engine.invalidateCache()
            let (_, candidates, _) = engine.query(
                raw: input,
                settings: settings,
                contextBeforeCursor: context,
                limit: 20
            )
            let words = candidates.map(\.word)

            let passed: Bool
            if let exactAt {
                passed = words.count >= exactAt && expects.contains(words[exactAt - 1])
            } else if beforeSingle {
                let firstSingle = words.firstIndex { $0.count == 1 } ?? words.count
                let prefixWords = Array(words.prefix(firstSingle))
                passed = expects.contains { prefixWords.contains($0) }
            } else {
                let prefixWords = Array(words.prefix(topN))
                passed = expects.contains { prefixWords.contains($0) }
            }

            total += 1
            if !passed {
                let gotPreview = words.prefix(6).joined(separator: ",")
                failures.append("MISS \(input) ctx=\(context ?? "") attr=\(attr) expect=\(expects.joined(separator: "|")) got=[\(gotPreview)]")
            }
        }

        XCTAssertGreaterThanOrEqual(total, 60, "regress.tsv 回归集用例数量异常偏少")
        XCTAssertTrue(
            failures.isEmpty,
            "Swift PinyinEngine WowType 回归集失败 \(failures.count)/\(total) 条:\n" + failures.joined(separator: "\n")
        )
    }
}
