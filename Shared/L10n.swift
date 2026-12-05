import Foundation

/// 本地化脚手架：新增面向用户的文案统一经 `L10n.tr(_:fallback:)`，为后续多语言 String Catalog 留门。
enum L10n {
    static func tr(_ key: String, fallback: String, bundle: Bundle = .main) -> String {
        guard !key.isEmpty else { return fallback }
        let localized = NSLocalizedString(key, tableName: nil, bundle: bundle, value: key, comment: "")
        return localized == key ? fallback : localized
    }
}
