import Foundation

/// 执行访谈官解析出来的动作。
///
/// 为什么单独抽一个类型：这套逻辑要**能在没有 UI 的情况下推理清楚** ——
/// 「按标题查知识库 → 转成简历条目 → 写进覆盖层」这几步错了最难查，
/// 所以尽量让它贴着数据、远离视图。
@MainActor
struct ResumeAgentRunner {

    let store: KnowledgeStore
    let state: AppState

    struct Outcome {
        /// 逐条执行结果（拼进对话回复，让用户知道哪条没找到）
        var notes: [String] = []
        /// 需要触发一次重新生成
        var needsGenerate = false
        /// 是否真的改动了东西
        var changed = false
        /// 是否只改动了简历（用于决定要不要挂“撤销”入口）
        var resumeChanged = false
        /// 用户点“撤销”时展示的说明
        var undoNote: String?
        /// **高风险操作**：不替用户拍板，等他点确认
        var pending: PendingConfirmation?

        /// 只根据执行器真正写入的结果拼消息，模型回复不能覆盖它。
        var statusMessage: String {
            var lines = notes
            if needsGenerate { lines.append("正在重新生成简历。") }
            if lines.isEmpty {
                lines.append(changed ? "操作已完成。" : "没有执行任何更改。")
            }
            return lines.map { "· " + $0 }.joined(separator: "\n")
        }
    }

    /// 会真的删掉东西、且**没有撤销**的知识库操作。
    /// wiki 页面没有撤销栈（撤销只管简历），所以这两件事必须让用户确认。
    enum PendingConfirmation: Equatable {
        case deletePage(id: String, title: String)
        case mergePages(titles: [String])

        var title: String {
            switch self {
            case .deletePage:  return "删除这一页？"
            case .mergePages:  return "归纳成一页？"
            }
        }

        var message: String {
            switch self {
            case .deletePage(_, let t):
                return "「\(t)」会被**永久删除**，知识库没有撤销。"
            case .mergePages(let ts):
                return "把「\(ts.joined(separator: "」「"))」归纳成一页。"
                     + "原页会被删掉（内容没并进去的页会保留），这一步没法撤销。"
            }
        }
    }

    /// 动**简历**的动作（其余的都是动**知识库**的）
    private static let resumeActionTypes: Set<String> = [
        "add_item", "add_new", "delete_item", "delete_bullet", "delete_module",
        "edit_item", "edit_bullet", "edit_profile", "delete_profile",
        "polish_bullet", "generate", "list_resume",
    ]

    /// 执行一串动作。
    ///
    /// - Parameter target: 求职目标。**只有简历侧的动作需要它** ——
    ///   查/改/删/归纳知识库都不该因为"还没建求职目标"就被挡住。
    ///
    /// 整批简历动作共用一个撤销点：用户只说了一句话，
    /// 按一次「撤销」就该把这句话带来的改动全部回退。
    func run(_ actions: [AgentAction], for target: JobTarget?) async -> Outcome {
        var out = Outcome()
        guard !actions.isEmpty else { return out }

        // ── 知识库侧：不需要求职目标 ──
        for a in actions where !Self.resumeActionTypes.contains(a.type) {
            await runKnowledgeAction(a, into: &out)
        }

        // ── 简历侧 ──
        let resumeOnes = actions.filter { Self.resumeActionTypes.contains($0.type) }
        if !resumeOnes.isEmpty {
            if let target {
                await runResumeActions(resumeOnes, for: target, into: &out)
            } else {
                out.notes.append("你还没有求职目标，要改简历先到「简历」页加一个。")
            }
        }
        return out
    }

    // MARK: - 知识库侧（wiki 的增删改查 + 归纳）

    private func runKnowledgeAction(_ a: AgentAction, into out: inout Outcome) async {
        switch a.type {

        case "list_pages":
            let q = a.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let all = (try? store.allPages()) ?? []
            let hits = q.isEmpty ? all : all.filter { p in
                p.title.localizedCaseInsensitiveContains(q)
                    || p.body.localizedCaseInsensitiveContains(q)
                    || p.tags.contains { $0.localizedCaseInsensitiveContains(q) }
            }
            guard !hits.isEmpty else {
                out.notes.append(q.isEmpty ? "知识库还是空的。" : "知识库里没有匹配「\(q)」的页面。")
                return
            }
            let shown = hits.prefix(15)
            var text = "知识库里\(q.isEmpty ? "一共" : "匹配「\(q)」的有") \(hits.count) 页：\n"
            text += shown.map { "· [[\($0.title)]]" }.joined(separator: "\n")
            if hits.count > shown.count { text += "\n…还有 \(hits.count - shown.count) 页" }
            out.notes.append(text)

        case "read_page":
            guard let page = findPage(a.pageTitle) else {
                out.notes.append("知识库里没有找到「\(a.pageTitle)」")
                return
            }
            let body = page.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = body.count > 6000 ? String(body.prefix(6000)) + "\n…（已截断）" : body
            out.notes.append("「\(page.title)」的完整正文：\n\(shown.isEmpty ? "（正文为空）" : shown)")

        case "create_page":
            let title = a.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                out.notes.append("没听清要新建哪一页")
                return
            }
            if let _ = try? store.page(named: title) {
                out.notes.append("知识库里已经有「\(title)」，没有重复新建。")
                return
            }
            do {
                _ = try store.createPage(title: title, body: a.new,
                                         type: PageType(rawValue: a.pageType) ?? .note)
                out.changed = true
                out.notes.append("已在知识库里新建页面「\(title)」")
            } catch {
                out.notes.append("新建「\(title)」时出错：\(error.localizedDescription)")
            }

        case "edit_page":
            guard let page = findPage(a.pageTitle) else {
                out.notes.append("知识库里没有找到「\(a.pageTitle)」")
                return
            }
            let text = a.new.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacingBody = a.field != "title" && a.mode == "replace"
            if !replacingBody, text.isEmpty {
                out.notes.append("没听清要改成什么")
                return
            }
            let oldTitle = page.title
            do {
                if a.field == "title" {
                    try store.update(page, title: text)
                    out.notes.append("把页面「\(oldTitle)」改名成了「\(text)」")
                } else if a.mode == "replace" {
                    try store.update(page, body: a.new)
                    out.notes.append(a.new.isEmpty ? "清空了「\(oldTitle)」的正文" : "重写了「\(oldTitle)」的正文")
                } else {
                    // 默认**追加**：整段覆盖是最容易把用户写的东西弄丢的操作，
                    // 只有他明确说「重写/覆盖/替换」时才走上面的 replace
                    let merged = page.body.isEmpty ? text : page.body + "\n\n" + text
                    try store.update(page, body: merged)
                    out.notes.append("往「\(oldTitle)」里追加了一段")
                }
                out.changed = true
            } catch {
                out.notes.append("改「\(oldTitle)」时出错：\(error.localizedDescription)")
            }

        case "replace_text":
            guard let page = findPage(a.pageTitle) else {
                out.notes.append("知识库里没有找到「\(a.pageTitle)」")
                return
            }
            let old = a.old.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !old.isEmpty else {
                out.notes.append("没听清要从「\(page.title)」里删掉哪段原文")
                return
            }
            guard page.body.contains(old) else {
                out.notes.append("「\(page.title)」正文里没有找到原文「\(old)」，没有改动。")
                return
            }
            let updated = page.body.replacingOccurrences(of: old, with: a.new)
            guard updated != page.body else {
                out.notes.append("替换前后的内容相同，没有改动。")
                return
            }
            do {
                try store.update(page, body: updated)
                out.changed = true
                out.notes.append(a.new.isEmpty
                                 ? "已从「\(page.title)」里删除原文「\(old)」"
                                 : "已把「\(page.title)」里的「\(old)」替换成「\(a.new)」")
            } catch {
                out.notes.append("改「\(page.title)」时出错：\(error.localizedDescription)")
            }

        case "delete_page":
            guard let page = findPage(a.pageTitle) else {
                out.notes.append("知识库里没有找到「\(a.pageTitle)」")
                return
            }
            out.pending = .deletePage(id: page.id, title: page.title)
            out.notes.append("已找到「\(page.title)」，但**尚未删除**；需要你点确认后才会执行。")

        case "merge_pages":
            var seen = Set<String>()
            var uniq: [WikiPage] = []
            for t in a.pageTitles {
                guard let p = findPage(t), !seen.contains(p.id) else { continue }
                seen.insert(p.id)
                uniq.append(p)
            }
            guard uniq.count >= 2 else {
                out.notes.append("归纳至少要找到 2 页（现在只找到 \(uniq.count) 页），"
                                 + "标题要和知识库里的一致。")
                return
            }
            out.pending = .mergePages(titles: uniq.map(\.title))
            out.notes.append("已找到要归纳的 \(uniq.count) 页，但**尚未执行**；需要你点确认。")

        default:
            break      // 后端已经把未知类型过滤掉了，这里只是兜底
        }
    }

    /// 用户点了「确认」之后，才真正执行的高风险操作
    func confirm(_ pending: PendingConfirmation) async -> Outcome {
        var out = Outcome()
        switch pending {

        case .deletePage(let id, let title):
            guard let page = try? store.page(id: id) else {
                out.notes.append("这一页已经不在了，可能刚被删过。")
                return out
            }
            do {
                try store.delete(page)
                out.changed = true
                out.notes.append("删掉了知识库页面「\(title)」")
            } catch {
                out.notes.append("删「\(title)」时出错：\(error.localizedDescription)")
            }

        case .mergePages(let titles):
            let pages = titles.compactMap { findPage($0) }
            guard pages.count >= 2 else {
                out.notes.append("源页面不足 2 页，已经取消。")
                return out
            }
            await mergeIntoOne(pages, into: &out)
        }
        return out
    }

    /// 归纳：调后端把几页合成一页，然后删掉被并掉的源页。
    ///
    /// ⚠️ 关键安全设计：后端会回报**哪些源页一个字都没被用上**。
    /// 那些页**保留不删** —— 归纳最怕的就是模型漏掉一段经历，
    /// 顺手把原页删了，那份经历就永久没了。
    private func mergeIntoOne(_ pages: [WikiPage], into out: inout Outcome) async {
        let sourceIds = Set(pages.map(\.id))
        let briefs = ((try? store.allPages()) ?? [])
            .filter { !sourceIds.contains($0.id) }
            .prefix(200)
            .map { ExistingPageBrief(id: $0.id, title: $0.title, summary: $0.excerpt) }

        do {
            let r = try await APIClient.shared.summarize(
                pages: pages.map { SummarizeSource(title: $0.title, body: $0.body, tags: $0.tags) },
                newTitle: "",
                existingPages: Array(briefs))

            // 用**标题最接近的源页**承载合并结果：指向它的 [[链接]] 会跟着改名走，不会变断链
            let anchor = pages.first { $0.title == r.title } ?? pages[0]
            let anchorID = anchor.id
            try store.update(anchor, title: r.title, body: r.bodyMarkdown, tags: r.tags)

            let unused = Set(r.unusedTitles)
            var kept: [String] = []
            for p in pages where p.id != anchorID {
                if unused.contains(p.title) { kept.append(p.title); continue }
                try store.delete(p)
            }

            out.changed = true
            out.notes.append("把 \(pages.count) 页归纳成了「\(r.title)」")
            if !kept.isEmpty {
                out.notes.append("⚠️「\(kept.joined(separator: "」「"))」的内容没能并进去，"
                                 + "**原页已保留**，你看过再决定要不要删。")
            }
        } catch {
            out.notes.append("归纳失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 简历侧

    private func runResumeActions(_ actions: [AgentAction], for target: JobTarget,
                                  into out: inout Outcome) async {
        state.pushUndo(targetId: target.id, snapshot: target.override)
        var o = target.override
        /// 要点改动要回写到引用页，先攒着，等覆盖层存好再统一写
        var pendingSync: [(pageId: String, oldText: String, newText: String)] = []
        /// 写入成功后才能展示的成功消息；保存失败时不能提前说“已完成”。
        var successNotes: [String] = []
        /// ⚠️ 必须单独记"**简历侧**有没有真的改动"。
        /// 直接用 `out.changed` 会被知识库侧的动作污染：一句话里既有"删页"又有"改简历"时，
        /// 哪怕简历一个字没动，也会留下一个撤销点（按下去什么都没发生）。
        var resumeChanged = false

        for a in actions {
            switch a.type {
            case "generate":
                out.needsGenerate = true

            case "list_resume":
                out.notes.append(resumeOutline(target))

            case "polish_bullet":
                guard let hit = findBullet(itemTitle: a.itemTitle, old: a.old, in: target) else {
                    out.notes.append("没找到要润色的那条要点")
                    continue
                }
                let sourceText = (try? store.page(id: hit.pageId))?.body ?? ""
                do {
                    let r = try await APIClient.shared.polish(
                        bullet: hit.text, jd: target.jd, sourceText: sourceText)
                    if r.changed {
                        o.edit(bulletKey: hit.key, to: r.bullet)
                        pendingSync.append((hit.pageId, hit.text, r.bullet))
                        successNotes.append("润色了「\(hit.itemTitle)」里的一条要点")
                        resumeChanged = true
                    } else {
                        out.notes.append("这条要点没改：\(r.rejectedReason)")
                    }
                } catch {
                    out.notes.append("润色失败：\(error.localizedDescription)")
                }

            case "delete_item":
                if let it = findItem(a.itemTitle, in: target) {
                    o.hide(itemKey: it.itemKey)
                    successNotes.append("删掉了「\(it.title)」")
                    resumeChanged = true
                } else {
                    out.notes.append("没找到要删的经历「\(a.itemTitle)」")
                }

            case "delete_bullet":
                let old = a.old.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !old.isEmpty else {
                    out.notes.append("没听清要删哪条要点")
                    continue
                }
                if let hit = findBullet(itemTitle: a.itemTitle, old: old, in: target) {
                    o.hide(bulletKey: hit.key)
                    successNotes.append("删掉了「\(hit.itemTitle)」里的要点「\(hit.text)」")
                    resumeChanged = true
                } else {
                    out.notes.append("没找到要删的那条要点")
                }

            case "delete_module":
                let section = a.section.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ResumeModule(rawValue: section) != nil else {
                    out.notes.append("没看懂要删哪个模块：\(section)")
                    continue
                }
                if section == ResumeModule.profile.rawValue {
                    let p = target.displayResume?.profile
                    let hasProfile = p?.name.isEmpty == false || p?.headline.isEmpty == false
                        || p?.email.isEmpty == false || p?.phone.isEmpty == false
                        || p?.city.isEmpty == false
                    guard hasProfile else {
                        out.notes.append("当前简历里没有可删除的个人信息。")
                        continue
                    }
                    o.headerHidden = true
                    successNotes.append("删掉了简历里的个人信息模块")
                } else if target.displayResume?.sections.contains(where: { $0.name == section }) == true {
                    o.hide(module: section)
                    successNotes.append("删掉了简历里的「\(section)」模块")
                } else {
                    out.notes.append("当前简历里没有「\(section)」模块")
                    continue
                }
                resumeChanged = true

            case "edit_item":
                if let it = findItem(a.itemTitle, in: target) {
                    var e = ResumeOverride.ItemEdit()
                    switch a.field {
                    case "title":  e.title = a.new
                    case "org":    e.org = a.new
                    case "role":   e.role = a.new
                    case "period": e.period = a.new
                    default:       break
                    }
                    if e.isEmpty {
                        out.notes.append("没看懂要改「\(it.title)」的哪个字段")
                    } else {
                        o.edit(itemKey: it.itemKey, e)
                        successNotes.append("改了「\(it.title)」的\(fieldLabel(a.field))")
                        resumeChanged = true
                    }
                } else {
                    out.notes.append("没找到要改的经历「\(a.itemTitle)」")
                }

            case "edit_bullet":
                if let hit = findBullet(itemTitle: a.itemTitle, old: a.old, in: target) {
                    if a.new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        o.hide(bulletKey: hit.key)
                        successNotes.append("删掉了「\(hit.itemTitle)」里的一条要点")
                    } else {
                        o.edit(bulletKey: hit.key, to: a.new)
                        pendingSync.append((hit.pageId, hit.text, a.new))
                        successNotes.append("改了「\(hit.itemTitle)」里的一条要点")
                    }
                    resumeChanged = true
                } else {
                    out.notes.append("没找到要改的那条要点")
                }

            case "edit_profile":
                guard target.displayResume != nil else {
                    out.notes.append("这个求职目标还没有生成简历，暂时没有个人信息可改。")
                    continue
                }
                var e = ResumeOverride.ProfileEdit()
                let value = a.new.trimmingCharacters(in: .whitespacesAndNewlines)
                switch a.field {
                case "name":     e.name = value
                case "headline": e.headline = value
                case "email":    e.email = value
                case "phone":    e.phone = value
                case "city":     e.city = value
                default:
                    out.notes.append("没看懂要改个人信息的哪个字段")
                    continue
                }
                o.editProfile(e)
                resumeChanged = true
                let label = profileFieldLabel(a.field)
                successNotes.append(value.isEmpty
                                   ? "已从简历里删除\(label)"
                                   : "已把简历里的\(label)改成「\(value)」")

            case "delete_profile":
                guard target.displayResume != nil else {
                    out.notes.append("这个求职目标还没有生成简历，暂时没有个人信息可删。")
                    continue
                }
                let p = target.displayResume!.profile
                let hasProfile = !p.name.isEmpty || !p.headline.isEmpty
                    || !p.email.isEmpty || !p.phone.isEmpty || !p.city.isEmpty
                guard hasProfile else {
                    out.notes.append("当前简历里没有可删除的个人信息。")
                    continue
                }
                o.headerHidden = true
                resumeChanged = true
                successNotes.append("删掉了简历整块个人信息")

            case "add_new":
                // 用户**当场口述了一条新内容**（知识库里还没有）：
                // 先在知识库里建一页，再放进简历 ——
                // 知识库是真相源，简历上不该出现知识库里没有的东西（那是「乱编」的定义）。
                let text = a.new.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    out.notes.append("没听清要加的内容")
                } else {
                    let section = a.section.isEmpty ? ResumeModule.skill.rawValue : a.section
                    if let page = createPage(title: text, section: section) {
                        o.add(resumeItem(from: page), toSection: section)
                        successNotes.append("加了一条「\(section)」：\(text)")
                        resumeChanged = true
                    } else {
                        out.notes.append("没能把「\(text)」存进知识库")
                    }
                }

            case "add_item":
                if let page = findPage(a.pageTitle) {
                    let section = sectionName(for: page)
                    o.add(resumeItem(from: page), toSection: section)
                    successNotes.append("把「\(page.title)」加进了\(section)")
                    resumeChanged = true
                } else {
                    out.notes.append("知识库里没有找到「\(a.pageTitle)」")
                }

            default:
                break
            }
        }

        if resumeChanged {
            let previous = target.override
            target.override = o
            do {
                try store.save()
                out.changed = true
                out.resumeChanged = true
                out.undoNote = successNotes.last ?? "已更新简历"
                out.notes.append(contentsOf: successNotes)
                // 要点改动同步回它的引用页（**标题改动不回写** —— 用户明确要求）。
                for s in pendingSync {
                    do {
                        _ = try store.syncBulletEdit(pageId: s.pageId, oldText: s.oldText,
                                                     newText: s.newText)
                    } catch {
                        out.notes.append("简历已更新，但引用页同步失败：\(error.localizedDescription)")
                    }
                }
            } catch {
                target.override = previous
                try? store.save()
                out.notes.append("简历改动没有保存，未完成：\(error.localizedDescription)")
            }
        } else {
            // 什么都没改 → 把刚压进去的撤销点弹掉。
            // 否则用户按「撤销」会以为改了什么，实际只是把同一份数据写回去。
            _ = state.popUndo()
        }
    }

    /// 「我简历里现在有什么」—— 纯只读，不改任何数据
    private func resumeOutline(_ target: JobTarget) -> String {
        guard let r = target.displayResume else { return "这个求职目标还没有生成过简历。" }
        let sections = r.sections.filter { !$0.items.isEmpty }
        guard !sections.isEmpty else { return "简历还是空的。" }
        var lines: [String] = ["当前简历："]
        let p = r.profile
        let profile = [p.name, p.headline, p.email, p.phone, p.city]
            .filter { !$0.isEmpty }
        if !profile.isEmpty {
            lines.append("**个人信息**")
            lines.append("· " + profile.joined(separator: " · "))
        }
        for s in sections {
            lines.append("**\(s.name)**")
            for item in s.items {
                lines.append("· \(item.title)")
                for b in item.bullets {
                    lines.append("  - \(b.text)")
                }
            }
        }
        let total = sections.reduce(0) { $0 + $1.items.count }
        lines.append("（共 \(sections.count) 个模块、\(total) 条）")
        return lines.joined(separator: "\n")
    }

    // MARK: - 定位

    /// 按标题找简历里的一条经历。先精确、再包含 ——
    /// 模型转述时常常会漏掉几个字（「会员增长体系重构」说成「会员体系重构」）。
    func findItem(_ title: String, in target: JobTarget) -> ResumeItem? {
        guard let r = target.displayResume else { return nil }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let all = r.sections.flatMap(\.items)
        if let exact = all.first(where: { $0.title == t }) { return exact }
        return all.first { $0.title.contains(t) || t.contains($0.title) }
    }

    /// 按「哪条经历 + 原文片段」定位一条要点
    func findBullet(itemTitle: String, old: String, in target: JobTarget)
        -> (key: String, text: String, itemTitle: String, pageId: String)? {
        guard let item = findItem(itemTitle, in: target) else { return nil }
        let needle = old.trimmingCharacters(in: .whitespacesAndNewlines)
        for b in item.bullets where needle.isEmpty || b.text.contains(needle) {
            // 引用页：优先用这条要点自己引用的页面，退回它所属经历的来源页
            let pageId = b.citations.first { (try? store.page(id: $0)) != nil } ?? item.atomId
            return (item.bulletKey(b), b.text, item.title, pageId)
        }
        return nil
    }

    /// 按标题找知识库页面（访谈官说「把 XX 加进来」时的那一步查询）
    func findPage(_ title: String) -> WikiPage? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let p = try? store.page(named: t) { return p }
        let all = (try? store.allPages()) ?? []
        return all.first { $0.title.contains(t) || t.contains($0.title) }
    }

    /// 在知识库里新建一页（访谈官「帮我加一条…」用）。
    /// 已有同名页面就直接复用，不建重复页。
    private func createPage(title: String, section: String) -> WikiPage? {
        if let existing = try? store.page(named: title) { return existing }
        do {
            return try store.createPage(title: title, body: title,
                                        type: pageType(for: section), tags: [section])
        } catch {
            return nil
        }
    }

    /// 简历模块 → 知识库页面类型
    private func pageType(for section: String) -> PageType {
        switch section {
        case ResumeModule.profile.rawValue:   return .person
        case ResumeModule.strength.rawValue:  return .strength
        case ResumeModule.skill.rawValue:     return .skill
        case ResumeModule.education.rawValue: return .education
        case ResumeModule.project.rawValue:   return .project
        default:                              return .role
        }
    }

    // MARK: - 转换

    /// 知识库页面属于简历的哪个模块
    func sectionName(for page: WikiPage) -> String {
        switch page.type {
        case .project:            return ResumeModule.project.rawValue
        case .education:          return ResumeModule.education.rawValue
        case .skill:              return ResumeModule.skill.rawValue      // 技能单独成模块
        case .strength:           return ResumeModule.strength.rawValue
        case .person:             return ResumeModule.profile.rawValue
        default:                  return ResumeModule.experience.rawValue
        }
    }

    /// 知识库页面 → 简历条目
    func resumeItem(from page: WikiPage) -> ResumeItem {
        let atom = PageToAtom.atom(from: page)
        var bullets: [Bullet] = []

        let summary = atom.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            bullets.append(Bullet(text: summary, citations: [atom.atomId],
                                  sourceTitles: [page.title], judgeScore: 0.8))
        }
        for m in atom.metrics.prefix(3) where !m.display.isEmpty {
            let text = "\(m.name)：\(m.display)"
            if !bullets.contains(where: { $0.text == text }) {
                bullets.append(Bullet(text: text, citations: [atom.atomId],
                                      sourceTitles: [page.title], judgeScore: 0.8))
            }
        }
        // 一条要点都没有的话，简历上就只剩个光标题 —— 给个出处兜底
        if bullets.isEmpty {
            bullets.append(Bullet(text: "来自知识库页面「\(page.title)」",
                                  citations: [atom.atomId],
                                  sourceTitles: [page.title], judgeScore: 0.5))
        }

        return ResumeItem(atomId: atom.atomId, title: page.title, org: nil, role: nil,
                          period: "", bullets: bullets,
                          importance: page.importance, relevance: nil)
    }

    private func fieldLabel(_ f: String) -> String {
        switch f {
        case "title":  return "标题"
        case "org":    return "公司"
        case "role":   return "职位"
        case "period": return "时间"
        default:       return f
        }
    }

    private func profileFieldLabel(_ f: String) -> String {
        switch f {
        case "name":     return "姓名"
        case "headline": return "一句话定位"
        case "email":    return "邮箱"
        case "phone":    return "电话"
        case "city":     return "求职城市"
        default:         return f
        }
    }
}
