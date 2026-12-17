import Foundation

/// 解析 Markdown 正文里的 `[[双向链接]]`。
///
/// 支持 Obsidian 的写法：
///   `[[页面名]]`            普通链接
///   `[[页面名|显示文字]]`    带别名
///   `[[页面名#小节]]`        带标题锚点
///   `![[页面名]]`            嵌入（当前只识别，不做嵌入渲染）
enum WikiLinkParser {

    struct Ref: Hashable {
        var raw: String          // 原始 [[...]]
        var target: String       // 目标页面标题（已去掉别名和锚点）
        var alias: String?       // 显示文字
        var anchor: String?      // #小节
        var isEmbed: Bool        // 是否是 ![[...]]
        var range: Range<String.Index>
        var context: String      // 附近文字，用于反链预览
    }

    /// `[[ ... ]]`，前面可选的 `!` 表示嵌入
    private static let pattern = #"(!?)\[\[([^\[\]]+?)\]\]"#

    static func parse(_ text: String) -> [Ref] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))

        var out: [Ref] = []
        for m in matches {
            guard m.numberOfRanges >= 3,
                  let fullR = Range(m.range(at: 0), in: text),
                  let innerR = Range(m.range(at: 2), in: text) else { continue }

            let isEmbed = ns.substring(with: m.range(at: 1)).isEmpty == false
            let raw = String(text[fullR])
            let inner = String(text[innerR])

            // 拆 别名 和 锚点
            var alias: String?
            var anchor: String?
            var target = inner

            if let pipe = target.firstIndex(of: "|") {
                alias = String(target[target.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
                target = String(target[..<pipe])
            }
            if let hash = target.firstIndex(of: "#") {
                anchor = String(target[target.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
                target = String(target[..<hash])
            }
            target = target.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !target.isEmpty else { continue }

            out.append(Ref(raw: raw, target: target, alias: alias, anchor: anchor,
                           isEmbed: isEmbed, range: fullR,
                           context: contextAround(text, fullR)))
        }
        return out
    }

    /// 反链预览的上下文。
    ///
    /// 按**整行**取，而不是固定字符数 —— 固定截断会把 `[[链接]]` 从中间切断，
    /// 留下半个 `[[A/B` 这种碎片，读起来莫名其妙。
    private static func contextAround(_ text: String, _ range: Range<String.Index>) -> String {
        let lineStart = text[text.startIndex..<range.lowerBound].lastIndex(of: "\n")
            .map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(of: "\n") ?? text.endIndex

        var s = String(text[lineStart..<lineEnd])
        // 1) 完整的 [[...]] → 只留显示文字
        s = s.replacingOccurrences(of: #"!?\[\[([^\]|#]+)(\|([^\]]+))?\]\]"#,
                                   with: "$1", options: .regularExpression)
        // 2) 兜底：清掉任何残留的方括号（比如嵌套或异常写法）
        s = s.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
        // 3) 表格竖线、多余空白压平
        s = s.replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return s.count > 80 ? String(s.prefix(80)) + "…" : s
    }

    /// 正文里出现过的所有目标标题（去重）
    static func targets(in text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for r in parse(text) where !seen.contains(r.target) {
            seen.insert(r.target)
            out.append(r.target)
        }
        return out
    }
}
