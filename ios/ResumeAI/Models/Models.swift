import Foundation

// MARK: - 与后端 backend/app/schemas.py 一一对应

struct SourceDoc: Codable, Hashable {
    var sourceId: String
    var externalId: String = ""
    var title: String = ""
    var text: String
    var mediaType: Int?
}

struct Evidence: Codable, Hashable, Identifiable {
    var sourceId: String
    var externalId: String
    var quote: String
    var locator: String

    var id: String { "\(sourceId)-\(locator)-\(quote.prefix(12))" }
}

struct Metric: Codable, Hashable, Identifiable {
    var name: String
    var before: String?
    var after: String?

    var id: String { name + (before ?? "") + (after ?? "") }

    /// "18% → 27%" 这种展示形式
    var display: String {
        switch (before, after) {
        case let (b?, a?): return "\(b) → \(a)"
        case (nil, let a?): return a
        case (let b?, nil): return b
        default: return ""
        }
    }
}

struct ExperienceAtom: Codable, Hashable, Identifiable {
    var atomId: String
    var type: String
    var title: String
    var org: String?
    var role: String?
    var periodStart: String?
    var periodEnd: String?
    var summary: String
    var metrics: [Metric]
    var skills: [String]
    var evidence: [Evidence]
    var status: String
    var confidence: Double
    /// 这条经历**本身多硬**（0~1）—— 从知识库页面带过来，与求职目标无关。
    /// 后端在「页面太多塞不进上下文」时按它从低到高静默丢弃。
    ///
    /// 有默认值（而不是只给 Optional 类型），是为了不破坏各处已有的构造调用。
    var importance: Double? = nil

    var id: String { atomId }

    var periodText: String {
        switch (periodStart, periodEnd) {
        case let (s?, e?): return "\(s) - \(e)"
        case let (s?, nil): return "\(s) - 至今"
        case (nil, let e?): return "至 \(e)"
        default: return ""
        }
    }

    var typeLabel: String {
        switch type {
        case "project": return "项目"
        case "role": return "任职"
        case "achievement": return "成果"
        case "skill": return "技能"
        case "education": return "教育"
        case "certificate": return "证书"
        case "award": return "荣誉"
        default: return "经历"
        }
    }
}

// MARK: - 简历

struct Bullet: Codable, Hashable, Identifiable {
    var text: String
    var citations: [String]
    /// 引用的**来源标题**（知识库页面名 / 素材名）——由后端给出，前端直接展示。
    ///
    /// ⚠️ 必须是 **Optional**：Swift 的 Codable 合成解码器**不会**因为属性有默认值
    /// 就容忍键缺失，缺了照样抛 keyNotFound —— 后端漏一个字段整个响应就解不出来
    /// （表现为「数据格式对不上」）。写成可选是防这类前后端字段漂移的唯一稳妥做法。
    var sourceTitles: [String]?
    var judgeScore: Double

    var id: String { text }
}

struct ResumeItem: Codable, Hashable, Identifiable {
    var atomId: String
    var title: String
    var org: String?
    var role: String?
    var period: String
    var bullets: [Bullet]
    /// 这段经历**本身多硬**（职级、成果规模、有无量化），由后端模型在生成时顺便打分。
    /// 跟目标岗位无关，换 JD 也是同一个值。
    ///
    /// ⚠️ 必须 Optional：① 后端可能漏字段，非可选会让整个响应解不出来；
    /// ② 本地缓存的旧 `resume.json` 里没有这个字段，解出来会崩。
    var importance: Double?
    /// 这段经历**跟当前求职目标多贴**。换一份 JD 这个值就变。
    var relevance: Double?

    /// ⚠️ 不能用 atomId 当 id：同一条来源页面会同时产出「个人信息」和「工作经历」里的条目，
    /// 它们 atomId 相同 —— 那样 ForEach 会撞 id，删除也会**一锅端**（删一条掉两个模块）。
    var id: String { itemKey }

    /// 「简历里这一条」的唯一身份：来源 + 标题
    var itemKey: String { "\(atomId)#\(title)" }

    /// 扣掉被逐条删掉的要点（删到「一条要点」这么细，而不是整段经历）
    func visibleBullets(_ hidden: Set<String>, item: ResumeItem? = nil) -> [Bullet] {
        let owner = item ?? self
        return bullets.filter { !hidden.contains(owner.bulletKey($0)) }
    }

    /// 这条要点的唯一身份。**委托给静态方法** —— 覆盖层要在不持有本对象的情况下
    /// 算出同一把 key，两处算法必须绝对一致，否则「删了又回来」。
    func bulletKey(_ b: Bullet) -> String {
        Self.bulletKey(itemKey: itemKey, text: b.text)
    }

    /// 主标题：**永远是这条经历/项目自己的名称**。
    ///
    /// ⚠️ 以前写成「有公司就显示公司 · 职位」，结果项目名称被吃掉了 ——
    /// 简历上「项目经历」下面全是「某电商平台 · 增长产品经理」，看不出做过什么项目。
    /// 公司·职位改到副标题去。
    var heading: String { title }

    /// 副标题：主标题没体现出来的那部分
    /// 副标题：公司 · 职位（项目名称已经在主标题上了）
    var subheading: String {
        [org, role].compactMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct ResumeSection: Codable, Hashable, Identifiable {
    var name: String
    var items: [ResumeItem]

    var id: String { name }
}

struct PersonProfile: Codable, Hashable {
    var name: String = ""
    var headline: String = ""
    var email: String = ""
    var phone: String = ""
    var city: String = ""

    var isEmpty: Bool {
        [name, headline, email, phone, city].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

struct Resume: Codable, Hashable {
    var resumeId: String
    var targetTitle: String
    var targetCompany: String
    var keywords: [String]
    var sections: [ResumeSection]
    var atsScore: Int
    var atsMissing: [String]
    var dropped: [String]
    var blocked: [String] = []
    var profile: PersonProfile

    var bulletCount: Int { sections.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.bullets.count } } }
}

// MARK: - 访谈

struct InterviewTurn: Codable, Hashable, Identifiable {
    enum Role: String, Codable { case ai, user }
    var role: Role
    var text: String

    var id: String { "\(role.rawValue)-\(text.hashValue)" }
}

struct InterviewQuestion: Codable, Hashable {
    var question: String
    var why: String
    var gap: String
    var done: Bool
}

// MARK: - 请求体

struct ExtractRequest: Encodable { var docs: [SourceDoc] }
struct ExtractResponse: Decodable {
    var atoms: [ExperienceAtom]
    var stats: [String: Int]
}

struct GenerateRequest: Encodable {
    var jd: String
    var targetTitle: String
    var targetCompany: String
    var atoms: [ExperienceAtom]
    var profile: PersonProfile
    var templateId: String = "modern"
}

struct InterviewNextRequest: Encodable {
    var jd: String
    var knownAtoms: [ExperienceAtom]
    var history: [InterviewTurn]
    var askedCount: Int
}

struct InterviewAnswerRequest: Encodable {
    var question: String
    var answer: String
    var jd: String
    var sourceId: String = "interview"
}

struct HealthResponse: Decodable {
    var ok: Bool
    var mock: Bool
    var model: String
    var llmConfigured: Bool
}

// MARK: - ima

struct ImaKnowledgeBase: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

struct ImaKnowledgeItem: Codable, Hashable, Identifiable {
    var mediaId: String
    var title: String
    var parentFolderId: String?
    var mediaType: Int?

    var id: String { mediaId }

    var typeLabel: String {
        switch mediaType {
        case 1: return "PDF"
        case 2: return "网页"
        case 3: return "Word"
        case 4: return "PPT"
        case 5: return "Excel"
        case 6: return "公众号文章"
        case 7: return "Markdown"
        case 9: return "图片"
        case 11: return "笔记"
        case 12: return "AI 会话"
        case 13: return "TXT"
        case 14: return "Xmind"
        case 15: return "录音"
        default: return "素材"
        }
    }
}

struct ImaMediaInfo: Codable, Hashable {
    var mediaType: Int?
    var urlInfo: ImaURLInfo?
    var notebookExtInfo: ImaNotebookInfo?
}

struct ImaURLInfo: Codable, Hashable {
    var url: String
    var headers: [String: String]?
}

struct ImaNotebookInfo: Codable, Hashable {
    var notebookId: String
}

// MARK: - ima 笔记

struct ImaNote: Codable, Hashable, Identifiable {
    var noteId: String
    var title: String
    var summary: String
    var modifyTime: Int64?

    var id: String { noteId }

    var modifiedText: String {
        guard let t = modifyTime, t > 0 else { return "" }
        let d = Date(timeIntervalSince1970: TimeInterval(t) / 1000)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}

struct ImaNotebook: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var noteCount: Int64
}


// MARK: - 素材 → wiki 页面（后端 /api/to-wiki 的返回）

struct WikiPageDraft: Codable, Hashable, Identifiable {
    var action: String = "create"          // create | merge
    var targetPageId: String?
    var title: String
    var type: String = "note"
    var tags: [String] = []
    var bodyMarkdown: String = ""
    var links: [String] = []
    var metrics: [Metric] = []
    var sourceRefs: [DraftSourceRef] = []
    /// 这一页本身多重要（0~1）—— 整理时模型顺手打的，与求职目标无关。
    /// Optional：模型可能不给，老缓存也没有这个字段。
    var importance: Double?

    var id: String { title + (targetPageId ?? "") }
    var isMerge: Bool { action == "merge" && targetPageId != nil }
}

struct DraftSourceRef: Codable, Hashable {
    var title: String
    var locator: String = ""
}

struct ToWikiResponse: Decodable {
    var pages: [WikiPageDraft]
    var skipped: [String] = []
    var stats: [String: Int] = [:]
}


// MARK: - 上传文件的逐条结果（要让用户看清每个文件到底怎么了）

struct ImportItemResult: Identifiable, Hashable {
    var id = UUID()
    var filename: String
    var ok: Bool
    var method: String = ""      // "本机·文本" / "本机·OCR 识别" / "后端解析"
    var reason: String = ""      // 失败原因
}


// MARK: - 访谈官直接操作简历（/api/agent）

/// 知识库页面的「标题+摘要」—— 给后端做归并/定位用
struct ExistingPageBrief: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var summary: String
    /// 仅隐私清理等需要精确定位的场景才随请求下发。
    var body: String? = nil
}

/// 当前简历的精简描述，给访谈官当上下文（不带全量正文，省 token）
struct AgentResumeItem: Encodable, Hashable {
    var section: String
    var title: String
    var period: String
    var bullets: [String]
}

/// 访谈官解析出来的**一个**动作。真正落地在 App 侧执行。
struct AgentAction: Codable, Hashable, Identifiable {
    var type: String                 // 见 backend `_VALID_ACTIONS`（简历侧 + 知识库侧各一组）
    var pageTitle: String = ""       // add_item / edit_page / delete_page：知识库页面标题
    var pageTitles: [String] = []    // merge_pages：要归纳到一起的页面标题
    var pageType: String = ""        // create_page：experience/project/...（空串按 note 处理）
    var section: String = ""         // add_new：放进哪个模块（专业技能/个人优势/…）
    var itemTitle: String = ""       // 要操作的那条经历
    var field: String = ""           // edit_item/edit_page/edit_profile：要改的字段
    var old: String = ""             // edit_bullet / polish_bullet：原文片段，用于定位
    var new: String = ""             // 改成什么
    var mode: String = ""            // edit_page：append（追加，默认）/ replace（整段替换）
    var query: String = ""           // list_pages：关键词，留空表示全部

    var id: String {
        "\(type)|\(pageTitle)|\(pageTitles.joined(separator: ","))|\(pageType)|\(section)|\(itemTitle)|\(field)|\(old)|\(new)|\(mode)|\(query)"
    }

    init(type: String, pageTitle: String = "", pageTitles: [String] = [], pageType: String = "",
         section: String = "",
         itemTitle: String = "", field: String = "", old: String = "", new: String = "",
         mode: String = "", query: String = "") {
        self.type = type
        self.pageTitle = pageTitle
        self.pageTitles = pageTitles
        self.pageType = pageType
        self.section = section
        self.itemTitle = itemTitle
        self.field = field
        self.old = old
        self.new = new
        self.mode = mode
        self.query = query
    }

    /// 手写解码：后端**没返回的 key 一律当空**。
    ///
    /// Swift 合成的解码器遇到缺 key 会直接抛错，**不会用属性默认值** ——
    /// 后端以后加个字段，就可能让整个 `actions` 数组解不出来（表现是"访谈官突然不听话了"）。
    /// 这里全部用 `decodeIfPresent` 兜住。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        pageTitle = try c.decodeIfPresent(String.self, forKey: .pageTitle) ?? ""
        pageTitles = try c.decodeIfPresent([String].self, forKey: .pageTitles) ?? []
        pageType = try c.decodeIfPresent(String.self, forKey: .pageType) ?? ""
        section = try c.decodeIfPresent(String.self, forKey: .section) ?? ""
        itemTitle = try c.decodeIfPresent(String.self, forKey: .itemTitle) ?? ""
        field = try c.decodeIfPresent(String.self, forKey: .field) ?? ""
        old = try c.decodeIfPresent(String.self, forKey: .old) ?? ""
        new = try c.decodeIfPresent(String.self, forKey: .new) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
    }
}

struct AgentRequest: Encodable {
    var utterance: String
    var resumeSummary: [AgentResumeItem]
    var pages: [ExistingPageBrief]
}

struct AgentResponse: Decodable {
    var reply: String = ""
    var actions: [AgentAction] = []
}

// MARK: - 归纳总结（/api/summarize）

/// 归纳的输入：一页的标题 + 正文
struct SummarizeSource: Encodable {
    var title: String
    var body: String
    var tags: [String] = []
}

struct SummarizeResult: Decodable {
    var title: String
    var bodyMarkdown: String
    var tags: [String]
    var links: [String]
    /// **一个字都没被用上的源页面** —— 有值就说明可能漏了东西，要提醒用户再决定删不删原页
    var unusedTitles: [String]
}

// MARK: - 润色一条要点（/api/polish）

struct PolishResult: Decodable {
    var bullet: String
    var changed: Bool
    /// 没改动的原因（模型认为不用改 / 数字门没过）
    var rejectedReason: String
}

// MARK: - 空白简历时推荐岗位（/api/suggest-target）

struct SuggestedTarget: Codable, Hashable, Identifiable {
    var title: String
    var company: String = ""
    var reason: String = ""
    var id: String { title + "|" + company }
}

struct SuggestTargetRequest: Encodable {
    var pages: [ExistingPageBrief]
}

struct SuggestTargetResponse: Decodable {
    var suggestions: [SuggestedTarget] = []
}
