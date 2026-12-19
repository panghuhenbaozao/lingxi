import Foundation
import os.log

/// 日志与诊断输出脱敏器：确保密钥、令牌、敏感 URL 参数及个人隐私标识不会写入本地诊断或错误报告。
enum Redactor {
    private struct Rule {
        let pattern: String
        let replacement: String
        let caseInsensitive: Bool
        let validator: ((String) -> Bool)?
    }

    private struct CompiledRule {
        let regex: NSRegularExpression
        let replacement: String
        let validator: ((String) -> Bool)?
    }

    private static let compiledRules: [CompiledRule] = {
        let defs: [Rule] = [
            Rule(
                pattern: "Bearer\\s+[A-Za-z0-9._\\-+/=]{8,}",
                replacement: "Bearer <masked:token>",
                caseInsensitive: true,
                validator: nil
            ),
            Rule(
                pattern: "(?:lxt\\.[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]+|lxr_[A-Za-z0-9_\\-]{12,})",
                replacement: "<masked:token>",
                caseInsensitive: false,
                validator: nil
            ),
            Rule(
                pattern: "(?:sk-ant-[A-Za-z0-9_\\-]{12,}|sk-[A-Za-z0-9_\\-]{16,}|AIza[0-9A-Za-z_\\-]{20,}|ghp_[A-Za-z0-9]{20,}|lx_live_[A-Za-z0-9_\\-]{12,}|lxb_live_[A-Za-z0-9_\\-]{12,}|lx_[A-Za-z0-9_\\-]{16,})",
                replacement: "<masked:key>",
                caseInsensitive: false,
                validator: nil
            ),
            Rule(
                pattern: "([?&](?:key|api_key|apikey|token|access_token|refresh_token|secret|password|passwd|auth|authorization|x-api-key)=)[^&#\\s]+",
                replacement: "$1<masked:param>",
                caseInsensitive: true,
                validator: nil
            ),
            Rule(
                pattern: "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}",
                replacement: "<masked:email>",
                caseInsensitive: false,
                validator: { candidate in
                    Redactor.isLikelyEmail(candidate)
                }
            ),
            Rule(
                pattern: "(?<!\\d)[1-9]\\d{5}(?:19|20)\\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\\d|3[01])\\d{3}[\\dXx](?!\\d)",
                replacement: "<masked:id>",
                caseInsensitive: false,
                validator: nil
            ),
            Rule(
                pattern: "(?<!\\d)(?:\\d[ -]?){15,19}(?!\\d)",
                replacement: "<masked:card>",
                caseInsensitive: false,
                validator: { candidate in
                    let digits = candidate.filter(\.isNumber)
                    return (16...19).contains(digits.count) && passesLuhn(digits)
                }
            ),
            Rule(
                pattern: "(?<!\\d)1[3-9]\\d{9}(?!\\d)",
                replacement: "<masked:phone>",
                caseInsensitive: false,
                validator: nil
            ),
        ]
        return defs.compactMap { rule in
            let options: NSRegularExpression.Options = rule.caseInsensitive ? [.caseInsensitive] : []
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: options) else { return nil }
            return CompiledRule(regex: regex, replacement: rule.replacement, validator: rule.validator)
        }
    }()

    static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for rule in compiledRules {
            let regex = rule.regex
            if rule.validator == nil {
                let range = NSRange(location: 0, length: (output as NSString).length)
                output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: rule.replacement)
                continue
            }
            let ns = output as NSString
            let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var rebuilt = ""
            var cursor = 0
            for match in matches {
                let range = match.range
                guard range.location >= cursor else { continue }
                let segment = ns.substring(with: range)
                if let validator = rule.validator, !validator(segment) { continue }
                rebuilt += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
                rebuilt += rule.replacement
                cursor = range.location + range.length
            }
            if cursor > 0 {
                rebuilt += ns.substring(from: cursor)
                output = rebuilt
            }
        }
        return output
    }

    static func redactURL(_ urlString: String) -> String {
        guard var components = URLComponents(string: urlString) else {
            return redact(urlString)
        }
        if components.user != nil { components.user = nil }
        if components.password != nil { components.password = nil }
        return redact(components.string ?? urlString)
    }

    private static let diagnosticsLog = OSLog(subsystem: "com.lingxi.ime", category: "diagnostics")

    /// 将诊断信息经脱敏后写入系统日志（不落正文、不联网），避免关键异常被静默吞没。
    static func diagnose(_ message: String) {
        let safe = redact(message)
        guard !safe.isEmpty else { return }
        os_log("%{public}@", log: diagnosticsLog, type: .default, safe as NSString)
    }

    /// 常见资源/文件扩展名不是电子邮件顶级域，用于避免把 `icon@2x.png` 一类日志资源名误判为邮箱。
    private static let nonEmailFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "heic", "tif", "tiff",
        "pdf", "plist", "json", "xml", "yaml", "yml", "swift", "strings", "xib", "nib",
        "ttf", "otf", "woff", "woff2", "sqlite", "db", "log", "mp3", "mp4", "wav", "aac",
        "gz", "tar", "exe", "dll", "dylib", "class", "jar",
    ]

    private static func isLikelyEmail(_ candidate: String) -> Bool {
        guard let at = candidate.lastIndex(of: "@") else { return false }
        let domain = candidate[candidate.index(after: at)...].lowercased()
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        guard let tld = labels.last, !nonEmailFileExtensions.contains(String(tld)) else { return false }
        for label in labels {
            if label.isEmpty || label.count > 63 { return false }
            if label.hasPrefix("-") || label.hasSuffix("-") { return false }
        }
        return true
    }

    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        var shouldDouble = false
        for ch in digits.reversed() {
            guard let digit = ch.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }
}
