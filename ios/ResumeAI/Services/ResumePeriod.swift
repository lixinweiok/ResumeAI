import Foundation

/// 简历条目「时间段」的解析与排序。
///
/// 为什么需要它：知识库里写的时间是**人随手写的文本** ——
/// 「2023.04 - 2024.11」「2023年4月至今」「2023/04~2024/11」……
/// 而简历要求**时间倒序**（最近的经历在最前）。
/// 靠模型自己排不可靠（会漏、会跳），所以在 App 端做确定性排序。
enum ResumePeriod {

    /// 「至今」用的排序键 —— 比任何真实日期都大，保证它排在最前。
    static let presentKey: Double = 9_999_999

    /// 表示「至今 / 现在」的词。命中任意一个就整体当作「现在」。
    private static let presentTokens = ["至今", "现在", "在职", "今", "present", "now"]

    /// 从一段文本里找出所有「年(月)」形式的时间点。
    /// 例："2023.04 - 2024.11" → [202304, 202411]
    ///
    /// 之所以用「扫出所有时间点再取最后一个」而不是「按分隔符切两半」：
    /// 分隔符本身是有歧义的 —— `2023-04 — 2024-11` 里的 `-` 既可能是年月分隔，
    /// 也可能是区间分隔；`2023/04~2024/11` 的 `/` 同理。
    /// 切开再解析会得到 202401 这种错答案。扫时间点则对以上写法都稳。
    private static let datePattern = try! NSRegularExpression(
        pattern: #"(\d{4})\s*[.\-/年]?\s*(\d{1,2})?"#, options: []
    )

    /// 从一段**正文**里找出时间区间，返回 `YYYY-MM` 形式。
    ///
    /// 为什么需要：`PageToAtom` 以前把 `periodStart/periodEnd` 硬编码成 nil，
    /// 模型只能从摘要文字里去"猜"时间 —— 结果有的条目光有公司名、没有起止时间
    /// （用户反馈「乐学喵教育写了时间，鱼泡网没写」就是这个原因）。
    ///
    /// 规则：扫出所有「年(月)」，第一个当开始、最后一个当结束；只有一个时只填开始。
    static func firstRange(in text: String) -> (start: String, end: String?)? {
        let ns = text as NSString
        let matches = datePattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var found: [String] = []
        for m in matches {
            guard m.numberOfRanges >= 2,
                  let yearRange = Range(m.range(at: 1), in: text),
                  let year = Int(text[yearRange]),
                  (1900...2100).contains(year) else { continue }
            var month = 1
            if m.numberOfRanges >= 3, m.range(at: 2).location != NSNotFound,
               let monthRange = Range(m.range(at: 2), in: text),
               let parsed = Int(text[monthRange]), (1...12).contains(parsed) {
                month = parsed
            }
            found.append(String(format: "%04d-%02d", year, month))
        }
        guard let first = found.first else { return nil }
        // 同一个时间点重复出现（比如表格里也写了一遍）就不算区间
        let unique = found.reduce(into: [String]()) { acc, x in
            if acc.last != x { acc.append(x) }
        }
        if unique.count >= 2 { return (unique[0], unique[unique.count - 1]) }
        return (first, nil)
    }

    static func sortKey(_ period: String) -> Double? {        let text = period.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let lowered = text.lowercased()
        if presentTokens.contains(where: { lowered.contains($0) }) { return presentKey }

        let ns = text as NSString
        let matches = datePattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        // 从后往前取第一个合法的时间点 —— 也就是「结束时间」
        for m in matches.reversed() {
            guard m.numberOfRanges >= 2,
                  let yearRange = Range(m.range(at: 1), in: text),
                  let year = Int(text[yearRange]),
                  (1900...2100).contains(year) else { continue }

            var month = 1
            if m.numberOfRanges >= 3, m.range(at: 2).location != NSNotFound,
               let monthRange = Range(m.range(at: 2), in: text),
               let parsed = Int(text[monthRange]), (1...12).contains(parsed) {
                month = parsed
            }
            return Double(year * 100 + month)
        }
        return nil
    }
}

extension Array where Element == ResumeItem {

    /// 时间倒序排列。
    ///
    /// 规则（对应设计文档第六节）：
    ///   · 能解析出时间的按时间**从新到旧**
    ///   · 「至今」视为现在，排最前
    ///   · **解析不出的排最后**，并保持它们原本的相对顺序
    ///
    /// 绝不允许因为解析不出就把条目丢掉 —— 那等于替用户删了经历。
    func sortedByPeriodDesc() -> [ResumeItem] {
        enumerated()
            .sorted { lhs, rhs in
                let a = ResumePeriod.sortKey(lhs.element.period)
                let b = ResumePeriod.sortKey(rhs.element.period)
                switch (a, b) {
                case let (x?, y?):
                    return x == y ? lhs.offset < rhs.offset : x > y
                case (_?, nil):
                    return true                     // 能解析的排前面
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset  // 都解析不出 → 保持原顺序
                }
            }
            .map(\.element)
    }
}
