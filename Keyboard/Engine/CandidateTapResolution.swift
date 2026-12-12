import Foundation

/// 候选栏点击的解析结果。
///
/// 候选计算是异步的：用户看到并点下去的那份候选列表，与控制器随后同步重算出来的列表
/// **不一定相同**（内容与顺序都可能变）。因此一次点击必须解析成「用户点到的那一个候选」本身，
/// 而不是一个下标——用旧下标去索引刷新后的新列表，上屏的会是用户并没有看到的那个词
/// （错词上屏 / 吞字）。
enum CandidateTapResolution {

    struct Resolved: Equatable {
        /// 用户点到的那一个候选（点击那一刻候选栏持有的那份列表里的元素）
        let candidate: PinyinCandidate
        /// 点击发生时的排位，用于「候选排位」统计
        let rank: Int
    }

    /// 用候选栏**自己持有的那份列表**解析下标。越界返回 nil（视为无效点击，直接丢弃）。
    static func resolve(tappedCandidates: [PinyinCandidate], tag: Int) -> Resolved? {
        guard tag >= 0, tag < tappedCandidates.count else { return nil }
        return Resolved(candidate: tappedCandidates[tag], rank: tag)
    }
}
