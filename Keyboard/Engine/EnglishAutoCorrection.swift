import Foundation

/// 英文按空格纠错：仅在用户主动开启 `englishAutoCorrectOnSpace` 时生效。
/// 只纠正“词典里没有、但能唯一确定为常见拼写错误”的整词；真实单词、缩写与专有名词一律不动。
enum EnglishSpaceCorrection {
    /// 常见技术缩写/短词：即使不在 en_dict 里，也不做 1-Edit 纠错（例如 ios 不能被删成 is）。
    private static let protectedAbbreviations: Set<String> = [
        "ok", "ios", "url", "api", "app", "apps", "pdf", "ppt", "doc", "xls", "zip",
        "png", "jpg", "gif", "mp3", "mp4", "wifi", "vpn", "sms", "otp", "sim", "dev",
        "env", "repo", "demo", "memo", "info", "sync", "json", "yaml", "xml", "http",
        "https", "npm", "pip", "git", "sql", "html", "css", "js", "ts", "py", "ui",
        "ux", "faq", "usb", "gps", "nfc", "uid", "pid", "cmd", "log", "src", "lib",
        "pkg", "pr", "ci", "cd", "qa", "os", "ai", "ml", "db", "vr", "ar", "ceo", "cto",
    ]

    /// 返回纠正后的整词；无法确定或不应纠正时返回 nil。
    /// - Parameter exactWord: 在英文词典里按小写查询整词，命中返回词典词形，未命中返回 nil。
    static func correction(
        for typed: String,
        exactWord: (String) -> String?,
        autoCorrections: [String: String] = PinyinEngineTables.englishAutoCorrections
    ) -> String? {
        guard typed.count >= 2, typed.count <= 20 else { return nil }
        guard typed.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }) else { return nil }
        // 全大写缩写或驼峰品牌词不自动改，避免把 iOS / GitHub / API 改坏。
        let hasInnerUppercase = typed.dropFirst().contains { $0.isUppercase }
        guard !hasInnerUppercase else { return nil }
        let lower = typed.lowercased()
        // 词典里本来就是完整合法单词：不纠错（cant / wont / ill 等真实词保持原样）。
        if exactWord(lower) != nil { return nil }
        if let mapped = autoCorrections[lower] {
            return applyCapitalization(mapped, typedFirstUppercase: typed.first?.isUppercase == true)
        }
        guard !protectedAbbreviations.contains(lower) else { return nil }
        let chars = Array(lower)

        // 1. 相邻字母颠倒：wrod -> word、emial -> email
        if chars.count >= 3 {
            for i in 0..<(chars.count - 1) where chars[i] != chars[i + 1] {
                var probe = chars
                probe.swapAt(i, i + 1)
                if let hit = exactWord(String(probe)) {
                    return applyCapitalization(hit.lowercased(), typedFirstUppercase: typed.first?.isUppercase == true)
                }
            }
        }

        // 2. 连按重复字母折叠：helllo -> hello、appple -> apple
        if chars.count >= 4 {
            var collapsed: [Character] = []
            var hadExtraRepeat = false
            for ch in chars {
                if collapsed.count >= 2 && collapsed[collapsed.count - 1] == ch && collapsed[collapsed.count - 2] == ch {
                    hadExtraRepeat = true
                    continue
                }
                collapsed.append(ch)
            }
            if hadExtraRepeat, let hit = exactWord(String(collapsed)) {
                return applyCapitalization(hit.lowercased(), typedFirstUppercase: typed.first?.isUppercase == true)
            }
        }

        // 3. 单字母误多按：keybaord 删一个字符得到 keyboard；只对较长单词启用，避免把缩写删成短词。
        if chars.count >= 5 {
            for i in 0..<chars.count {
                var probe = chars
                probe.remove(at: i)
                if let hit = exactWord(String(probe)) {
                    return applyCapitalization(hit.lowercased(), typedFirstUppercase: typed.first?.isUppercase == true)
                }
            }
        }
        return nil
    }

    private static func applyCapitalization(_ corrected: String, typedFirstUppercase: Bool) -> String {
        guard typedFirstUppercase, let first = corrected.first, first.isLowercase else { return corrected }
        return first.uppercased() + corrected.dropFirst()
    }
}
