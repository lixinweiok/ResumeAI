import Foundation
import SwiftData

/// 知识库页面 —— 知识库的最小单位。
///
/// ⚠️ **CloudKit 兼容约束**（必须一开始就满足，后改代价很大）：
///   1. 所有属性都要有默认值（或为可选）
///   2. 不能用 `@Attribute(.unique)`
///   3. 关系必须是可选的 —— 这里干脆**不用关系，改用 ID 引用**，
///      避开 SwiftData + CloudKit 最容易出问题的部分
@Model
final class WikiPage {
    var id: String = UUID().uuidString
    var title: String = ""
    var body: String = ""                    // Markdown 正文，含 [[链接]]
    var typeRaw: String = PageType.experience.rawValue
    var tagsRaw: String = ""                 // 逗号分隔，MVP 够用
    var sourceRefsRaw: String = "[]"         // JSON: [{title, locator}]
    var imaNoteId: String?                   // 已推送到 ima 的笔记 ID（防重复推送）
    /// 这一页本身有多重要（0~1），整理成页面时由模型顺手打的分。
    /// **跟求职目标无关** —— 换 JD 它不变，所以能存在页面上。
    /// 用途：① 知识库里展示；② 页面太多撑爆上下文时，按它从低到高静默截断。
    var importance: Double?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(title: String = "", body: String = "",
         type: PageType = .experience, tags: [String] = []) {
        self.id = UUID().uuidString
        self.title = title
        self.body = body
        self.typeRaw = type.rawValue
        self.tagsRaw = tags.joined(separator: ",")
        let now = Date()
        self.createdAt = now
        self.updatedAt = now
    }

    var type: PageType {
        get { PageType(rawValue: typeRaw) ?? .note }
        set { typeRaw = newValue.rawValue }
    }

    var tags: [String] {
        get { tagsRaw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty } }
        set { tagsRaw = newValue.joined(separator: ",") }
    }

    var sourceRefs: [SourceRef] {
        get {
            guard let d = sourceRefsRaw.data(using: .utf8),
                  let list = try? JSONDecoder().decode([SourceRef].self, from: d) else { return [] }
            return list
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) {
                sourceRefsRaw = String(data: d, encoding: .utf8) ?? "[]"
            }
        }
    }

    /// 正文前 N 个字，用于列表摘要。
    /// 会跳过标题行和**表格行** —— 否则列表里会出现「| 指标 | 变化 | | --- | …」这种噪声。
    var excerpt: String {
        let lines = body.components(separatedBy: "\n").filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("|") || t.hasPrefix("#") || t.hasPrefix("---") { return false }
            if t.hasPrefix("相关：") || t.hasPrefix("技能：") { return false }
            return true
        }
        var flat = lines.joined(separator: " ")
        flat = flat.replacingOccurrences(of: #"!?\[\[([^\]|#]+)(\|([^\]]+))?\]\]"#,
                                         with: "$1", options: .regularExpression)
        flat = flat.replacingOccurrences(of: "[*_`>#]", with: "", options: .regularExpression)
        flat = flat.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > 64 ? String(flat.prefix(64)) + "…" : flat
    }
}

/// 页面类型
enum PageType: String, Codable, CaseIterable {
    case experience   // 经历
    case project      // 项目
    case role         // 任职
    case skill        // 技能
    case company      // 公司 / 组织
    case person       // 人
    case education    // 毕业院校 / 学历
    case strength     // 个人优势
    case note         // 普通笔记

    var label: String {
        switch self {
        case .experience: return "经历"
        case .project:    return "项目"
        case .role:       return "任职"
        case .skill:      return "技能"
        case .company:    return "公司"
        case .person:     return "人物"
        case .education:  return "教育"
        case .strength:   return "优势"
        case .note:       return "笔记"
        }
    }

    var symbol: String {
        switch self {
        case .experience: return "sparkles"
        case .project:    return "folder"
        case .role:       return "briefcase"
        case .skill:      return "wrench.and.screwdriver"
        case .company:    return "building.2"
        case .person:     return "person"
        case .education:  return "graduationcap"
        case .strength:   return "star"
        case .note:       return "doc.text"
        }
    }
}

/// 原文出处
struct SourceRef: Codable, Hashable, Identifiable {
    var title: String
    var locator: String = ""
    var id: String { title + locator }
}

/// 双向链接关系（从页面正文里解析出来）
///
/// 同样用 ID 引用而不是 SwiftData 关系。
/// `toPageId` 允许为空 —— 对应 Obsidian 的「未解析链接」，点击可一键创建。
@Model
final class WikiLink {
    var id: String = UUID().uuidString
    var fromPageId: String = ""
    var toTitle: String = ""
    var toPageId: String? = nil
    var context: String = ""        // 出现位置附近的一小段文字，用于反链预览
    var createdAt: Date = Date()

    init(fromPageId: String, toTitle: String, toPageId: String? = nil, context: String = "") {
        self.id = UUID().uuidString
        self.fromPageId = fromPageId
        self.toTitle = toTitle
        self.toPageId = toPageId
        self.context = context
        self.createdAt = Date()
    }
}


// MARK: - 简历的五个固定模块

/// 简历结构固定为这六块。每块对应知识库里的一类页面 ——
/// 有内容就自动填进去；没有就在简历页给一条「去补充」的引导
/// （**只是提示，不进简历、不影响导出**）。
///
/// ⚠️ 顺序就是简历上的顺序，`专业技能` 按用户要求放**最后**。
/// 知识库的目录分组也是从这个枚举推出来的（见 LocalKnowledgeContent.folders），
/// 所以加了这个 case，「专业技能」目录会自动出现在知识库里。
enum ResumeModule: String, CaseIterable, Identifiable {
    case profile    = "个人信息"
    case strength   = "个人优势"
    case experience = "工作经历"
    case project    = "项目经历"
    case education  = "毕业院校"
    case skill      = "专业技能"

    var id: String { rawValue }

    /// 这一块从知识库的哪些页面类型取内容
    var pageTypes: [PageType] {
        switch self {
        case .profile:    return [.person]         // 人名/联系方式所在的人物页
        case .strength:   return [.strength]
        case .experience: return [.experience, .role, .company]
        case .project:    return [.project]
        case .education:  return [.education]
        case .skill:      return [.skill]          // 技能单独成模块，不再并进「个人优势」
        }
    }

    var symbol: String {
        switch self {
        case .profile:    return "person.text.rectangle"
        case .strength:   return "star"
        case .experience: return "briefcase"
        case .project:    return "folder"
        case .education:  return "graduationcap"
        case .skill:      return "wrench.and.screwdriver"
        }
    }

    /// 缺这块时给用户的引导话术
    var fillHint: String {
        switch self {
        case .profile:    return "你的姓名、手机号、邮箱、所在城市"
        case .strength:   return "你最擅长的 3-5 件事，最好带数字"
        case .experience: return "每段工作：公司、职位、起止时间、做了什么、结果如何"
        case .project:    return "每个项目：背景、你的角色、关键动作、量化结果"
        case .education:  return "学校、专业、学历、起止时间"
        case .skill:      return "你会的工具和方法，如 SQL、A/B 测试、Figma"
        }
    }
}

/// 一条技能胶囊，**带上它是从哪来的** —— 否则没法删。
///
/// 一个胶囊可能来自某条经历的**标题**（删它 = 删整条），
/// 也可能来自某条**要点**（删它 = 只删这一条）。
public struct SkillChip: Identifiable, Hashable {
    public var text: String
    /// 来自哪条经历（用于定位）
    public var itemKey: String
    /// 来自某条要点时，它是哪条要点；来自标题时为 nil
    public var bulletKey: String?

    public var id: String { text + "|" + itemKey + "|" + (bulletKey ?? "") }
    /// 是不是「整条经历」（决定删除时删什么）
    public var isWholeItem: Bool { bulletKey == nil }
}

/// 「专业技能」模块 → 关键词胶囊。
///
/// 抽出来共用是因为浏览页和 PDF 各写一份的话，两边的过滤规则迟早会不一致，
/// 然后变成「屏幕上没有、导出里有一条」这种最难查的 bug。
public enum ResumeSkillChips {

    /// 挑出真正像**技能名**的文本，并记住它的来源。
    ///
    /// 要挡掉三类：
    ///   1. **模块名自己**（「专业技能」）——
    ///      模型有时会建一个同名的汇总页把所有技能装进去，
    ///      结果简历上出现一条叫「专业技能」的"技能"，等于没写；
    ///   2. 带标点的**句子**（「熟练使用 SQL 做归因分析。」）—— 那是描述，不是技能名；
    ///   3. 过长的串 —— 技能名不会超过 20 个字。
    static func chips(from section: ResumeSection) -> [SkillChip] {
        let banned = Set(ResumeModule.allCases.map(\.rawValue))
        let punctuation = "。！？；，、,.!?;：:"
        var seen = Set<String>()
        var out: [SkillChip] = []

        func accept(_ raw: String) -> Bool {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.count <= 20 else { return false }
            guard !banned.contains(t) else { return false }
            guard !t.contains(where: { punctuation.contains($0) }) else { return false }
            return true
        }

        for item in section.items {
            if accept(item.title), !seen.contains(item.title) {
                seen.insert(item.title)
                out.append(SkillChip(text: item.title, itemKey: item.itemKey, bulletKey: nil))
            }
            for b in item.bullets {
                let t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if accept(t), !seen.contains(t) {
                    seen.insert(t)
                    out.append(SkillChip(text: t, itemKey: item.itemKey,
                                         bulletKey: ResumeItem.bulletKey(itemKey: item.itemKey,
                                                                         text: b.text)))
                }
            }
        }

        // ⚠️ 全被挡掉时返回空数组 —— 调用方**必须**退回按普通条目显示，
        // 否则整个模块会变成空壳（用户看到的就是「专业技能没体现」）。
        return out.sorted { $0.text < $1.text }
    }

    /// 只要文本（PDF 渲染用）
    static func texts(from section: ResumeSection) -> [String] {
        chips(from: section).map(\.text)
    }
}
