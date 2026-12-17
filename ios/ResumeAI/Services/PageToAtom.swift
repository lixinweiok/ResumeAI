import Foundation

/// 知识库页面 → 经历原子（**纯本地转换，不调 LLM**）。
///
/// 为什么需要它：知识库改成 wiki 页面为真相源之后，「生成简历」仍然需要经历原子。
/// 与其再调一次大模型把回答抽成原子，不如直接从页面里反推 —— 页面上的信息本来就是
/// 从素材里整理出来的，字段是齐的。
enum PageToAtom {

    /// 原子类型（后端 schemas 里定义的枚举）
    private static func atomType(_ t: PageType) -> String {
        switch t {
        case .experience, .project: return "project"
        case .role:                 return "role"
        case .skill:                return "skill"
        case .company:              return "role"
        case .person:               return "achievement"
        case .education:            return "education"
        case .strength:             return "skill"
        case .note:                 return "achievement"
        }
    }

    /// 从页面 Markdown 的表格里解析量化指标。
    /// 形如：`| 复购率 | 18% → 27% |`  →  { name: 复购率, before: 18%, after: 27% }
    static func metrics(from markdown: String) -> [Metric] {
        var out: [Metric] = []
        for line in markdown.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("|"), t.hasSuffix("|") else { continue }
            var cells = t.components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            cells = cells.filter { !$0.isEmpty }
            guard cells.count >= 2 else { continue }
            // 跳过表头分隔行
            if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
            if cells[0] == "指标" || cells[0] == "名称" { continue }

            let name = cells[0]
            let value = cells[1]
            var before: String?
            var after: String?

            for sep in ["→", "->", "→", "至", "到"] where value.contains(sep) {
                let parts = value.components(separatedBy: sep)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
                    before = parts[0]; after = parts[1]; break
                }
            }
            if before == nil && after == nil {
                after = value.isEmpty ? nil : value
            }
            if let m = Metric(name: name, before: before, after: after) as Metric?,
               !(m.name.isEmpty && m.display.isEmpty) {
                out.append(m)
            }
            if out.count >= 8 { break }
        }
        return out
    }

    /// 正文的纯文本摘要（去掉 Markdown 标记和表格）
    static func summary(from markdown: String, limit: Int = 140) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var picked: [String] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("|") || t.hasPrefix("#") || t.hasPrefix("---") { continue }
            if t.hasPrefix("相关：") || t.hasPrefix("技能：") { continue }
            var s = t
            s = s.replacingOccurrences(of: #"!?\[\[([^\]|#]+)(\|([^\]]+))?\]\]"#,
                                       with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"[*_`>#]"#, with: "", options: .regularExpression)
            s = s.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { picked.append(s) }
            if picked.joined().count >= limit { break }
        }
        let text = picked.joined(separator: " ")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    static func atom(from page: WikiPage) -> ExperienceAtom {
        // 页面正文里的时间要**填进结构化的 period 字段** ——
        // 只放在摘要里的话模型会漏（用户反馈过「有的条目光有公司没时间」）。
        // 简历上「有时间就必须写上时间」，所以这一步不能省。
        let range = ResumePeriod.firstRange(in: page.body)
        return ExperienceAtom(
            atomId: page.id,
            type: atomType(page.type),
            title: page.title,
            // ⚠️ 这里以前写的是 `org: page.sourceRefs.first?.title` ——
            // 结果简历上「工作经历」的公司名变成了「xxx.docx」，纯属张冠李戴。
            // 来源文件名只属于 evidence，公司得从内容里认，认不出就留空。
            org: nil,
            role: nil,
            periodStart: range?.start,
            periodEnd: range?.end,
            summary: summary(from: page.body),
            metrics: metrics(from: page.body),
            skills: page.tags,
            evidence: page.sourceRefs.map {
                Evidence(sourceId: page.id, externalId: "",
                         quote: $0.title, locator: $0.locator)
            },
            status: "user_confirmed",          // 来自用户自己的知识库，可信
            confidence: 0.9,
            // 把页面的重要程度带上 —— 页面太多时后端要按它决定丢谁
            importance: page.importance
        )
    }

    static func atoms(from pages: [WikiPage]) -> [ExperienceAtom] {
        pages
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(atom(from:))
    }
}
