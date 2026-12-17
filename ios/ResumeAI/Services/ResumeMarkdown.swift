import Foundation

/// 把简历渲染成 Markdown —— 用于写回 ima 笔记（import_doc / append_doc 只接受 Markdown）。
enum ResumeMarkdown {

    static func render(_ r: Resume) -> String {
        var out: [String] = []

        let name = r.profile.name.isEmpty ? "我的简历" : r.profile.name
        out.append("# \(name)")
        out.append("")

        let headline = r.profile.headline.isEmpty ? r.targetTitle : r.profile.headline
        if !headline.isEmpty {
            out.append("**\(headline)**")
            out.append("")
        }

        let contact = [r.profile.phone, r.profile.email, r.profile.city]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        if !contact.isEmpty {
            out.append(contact)
            out.append("")
        }

        out.append("---")
        out.append("")

        for section in r.sections {
            out.append("## \(section.name)")
            out.append("")
            for item in section.items {
                out.append("### \(item.heading)\(item.period.isEmpty ? "" : "　　\(item.period)")")
                if !item.subheading.isEmpty {
                    out.append("*\(item.subheading)*")
                }
                out.append("")
                for b in item.bullets {
                    out.append("- \(b.text)")
                }
                out.append("")
            }
        }

        out.append("---")
        out.append("")
        out.append("> 与岗位的匹配度 **\(r.atsScore)%**")
        if !r.atsMissing.isEmpty {
            out.append("> 暂缺关键词：\(r.atsMissing.joined(separator: "、"))")
        }
        out.append(">")
        out.append("> 由「简历引擎」生成 · 每一条内容都能追溯到本人 ima 知识库中的原始素材")

        return out.joined(separator: "\n")
    }

    /// 适合追加到已有笔记里的短标题
    static func appendHeader(_ r: Resume) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let target = [r.targetCompany, r.targetTitle]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return "新增一版简历（\(target.isEmpty ? "未指定岗位" : target)）· \(f.string(from: Date()))"
    }
}
