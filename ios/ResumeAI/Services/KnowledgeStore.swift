import Foundation
import SwiftData

/// 知识库数据层。
///
/// 设计取舍：**不用 SwiftData 关系，全部用 ID 引用** ——
/// 这是为了避开 SwiftData + CloudKit 最容易出问题的部分（关系同步）。
/// 代价是删除页面时要手动清理链接，这里统一在 `delete` 里处理。
@MainActor
final class KnowledgeStore {
    let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - 读

    func allPages() throws -> [WikiPage] {
        var d = FetchDescriptor<WikiPage>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        d.fetchLimit = 2000
        return try context.fetch(d)
    }

    func page(id: String) throws -> WikiPage? {
        var d = FetchDescriptor<WikiPage>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    /// 按标题精确查（双向链接跳转用）
    func page(named title: String) throws -> WikiPage? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var d = FetchDescriptor<WikiPage>(predicate: #Predicate { $0.title == t })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    /// 搜索：标题优先，其次正文
    func search(_ query: String) throws -> [WikiPage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return try allPages() }
        let all = try allPages()
        let lowered = q.lowercased()
        return all
            .filter { $0.title.lowercased().contains(lowered) || $0.body.lowercased().contains(lowered) }
            .sorted { a, b in
                let at = a.title.lowercased().contains(lowered) ? 0 : 1
                let bt = b.title.lowercased().contains(lowered) ? 0 : 1
                if at != bt { return at < bt }
                return a.updatedAt > b.updatedAt
            }
    }

    /// 反向链接：哪些页面提到了这一页
    func backlinks(for page: WikiPage) throws -> [WikiLink] {
        let pid = page.id
        let d = FetchDescriptor<WikiLink>(
            predicate: #Predicate { $0.toPageId == pid },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return try context.fetch(d)
    }

    /// 这一页往外指的链接
    func outgoing(from page: WikiPage) throws -> [WikiLink] {
        let pid = page.id
        let d = FetchDescriptor<WikiLink>(
            predicate: #Predicate { $0.fromPageId == pid },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return try context.fetch(d)
    }

    /// 还没被创建的链接目标（Obsidian 的「未解析链接」）
    func unresolvedLinks() throws -> [WikiLink] {
        let d = FetchDescriptor<WikiLink>(predicate: #Predicate { $0.toPageId == nil })
        return try context.fetch(d)
    }

    /// 全部标签
    func allTags() throws -> [String] {
        Array(Set(try allPages().flatMap { $0.tags })).sorted()
    }

    func count() throws -> Int {
        try context.fetchCount(FetchDescriptor<WikiPage>())
    }

    // MARK: - 写

    /// 直接落库。
    /// 给「改了 JobTarget 自带字段（如 override）」这类**不经过本类方法**的改动用 ——
    /// 否则视图层得自己摸 modelContext，容易漏 save。
    func save() throws {
        try context.save()
    }

    @discardableResult
    func createPage(title: String, body: String = "",
                    type: PageType = .experience, tags: [String] = [],
                    importance: Double? = nil) throws -> WikiPage {
        let page = WikiPage(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            body: body, type: type, tags: tags)
        page.importance = importance
        context.insert(page)
        try context.save()
        try rebuildLinks(for: page)
        try relinkAll()          // 新页面可能让别的「未解析链接」变成已解析
        return page
    }

    func update(_ page: WikiPage, title: String? = nil, body: String? = nil,
                tags: [String]? = nil, type: PageType? = nil) throws {
        let oldTitle = page.title
        if let title { page.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let body { page.body = body }
        if let tags { page.tags = tags }
        if let type { page.type = type }
        page.updatedAt = Date()
        try context.save()

        try rebuildLinks(for: page)

        // 标题变了 → 其他页面指向旧标题的链接要跟着改
        if let t = title, t != oldTitle, !oldTitle.isEmpty {
            let old = oldTitle
            let d = FetchDescriptor<WikiLink>(predicate: #Predicate { $0.toTitle == old })
            for link in try context.fetch(d) {
                link.toTitle = t
                link.toPageId = page.id
            }
            try context.save()
        }
        try relinkAll()
    }

    func delete(_ page: WikiPage) throws {
        let pid = page.id

        // 1) 删掉它自己发出的链接
        let outgoingDesc = FetchDescriptor<WikiLink>(predicate: #Predicate { $0.fromPageId == pid })
        for l in try context.fetch(outgoingDesc) { context.delete(l) }

        // 2) 别人指向它的链接 → 变成「未解析链接」（不删除，保留用户的写作意图）
        let incomingDesc = FetchDescriptor<WikiLink>(predicate: #Predicate { $0.toPageId == pid })
        for l in try context.fetch(incomingDesc) { l.toPageId = nil }

        context.delete(page)
        try context.save()
    }

    /// **清空整个知识库** —— 删除全部页面和链接。
    ///
    /// 不可撤销，调用方必须先弹确认。
    func deleteAll() throws {
        for l in try context.fetch(FetchDescriptor<WikiLink>()) { context.delete(l) }
        for p in try context.fetch(FetchDescriptor<WikiPage>()) { context.delete(p) }
        try context.save()
    }

    /// 重建某一页的全部链接（按当前正文）
    func rebuildLinks(for page: WikiPage) throws {
        let pid = page.id
        let old = FetchDescriptor<WikiLink>(predicate: #Predicate { $0.fromPageId == pid })
        for l in try context.fetch(old) { context.delete(l) }

        var seen = Set<String>()
        for ref in WikiLinkParser.parse(page.body) where !ref.isEmbed {
            // 同一页里重复写 [[X]] 只算一条链接，否则反链/出链会出现重复项
            guard !seen.contains(ref.target) else { continue }
            seen.insert(ref.target)
            let target = try? self.page(named: ref.target)
            context.insert(WikiLink(fromPageId: pid,
                                    toTitle: ref.target,
                                    toPageId: target?.id,
                                    context: ref.context))
        }
        try context.save()
    }

    /// 把所有「未解析链接」重新尝试解析（新建/改名页面之后调用）
    func relinkAll() throws {
        let unresolved = try unresolvedLinks()
        guard !unresolved.isEmpty else { return }
        var changed = false
        for l in unresolved {
            if let p = try? self.page(named: l.toTitle) {
                l.toPageId = p.id
                changed = true
            }
        }
        if changed { try context.save() }
    }

    /// 把后端整理好的 wiki 页面草稿落库。
    /// - `create` → 新建页面
    /// - `merge`  → 追加到已有页面（正文合并 + 出处合并 + 标签合并）
    /// 标题相似、但不完全相同的候选 —— 交给用户决定合并还是新建
    struct SimilarCandidate: Identifiable {
        var id: String { draft.title }
        var draft: WikiPageDraft
        var existing: WikiPage
    }

    @discardableResult
    func apply(drafts: [WikiPageDraft]) throws
        -> (created: Int, merged: Int, links: Int, similar: [SimilarCandidate]) {
        var created = 0, merged = 0, linksAdded = 0
        var similar: [SimilarCandidate] = []
        var similarMatch: WikiPage?

        for d in drafts {
            // 标题撞车一律当合并 —— 模型有时会漏填 action=merge，
            // 只看 action 的话知识库里就会冒出两个同名页面。
            var target: WikiPage?
            if d.isMerge, let pid = d.targetPageId {
                target = try page(id: pid)
            }
            if target == nil {
                target = try page(named: d.title)      // 同名即合并
            }
            // ⚠️ 相似 ≠ 相同。**不自动合并**，只记下来让用户拍板 ——
            // 自动合并可能把「会员体系重构」和「会员体系重构二期」这种独立项目揉成一页。
            if target == nil {
                let new = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if new.count >= 4 {
                    similarMatch = try allPages().first(where: { p in
                        let old = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard old.count >= 4 else { return false }
                        let shorter = min(old.count, new.count), longer = max(old.count, new.count)
                        guard Double(shorter) / Double(longer) > 0.7 else { return false }
                        return old.contains(new) || new.contains(old)
                    })
                }
            }

            if let page = target {
                // 追加正文（去掉重复的标题行）
                var body = page.body
                if !body.contains(d.bodyMarkdown.prefix(40)) {
                    body += "\n\n---\n\n" + d.bodyMarkdown
                }
                // 出处去重
                var refs = page.sourceRefs
                for r in d.sourceRefs where !refs.contains(where: { $0.title == r.title && $0.locator == r.locator }) {
                    refs.append(SourceRef(title: r.title, locator: r.locator))
                }
                // 标签合并
                let tags = Array(Set(page.tags + d.tags)).sorted()
                try update(page, body: body, tags: tags)
                page.sourceRefs = refs
                // 合并时取较高的那个分数 —— 合并后内容只会更多、不会更次要
                if let incoming = d.importance {
                    page.importance = max(page.importance ?? 0, incoming)
                }
                try context.save()
                merged += 1
            } else {
                let page = try createPage(title: d.title, body: d.bodyMarkdown,
                                          type: PageType(rawValue: d.type) ?? .note,
                                          tags: d.tags, importance: d.importance)
                page.sourceRefs = d.sourceRefs.map { SourceRef(title: $0.title, locator: $0.locator) }
                try context.save()
                created += 1
                // 先照常建页（**内容不能丢**），再把「和已有页面很像」这件事报给 UI，
                // 由用户决定要不要合并过去 —— 而不是替他决定。
                if let near = similarMatch {
                    similar.append(SimilarCandidate(draft: d, existing: near))
                }
                // 建议链接 → 补进正文末尾。
                // ⚠️ 必须**逐个目标**判断是否已存在：模型生成的正文里通常已经写了
                // 「相关：[[X]]」，如果只比整行字符串，格式稍有不同就会重复追加。
                let missing = d.links.filter { !page.body.contains("[[\($0)]]") }
                if !missing.isEmpty {
                    page.body += "\n\n相关：" + missing.map { "[[\($0)]]" }.joined(separator: "　")
                    try context.save()
                    try rebuildLinks(for: page)
                    linksAdded += missing.count
                }
            }
        }
        try relinkAll()
        return (created, merged, linksAdded, similar)
    }

    /// 用户选择「合并」：把这份草稿并进已有页面
    func mergeDraft(_ d: WikiPageDraft, into page: WikiPage) throws {
        var body = page.body
        if !body.contains(d.bodyMarkdown.prefix(40)) {
            body += "\n\n---\n\n" + d.bodyMarkdown
        }
        var refs = page.sourceRefs
        for r in d.sourceRefs where !refs.contains(where: { $0.title == r.title && $0.locator == r.locator }) {
            refs.append(SourceRef(title: r.title, locator: r.locator))
        }
        try update(page, body: body, tags: Array(Set(page.tags + d.tags)).sorted())
        page.sourceRefs = refs
        if let incoming = d.importance {
            page.importance = max(page.importance ?? 0, incoming)
        }
        try context.save()
    }

    /// 用户选择「新建一页」：即便标题相似也照建
    @discardableResult
    func createDraft(_ d: WikiPageDraft) throws -> WikiPage {
        let page = try createPage(title: d.title, body: d.bodyMarkdown,
                                  type: PageType(rawValue: d.type) ?? .note,
                                  tags: d.tags, importance: d.importance)
        page.sourceRefs = d.sourceRefs.map { SourceRef(title: $0.title, locator: $0.locator) }
        try context.save()
        return page
    }

    /// 已有页面的「标题 + 摘要」，供后端做归并判断
    func existingPageBriefs() throws -> [(id: String, title: String, summary: String)] {
        try allPages().prefix(200).map { ($0.id, $0.title, $0.excerpt) }
    }

    // MARK: - 简历改动回写知识库

    /// 把用户在简历里改过的**一条要点**写回它引用的知识库页面。
    ///
    /// 用户明确要求：**只同步要点，不碰标题**（改标题不回写）。
    ///
    /// 写法有讲究：
    ///   1. 如果那句话**确实原样在页面正文里**，原地替换 —— 最干净；
    ///   2. 找不到（多数情况：bullet 是模型改写过的句子，正文里没有原话），
    ///      就追加到页面末尾的「简历用表述」小节。
    ///      这样下次生成会把用户改过的措辞一并带进去，而不是又变回原样。
    ///
    /// - Returns: 是否写成功（页面不存在就返回 false，不抛错 —— 同步失败不该打断编辑）
    @discardableResult
    func syncBulletEdit(pageId: String, oldText: String, newText: String) throws -> Bool {
        guard let page = try page(id: pageId) else { return false }
        let new = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return false }
        let old = oldText.trimmingCharacters(in: .whitespacesAndNewlines)

        var body = page.body
        if !old.isEmpty, let r = body.range(of: old) {
            body.replaceSubrange(r, with: new)
        } else {
            let heading = "## 简历用表述"
            if body.contains(heading) {
                body += "\n- " + new
            } else {
                body += "\n\n" + heading + "\n\n- " + new
            }
        }
        try update(page, body: body)
        return true
    }

    // MARK: - 求职目标（一岗一版）

    func allTargets() throws -> [JobTarget] {
        var d = FetchDescriptor<JobTarget>(sortBy: [SortDescriptor(\.createdAt, order: .forward)])
        d.fetchLimit = 200
        return try context.fetch(d)
    }

    @discardableResult
    func createTarget(title: String, company: String = "", jd: String = "") throws -> JobTarget {
        let t = JobTarget(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                          company: company.trimmingCharacters(in: .whitespacesAndNewlines),
                          jd: jd.trimmingCharacters(in: .whitespacesAndNewlines))
        context.insert(t)
        try context.save()
        return t
    }

    func updateTarget(_ target: JobTarget, title: String, company: String, jd: String) throws {
        target.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.company = company.trimmingCharacters(in: .whitespacesAndNewlines)
        target.jd = jd
        target.updatedAt = Date()
        try context.save()
    }

    func deleteTarget(_ target: JobTarget) throws {
        context.delete(target)
        try context.save()
    }

    /// 把生成的简历存进这个目标 —— **连同生成时的知识库指纹**，
    /// 这样以后知识库变了才能提示「有新内容，可重新生成」。
    func saveResume(_ resume: Resume, for target: JobTarget, fingerprint: String) throws {
        target.resume = resume
        target.resumeFingerprint = fingerprint
        target.updatedAt = Date()
        try context.save()
    }

    // MARK: - 示例数据（开发验收用）

    func seedDemoIfEmpty() throws {
        guard try count() == 0 else { return }

        let p1 = try createPage(
            title: "会员增长体系重构",
            body: """
            2023.04 - 2024.11 在 [[某电商平台]] 担任 [[增长产品经理]]。

            主导会员体系从 3 档拆成 5 档，重做权益领取链路，解决分层粗放与权益感知弱的问题。

            | 指标 | 变化 |
            | --- | --- |
            | 复购率 | 18% → 27% |
            | 会员规模 | 68 万 → 120 万 |

            相关：[[新客首单转化链路优化]]　技能：[[增长策略]]、[[A/B 测试]]
            """,
            type: .project, tags: ["增长", "会员体系"])

        try createPage(
            title: "新客首单转化链路优化",
            body: """
            2023.01 - 2023.06 与设计、研发共 7 人重做新用户首单路径。

            砍掉 3 个冗余步骤，优化下单前的优惠券感知。

            - 首单转化率 9.2% → 14.6%
            - 人均首单时长缩短约 40 秒

            见 [[会员增长体系重构]] 是同期的主线项目。
            """,
            type: .project, tags: ["增长", "转化"])

        try createPage(
            title: "增长产品经理",
            body: "2023 年 4 月入职 [[某电商平台]]，负责会员体系与新客转化两条线。\n\n核心项目：[[会员增长体系重构]]",
            type: .role, tags: ["产品"])

        try createPage(
            title: "某电商平台",
            body: "2023.04 至今。\n\n相关：[[增长产品经理]]、[[会员增长体系重构]]",
            type: .company)

        try createPage(title: "增长策略", body: "围绕留存与复购的策略设计。", type: .skill)
        try createPage(title: "A/B 测试", body: "实验设计与显著性判断。", type: .skill)

        // 故意留一个未解析链接
        try createPage(
            title: "2024 年度总结",
            body: "本年度核心是 [[会员增长体系重构]]，另外参与了 [[流失预警模型]]。",
            type: .note)

        _ = p1
        try relinkAll()
    }
}
