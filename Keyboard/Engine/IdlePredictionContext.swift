import Foundation

/// 闲置联想（两词之间的预测条）的上文处理。
///
/// 为什么需要它：候选排序阶段引擎已经会拿光标前 1~4 字做上文消歧（`PinyinEngine.contextBonusMap`，
/// 越长的匹配权重越高）；但闲置联想此前只拿「刚上屏的那一个词」去查下一词，
/// 上文信息基本浪费了。打完「今天天气」后，它只知道上一个词是「天气」，不知道前面还有「今天」。
///
/// 这个类型把「从光标前文本里取哪些上文片段、各给多大权重」抽成纯函数，
/// 让闲置联想和排序阶段用同一套上文观，且可以直接单元测试。
///
/// 隐私：只接收调用方传入的字符串，自己不读取任何宿主内容，也不落盘。
enum IdlePredictionContext {
    /// 一段可用于预测的上文片段及其权重。
    struct Key: Equatable {
        /// 上文片段（纯汉字后缀）。
        let text: String
        /// 越长的片段权重越高，取值范围 (0, 1]。
        let weight: Double
        /// 片段包含的汉字数。
        let length: Int
    }

    /// 最多回看的汉字数。与引擎 `contextBonusMap` 的 4 字窗口保持一致，再长就没有对应的二元数据了。
    static let maxLookback = 4

    /// 单个片段能参与预测的最小汉字数。
    static let minimumKeyLength = 1

    /// 从光标前文本提取上文片段，按权重从高到低排列。
    ///
    /// 规则：取光标前**末尾连续的汉字**（最多 4 个），生成它的全部后缀，从长到短。
    /// 遇到标点、空白、换行、数字即截断——跨句子做预测没有意义，
    /// 上一句的结尾不该影响下一句的开头。
    ///
    /// 例：输入「你好，今天天气」→ 连续汉字是「今天天气」→ 得到「今天天气」「天天气」「天气」「气」。
    /// 输入「今天天气，」→ 末尾是标点，没有连续汉字 → 得到空数组。
    ///
    /// - Parameter beforeCursor: 光标前文本。可以为 nil 或空。
    /// - Returns: 片段数组；没有可用上文时返回空数组。
    static func keys(fromBeforeCursor beforeCursor: String?) -> [Key] {
        guard let beforeCursor, !beforeCursor.isEmpty else { return [] }

        // 1. 只看光标前的有限长度，避免对超长文本做无谓扫描。
        let window = beforeCursor.suffix(64)

        // 2. 从末尾向前收集连续汉字，遇到任何非汉字即停。
        var han: [Character] = []
        for ch in window.reversed() {
            guard ch.isHanCharacter else { break }
            han.append(ch)
            if han.count >= maxLookback { break }
        }
        guard han.count >= minimumKeyLength else { return [] }

        // 3. 还原为正序（上面是倒序收集的），从长到短生成后缀。
        let ordered = Array(han.reversed())
        var out: [Key] = []
        out.reserveCapacity(ordered.count)
        for length in stride(from: ordered.count, through: minimumKeyLength, by: -1) {
            let text = String(ordered.suffix(length))
            guard !text.isEmpty else { continue }
            out.append(Key(text: text, weight: weight(forLength: length), length: length))
        }
        return out
    }

    /// 片段权重：1 字 0.60，2 字 ≈ 0.733，3 字 ≈ 0.867，4 字 1.0。
    ///
    /// 在「保底值」与 1.0 之间按字数线性递增。**刻意不用指数曲线**：上文往往只有 1~2 个字可用，
    /// 指数曲线会把它们的权重压到 0.05~0.14，使预测在最常见的情形下反而被压没。
    /// 保底 0.6 保证「哪怕只知道一个字」也给出有意义的预测，长上文则在其基础上加成。
    static let minimumWeight = 0.6

    static func weight(forLength length: Int) -> Double {
        guard length >= minimumKeyLength, length <= maxLookback else { return 0 }
        guard maxLookback > minimumKeyLength else { return 1 }
        let progress = Double(length - minimumKeyLength) / Double(maxLookback - minimumKeyLength)
        return minimumWeight + (1.0 - minimumWeight) * progress
    }

    /// 最贴近光标的完整上文（最长的片段）。没有任何片段时返回 nil。
    static func primaryText(fromBeforeCursor beforeCursor: String?) -> String? {
        keys(fromBeforeCursor: beforeCursor).first?.text
    }

    /// 这个字符串是否**完全**由汉字组成。调用方用它来判断一段文字能否当作上文，
    /// 例如 `lastCommittedWord` 可能是刚输入的单个标点或字母，那就不该拿去做预测。
    /// 汉字的判定与 `keys(fromBeforeCursor:)` 用同一个来源，保证两处口径一致。
    static func isEntirelyHan(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy(\.isHanCharacter)
    }
}

/// 本文件内部使用的汉字判定。限制为 fileprivate，避免给 `Character` 增加全局可见的通用名称。
private extension Character {
    /// 是否为 CJK 统一表意文字（基本区）。与引擎 `contextBonusMap` 使用的范围一致。
    var isHanCharacter: Bool {
        guard let scalar = unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(scalar)
    }
}
