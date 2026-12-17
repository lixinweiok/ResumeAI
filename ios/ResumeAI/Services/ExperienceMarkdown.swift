import Foundation

/// 把经历原子渲染成一份结构化的「经历总览」Markdown。
/// 用途：写回用户的 ima —— 先 import_doc 建笔记，再 add_knowledge(media_type=11) 加进知识库。
enum ExperienceMarkdown {

    private static let typeOrder: [(key: String, title: String)] = [
        ("achievement", "可量化成果"),
        ("project", "项目经历"),
        ("role", "任职经历"),
        ("award", "获奖荣誉"),
        ("certificate", "证书资质"),
        ("education", "教育经历"),
        ("skill", "技能"),
    ]

    static func render(atoms: [ExperienceAtom], profile: PersonProfile) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"

        var out: [String] = []
        out.append("# 我的经历总览")
        out.append("")
        out.append("> 由「简历引擎」从本人 ima 知识库的素材中自动整理 · \(f.string(from: Date()))")
        out.append("> 共 \(atoms.count) 条经历 · 每条都标注了原文出处，可逐条核对")
        out.append("")

        if !profile.name.isEmpty || !profile.headline.isEmpty {
            let head = [profile.name, profile.headline].filter { !$0.isEmpty }.joined(separator: " · ")
            out.append("**\(head)**")
            out.append("")
        }

        // 技能汇总
        let skills = Array(Set(atoms.flatMap { $0.skills })).sorted()
        if !skills.isEmpty {
            out.append("## 技能关键词")
            out.append("")
            out.append(skills.map { "`\($0)`" }.joined(separator: "  "))
            out.append("")
        }

        // 按类型分组
        for (key, title) in typeOrder {
            let group = atoms.filter { $0.type == key }
            guard !group.isEmpty else { continue }

            out.append("## \(title)")
            out.append("")
            for a in group {
                let period = a.periodText
                out.append("### \(a.title)\(period.isEmpty ? "" : "　　\(period)")")
                let meta = [a.org, a.role].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !meta.isEmpty { out.append("*\(meta)*") }
                out.append("")
                if !a.summary.isEmpty {
                    out.append(a.summary)
                    out.append("")
                }
                if !a.metrics.isEmpty {
                    out.append("| 指标 | 变化 |")
                    out.append("| --- | --- |")
                    for m in a.metrics {
                        out.append("| \(m.name) | \(m.display) |")
                    }
                    out.append("")
                }
                if !a.skills.isEmpty {
                    out.append("技能：\(a.skills.joined(separator: "、"))")
                    out.append("")
                }
                if !a.evidence.isEmpty {
                    out.append("<details><summary>原文出处（\(a.evidence.count) 条）</summary>")
                    out.append("")
                    for e in a.evidence {
                        out.append("- 「\(e.quote)」")
                        if !e.locator.isEmpty { out.append("  - \(e.locator)") }
                    }
                    out.append("")
                    out.append("</details>")
                    out.append("")
                }
            }
        }

        if atoms.isEmpty {
            out.append("_还没有整理出任何经历。_")
        }

        out.append("---")
        out.append("")
        out.append("> 这份总览可以直接编辑。改过之后回到 App 重新生成简历，会用到你的修改。")
        return out.joined(separator: "\n")
    }
}
