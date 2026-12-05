import Foundation

/// 测试词库路径定位器：从测试包资源或向上遍历工作树定位 `Keyboard/Resources/pinyin.sqlite`。
enum TestDBHelper {
    static func findTestDBURL(callerFilePath: String = #filePath) -> URL? {
        if let bundled = Bundle(for: PinyinEngine.self).url(forResource: "pinyin", withExtension: "sqlite") {
            return bundled
        }
        for seed in [callerFilePath, #filePath] {
            var dir = URL(fileURLWithPath: seed).deletingLastPathComponent()
            for _ in 0..<5 {
                let candidate = dir.appendingPathComponent("Keyboard/Resources/pinyin.sqlite")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
                dir.deleteLastPathComponent()
            }
        }
        return nil
    }
}
