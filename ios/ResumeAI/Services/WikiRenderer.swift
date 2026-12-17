import Foundation
import SwiftUI

/// 把页面正文渲染成可点击的富文本。
///
/// 为什么不能只用 `AttributedString(markdown:)`：
/// 它要么用完整模式（会吞掉换行、块级元素结构丢失），要么用 `inlineOnly`（表格/标题/列表全不渲染）。
/// 所以这里**自己切块**：块级元素交给原生 SwiftUI 视图渲染，行内元素（`[[链接]]`、**加粗**）走 AttributedString。
///
/// 好处：不用 WebView，纯原生、可选中、性能好。
enum WikiRenderer {

    static let scheme = "wiki"

    // MARK: - 块级解析

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullets([String])
        case ordered([String])
        case quote(String)
        case table(headers: [String], rows: [[String]])
        case code(String)
        case divider
    }

    static func parseBlocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0

        func flushParagraph(_ buf: inout [String]) {
            let text = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            buf = []
        }

        var para: [String] = []

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            // 空行
            if line.isEmpty { flushParagraph(&para); i += 1; continue }

            // 代码块 ```
            if line.hasPrefix("```") {
                flushParagraph(&para)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i]); i += 1
                }
                i += 1 // 跳过结束的 ```
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }

            // 分隔线
            if line == "---" || line == "***" || line == "___" {
                flushParagraph(&para); blocks.append(.divider); i += 1; continue
            }

            // 标题
            if let m = firstMatch(line, #"^(#{1,6})\s+(.*)$"#) {
                flushParagraph(&para)
                blocks.append(.heading(level: m[0].count, text: m[1]))
                i += 1; continue
            }

            // 表格：当前行像表头，下一行是 |---|
            if line.hasPrefix("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|"),
               lines[i + 1].replacingOccurrences(of: " ", with: "")
                    .range(of: #"^\|[\-:|]+\|?$"#, options: .regularExpression) != nil {
                flushParagraph(&para)
                let headers = splitRow(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(splitRow(lines[i]))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            // 无序列表
            if let m = firstMatch(line, #"^[-*+]\s+(.*)$"#) {
                flushParagraph(&para)
                var items: [String] = []
                while i < lines.count,
                      let mm = firstMatch(lines[i].trimmingCharacters(in: .whitespaces), #"^[-*+]\s+(.*)$"#) {
                    items.append(mm[0]); i += 1
                }
                blocks.append(.bullets(items)); continue
            }

            // 有序列表
            if let m = firstMatch(line, #"^(\d+)[.)]\s+(.*)$"#) {
                flushParagraph(&para)
                var items: [String] = [m[1]]
                i += 1
                while i < lines.count,
                      let mm = firstMatch(lines[i].trimmingCharacters(in: .whitespaces), #"^(\d+)[.)]\s+(.*)$"#) {
                    items.append(mm[1]); i += 1
                }
                blocks.append(.ordered(items)); continue
            }

            // 引用
            if line.hasPrefix(">") {
                flushParagraph(&para)
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(lines[i].trimmingCharacters(in: .whitespaces)
                        .drop(while: { $0 == ">" })
                        .trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(q.joined(separator: "\n"))); continue
            }

            para.append(raw)
            i += 1
        }
        flushParagraph(&para)
        return blocks
    }

    private static func splitRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func firstMatch(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var out: [String] = []
        for idx in 1..<m.numberOfRanges {
            let r = m.range(at: idx)
            out.append(r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        return out
    }

    // MARK: - 行内渲染（含 [[链接]]）

    static func inline(_ text: String, knownTitles: Set<String>) -> AttributedString {
        var out = AttributedString()
        let refs = WikiLinkParser.parse(text)
        var cursor = text.startIndex

        for ref in refs {
            out.append(inlineMarkdown(String(text[cursor..<ref.range.lowerBound])))
            out.append(linkChunk(ref, known: knownTitles.contains(ref.target)))
            cursor = ref.range.upperBound
        }
        out.append(inlineMarkdown(String(text[cursor...])))
        return out
    }

    private static func inlineMarkdown(_ s: String) -> AttributedString {
        guard !s.isEmpty else { return AttributedString() }
        let opts = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
    }

    private static func linkChunk(_ ref: WikiLinkParser.Ref, known: Bool) -> AttributedString {
        var a = AttributedString(ref.alias ?? ref.target)
        let encoded = ref.target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let url = URL(string: "\(scheme)://open?title=\(encoded)") { a.link = url }
        // 用 Theme.accent 而不是系统 accentColor —— 否则链接色和全 App 的靛蓝对不上
        a.foregroundColor = known ? Theme.accent : Color.secondary
        a.underlineStyle = known ? .single : Text.LineStyle(pattern: .dot, color: .secondary)
        return a
    }

    /// 从 `wiki://open?title=xxx` 取出目标标题
    static func title(from url: URL) -> String? {
        guard url.scheme == scheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "title" })?.value
        else { return nil }
        return raw.removingPercentEncoding ?? raw
    }
}

// MARK: - 块级渲染视图

/// 把 Markdown 正文渲染成原生视图（表格/列表/标题/引用都正确显示），`[[链接]]` 可点击。
struct WikiBodyView: View {
    let markdown: String
    let knownTitles: Set<String>
    var onLink: (String) -> Void

    private var blocks: [WikiRenderer.Block] { WikiRenderer.parseBlocks(markdown) }

    var body: some View {
        // 块间距 18 —— 段落之间要"喘气"。之前 12 让长文糊成一整块。
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // ⚠️ 关键：这个把 `[[链接]]` 的点击接上。
        // 之前只给 AttributedString 设了 .link 属性却没人拦 openURL，
        // 于是点 `wiki://...` 什么都不会发生 —— 双向链接看起来就是「点不动」。
        .environment(\.openURL, OpenURLAction { url in
            guard let title = WikiRenderer.title(from: url) else { return .systemAction }
            onLink(title)
            return .handled
        })
    }

    @ViewBuilder
    private func view(for block: WikiRenderer.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            // 标题的"分量"靠尺寸拉开差距 —— 之前 22/19/17/15 和正文 15 只差 1-2pt，层次是糊的。
            // 现在 30/24/20/17，最小一级也和正文同级但靠字重区分。
            Text(WikiRenderer.inline(text, knownTitles: knownTitles))
                .font(.system(size: headingSize(level),
                              weight: level <= 2 ? .bold : .semibold))
                .lineSpacing(2)
                .padding(.top, level <= 2 ? 10 : 4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .paragraph(let text):
            Text(WikiRenderer.inline(text, knownTitles: knownTitles))
                .font(.system(size: Theme.Text.body))
                .lineSpacing(Theme.Line.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .bullets(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        // 固定宽的标记列 —— 换行的第二行才会和第一行对齐
                        Text("•")
                            .font(.system(size: Theme.Text.body))
                            .foregroundStyle(Theme.accent.opacity(0.55))
                            .frame(width: 12, alignment: .leading)
                        Text(WikiRenderer.inline(item, knownTitles: knownTitles))
                            .font(.system(size: Theme.Text.body))
                            .lineSpacing(Theme.Line.list)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .ordered(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(idx + 1)")
                            .font(.system(size: Theme.Text.callout, weight: .semibold))
                            .foregroundStyle(Theme.accent.opacity(0.7))
                            .monospacedDigit()
                            .frame(width: 18, alignment: .trailing)
                        Text(WikiRenderer.inline(item, knownTitles: knownTitles))
                            .font(.system(size: Theme.Text.body))
                            .lineSpacing(Theme.Line.list)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .quote(let text):
            HStack(alignment: .top, spacing: 14) {
                Capsule()
                    .fill(Theme.accent.opacity(0.35))
                    .frame(width: 3)
                Text(WikiRenderer.inline(text, knownTitles: knownTitles))
                    .font(.system(size: Theme.Text.callout))
                    .lineSpacing(Theme.Line.list)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .table(let headers, let rows):
            tableView(headers: headers, rows: rows)

        case .code(let code):
            Text(code)
                .font(.system(size: Theme.Text.footnote, design: .monospaced))
                .lineSpacing(4)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))

        case .divider:
            Hairline().padding(.vertical, 8)
        }
    }

    private func tableView(headers: [String], rows: [[String]]) -> some View {
        let cols = max(headers.count, rows.map(\.count).max() ?? 0)
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<max(cols, 1), id: \.self) { c in
                    Text(c < headers.count ? headers[c] : "")
                        .font(.system(size: Theme.Text.footnote, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 11).padding(.horizontal, 12)
                }
            }
            .background(Theme.accentSoft)

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                GridRow {
                    ForEach(0..<max(cols, 1), id: \.self) { c in
                        Text(c < row.count ? row[c] : "")
                            .font(.system(size: Theme.Text.callout))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10).padding(.horizontal, 12)
                    }
                }
                .background(idx % 2 == 0 ? Color.clear : Color(.tertiarySystemGroupedBackground).opacity(0.5))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.insetRadius)
            .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5))
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return Theme.Text.hero
        case 2: return Theme.Text.title
        case 3: return Theme.Text.subtitle
        default: return Theme.Text.headline
        }
    }
}
