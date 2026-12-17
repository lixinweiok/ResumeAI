import SwiftUI
import SwiftData

/// 页面阅读页：正文（`[[链接]]` 可点）+ 出处 + 关联。
///
/// **版式取向：杂志编辑风（editorial）。**
/// 这是用户长时间阅读自己经历的地方，靠"文章感"而不是"卡片感"来撑起分量：
///
/// - 大标题走系统 `.large` 导航标题 —— 34pt 且随滚动收起，是 iOS 最"大气"的标题形态
/// - 正文**直接落在页面底上**，不再包卡片。之前是
///   页面底 → 卡片 → 属性块 **三层嵌套**，有效正文宽度只剩约 275pt，这才是"小气"的主因
/// - 属性放最上面、默认展开；出处退到文章末尾 —— 元数据一眼可见
struct PageReaderView: View {
    let page: WikiPage
    @Binding var path: [WikiPage]

    @Environment(\.modelContext) private var context
    @Query private var allPages: [WikiPage]

    @State private var editing = false
    @State private var draftTitle = ""
    @State private var draftBody = ""
    @State private var pendingCreateTitle: String?
    @State private var toast: String?
    @State private var propsOpen = true

    private var store: KnowledgeStore { KnowledgeStore(context: context) }
    private var knownTitles: Set<String> { Set(allPages.map(\.title)) }
    private var backlinks: [WikiLink] { (try? store.backlinks(for: page)) ?? [] }
    private var outgoing: [WikiLink] { (try? store.outgoing(from: page)) ?? [] }

    var body: some View {
        Group {
            if editing {
                // 编辑态：**不进 ScrollView**，直接撑满整屏 ——
                // 之前它被塞在 ScrollView + padding 里，正文只有 320pt 高，写长文很难受。
                editor
            } else {
                reader
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(page.title)
        // .large：大标题随滚动收起。
        // 之前是 .inline（约 17pt），标题小、正文也小，整页没有一处"压得住场"。
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        draftTitle = page.title; draftBody = page.body; editing = true
                    } label: { Label("编辑", systemImage: "pencil") }

                    Button(role: .destructive) {
                        try? store.delete(page)
                        if !path.isEmpty { path.removeLast() }
                    } label: { Label("删除这一页", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("创建这个页面？", isPresented: Binding(
            get: { pendingCreateTitle != nil },
            set: { if !$0 { pendingCreateTitle = nil } }
        )) {
            Button("取消", role: .cancel) { pendingCreateTitle = nil }
            Button("创建") {
                if let t = pendingCreateTitle, let p = try? store.createPage(title: t) {
                    pendingCreateTitle = nil
                    path.append(p)
                }
            }
        } message: {
            Text("「\(pendingCreateTitle ?? "")」还不存在。创建后这条链接就连上了。")
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: Theme.Text.footnote, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.black.opacity(0.82))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .task {
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        withAnimation { self.toast = nil }
                    }
            }
        }
    }

    // MARK: - 阅读态

    /// 整篇就是一篇文章：抬头 → **属性** → 正文 → 出处 → 关联。
    /// "属性"和"出处"用浅底嵌入块，正文本身不着色 —— 层次靠留白和分隔线，不靠卡片。
    private var reader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                masthead

                propertiesBlock

                WikiBodyView(markdown: displayBody, knownTitles: knownTitles) { title in
                    open(title)
                }
                .textSelection(.enabled)

                if !page.sourceRefs.isEmpty { sourcesSection }

                if !outgoing.isEmpty || !backlinks.isEmpty { linkSection }
            }
            .padding(.horizontal, Theme.Space.margin)
            .padding(.top, Theme.Space.xs)
            // 底部留白给足：iOS 26 的悬浮 tab bar 会盖住内容末尾，
            // 「页面属性」那一行原本贴着它，显得局促
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 抬头：类型 + 来源 + 时间 + 标签。
    /// 不再重复显示标题 —— 上面的大标题已经是标题了。
    private var masthead: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            HStack(spacing: Theme.Space.sm) {
                TypeChip(label: page.type.label, symbol: page.type.symbol)

                Text(metaText)
                    .font(.system(size: Theme.Text.footnote))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }

            if !page.tags.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.system(size: Theme.Text.caption, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Theme.accentSoft)
                            .clipShape(Capsule())
                    }
                }
            }

            Hairline()
                .padding(.top, Theme.Space.xxs)
        }
    }

    /// `来自 2024述职报告.pptx · 今天更新`
    private var metaText: String {
        var parts: [String] = []
        if let src = page.sourceRefs.first?.title, !src.isEmpty {
            parts.append("来自 \(src)")
        } else {
            parts.append(sourceKind)
        }
        parts.append(Self.relativeDay(page.updatedAt) + "更新")
        return parts.joined(separator: " · ")
    }

    private static func relativeDay(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 {
            return "\(days) 天前"
        }
        return dayFormatter.string(from: d)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy.MM.dd"
        return f
    }()

    // MARK: - 正文

    /// 正文里「相关：[[X]]　技能：[[Y]]」这种**纯链接清单行**不再显示。
    ///
    /// 数据里仍然保留 —— 出链、反链、图谱全靠它，删了就都断了。
    /// 只是不再和下面「本页提到的」重复显示一遍。
    private var displayBody: String {
        page.body
            .components(separatedBy: "\n")
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.contains("[["), t.contains("]]") else { return true }
                for prefix in ["相关：", "技能：", "关联：", "相关:", "技能:"] where t.hasPrefix(prefix) {
                    return false
                }
                return true
            }
            .joined(separator: "\n")
    }

    // MARK: - 原文出处

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            SectionLabel("原文出处", symbol: "doc.text.magnifyingglass")

            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                ForEach(page.sourceRefs) { r in
                    HStack(alignment: .top, spacing: Theme.Space.sm) {
                        Image(systemName: "doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title)
                                .font(.system(size: Theme.Text.footnote, weight: .medium))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !r.locator.isEmpty {
                                Text(r.locator)
                                    .font(.system(size: Theme.Text.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(Theme.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))
        }
    }

    // MARK: - 关联（融进正文，不用卡片）

    /// 出链 / 反链不再用一块块卡片 —— 那样把一篇文章切得很碎。
    /// 这里用和「原文出处」一致的 SectionLabel 起头，链接本身交给 WikiBodyView 渲染，
    /// 风格和正文一致，`[[链接]]` 照样可点。
    private var outgoingMarkdown: String {
        outgoing.map { "[[\($0.toTitle)]]" }.joined(separator: "　")
    }

    /// 反链的正文 —— **和「本页提到的」格式完全一致**，只列来源页面名。
    /// 不再显示「相关：…」那种上下文说明（用户反馈：只展示页面就好）。
    private var backlinkMarkdown: String {
        var seen = Set<String>()
        var names: [String] = []
        for l in backlinks {
            guard let src = (try? store.page(id: l.fromPageId))?.title else { continue }
            if seen.insert(src).inserted { names.append(src) }
        }
        return names.map { "[[\($0)]]" }.joined(separator: "　")
    }

    private var linkSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            if !outgoing.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.md) {
                    SectionLabel("本页提到的", symbol: "arrow.up.right")
                    WikiBodyView(markdown: outgoingMarkdown, knownTitles: knownTitles) { open($0) }
                }
            }

            if !backlinks.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.md) {
                    SectionLabel("提到本页的", symbol: "arrow.turn.up.left")
                    WikiBodyView(markdown: backlinkMarkdown, knownTitles: knownTitles) { open($0) }
                }
            }
        }
    }

    // MARK: - 页面属性（顶部，默认展开）

    private var propertiesBlock: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            Hairline()

            Button {
                withAnimation(.easeInOut(duration: 0.18)) { propsOpen.toggle() }
            } label: {
                HStack(spacing: Theme.Space.sm) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(propsOpen ? 90 : 0))
                    SectionLabel("页面属性", symbol: "slider.horizontal.3")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if propsOpen { propRows }
        }
    }

    @ViewBuilder
    private var propRows: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            // 不再列"标题" —— 它就在上方的大标题里，重复显示是噪声
            propRow("square.grid.2x2", "类型", page.type.label, tint: Theme.accent)
            propRow("tray.and.arrow.down", "来源类型", sourceKind, tint: nil)

            if let src = page.sourceRefs.first?.title, !src.isEmpty {
                propRow("doc.text", "来源文件", src, tint: nil)
            }

            propRow("calendar", "收录", Self.day(page.createdAt), tint: nil)

            // 重要程度：这一页**本身**的分量，跟投什么岗位无关。
            // 内容太多、简历只有两页时，被略过的就是分低的那些 —— 所以要让用户看得见。
            if let imp = page.importance {
                propRow("star.fill", "重要程度",
                        "\(Int((imp * 100).rounded())) / 100",
                        tint: imp >= 0.7 ? Theme.accent : (imp >= 0.4 ? Theme.warn : .secondary))
            }

            if !Calendar.current.isDate(page.createdAt, inSameDayAs: page.updatedAt) {
                propRow("calendar.badge.clock", "更新", Self.day(page.updatedAt), tint: nil)
            }
        }
        .padding(Theme.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))
    }

    private func propRow(_ symbol: String, _ key: String, _ value: String, tint: Color?) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            propLabel(symbol, key)
            Text(value)
                .font(.system(size: Theme.Text.footnote))
                .foregroundStyle(tint ?? .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func propLabel(_ symbol: String, _ key: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.tertiary)
            Text(key).font(.system(size: Theme.Text.footnote)).foregroundStyle(.secondary)
        }
        .frame(width: 82, alignment: .leading)
    }

    private static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd"
        return f.string(from: d)
    }

    /// 由来源文件的扩展名推出「来源类型」
    private var sourceKind: String {
        guard let first = page.sourceRefs.first?.title, !first.isEmpty else {
            return "访谈 / 手动创建"
        }
        let ext = (first as NSString).pathExtension.lowercased()
        switch ext {
        case "docx", "doc":   return "Word 文档"
        case "xlsx", "xls":   return "Excel 表格"
        case "pptx", "ppt":   return "PPT 演示"
        case "pdf":           return "PDF"
        case "jpg", "jpeg", "png", "heic", "webp", "gif": return "图片"
        case "txt", "md", "csv", "html", "json": return "文本文件"
        case "":              return "访谈 / 手动创建"
        default:              return ext.uppercased()
        }
    }

    /// 打开一个链接目标；不存在就问要不要建
    private func open(_ title: String) {
        if let t = try? store.page(named: title) {
            if t.id != page.id { path.append(t) }
        } else {
            pendingCreateTitle = title
        }
    }

    // MARK: - 编辑

    /// 全屏编辑器 —— 正文占了整屏，写长文不再挤在卡片里滚动。
    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("标题", text: $draftTitle)
                .font(.system(size: Theme.Text.subtitle, weight: .semibold))
                .padding(.horizontal, Theme.Space.margin)
                .padding(.vertical, Theme.Space.lg)
                .background(Color(.secondarySystemGroupedBackground))

            HStack(spacing: 6) {
                Image(systemName: "link").font(.system(size: 11))
                Text("用 [[页面标题]] 建立双向链接，保存后自动重算关联")
                    .font(.system(size: Theme.Text.caption))
            }
            .foregroundStyle(.tertiary)
            .padding(.horizontal, Theme.Space.margin)
            .padding(.vertical, Theme.Space.md)

            Hairline()

            TextEditor(text: $draftBody)
                .font(.system(size: 15, design: .monospaced))
                .lineSpacing(5)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: Theme.Space.md) {
                Button("取消") { editing = false }
                    .buttonStyle(SecondaryButtonStyle())

                Button("保存") {
                    do {
                        try store.update(page, title: draftTitle, body: draftBody)
                        editing = false
                        toast = "已保存"
                    } catch {
                        toast = "保存失败：\(error.localizedDescription)"
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(.horizontal, Theme.Space.margin)
            .padding(.bottom, Theme.Space.lg)
        }
        .background(Color(.systemGroupedBackground))
    }
}
