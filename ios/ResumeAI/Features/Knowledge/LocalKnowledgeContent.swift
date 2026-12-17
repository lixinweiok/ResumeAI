import SwiftUI
import SwiftData

/// 本地知识库 —— **首屏就是一篇 wiki 页面**（Obsidian 的「首页笔记 / MOC」形态）。
///
/// 不摆卡片墙：把页面按类型分组，用 `[[双向链接]]` 串成一篇可点的索引文档。
/// 搜索也是直接过滤这篇文档，而不是切到另一个列表。
struct LocalKnowledgeContent: View {
    @Binding var path: [WikiPage]

    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Query(sort: \WikiPage.updatedAt, order: .reverse) private var allPages: [WikiPage]

    @State private var query = ""
    @State private var showNew = false
    @State private var showClearAll = false
    @State private var newTitle = ""
    @State private var toast: String?
    @State private var showGraph = false
    @State private var showInterview = false
    @State private var showTags = false
    /// 哪些分组是**展开**的。
    ///
    /// ⚠️ 用「已展开」而不是「已收起」来记：默认状态应该是**全部收起** ——
    /// 集合是空的，正好就是全收起。以前记的是「已收起」，空集合等于全部展开，
    /// 一进知识库就是长长一大片。
    @State private var expanded: Set<String> = []

    private var store: KnowledgeStore { KnowledgeStore(context: context) }
    private var knownTitles: Set<String> { Set(allPages.map(\.title)) }

    /// 列表数据源：搜索过滤 + 按更新时间倒序
    private var shown: [WikiPage] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return allPages }
        return allPages.filter {
            $0.title.lowercased().contains(q) || $0.body.lowercased().contains(q)
        }
    }

    /// 图谱连线数（必须和 KnowledgeGraphView 的算法一致）
    private var linkCount: Int {
        let all = (try? context.fetch(FetchDescriptor<WikiLink>())) ?? []
        var seen = Set<String>()
        for l in all {
            guard let to = l.toPageId, to != l.fromPageId else { continue }
            seen.insert(l.fromPageId < to ? "\(l.fromPageId)|\(to)" : "\(to)|\(l.fromPageId)")
        }
        return seen.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顺序：先搜索、再上传。
            // 上传原本是一整条醒目的大按钮压在顶上，把搜索框挤到第二屏去了 ——
            // 而「按标题/正文找页面」才是这个页面的主要动作。
            searchBar
            uploadButton

            if allPages.isEmpty {
                emptyState
            } else if shown.isEmpty {
                Spacer()
                VStack(spacing: Theme.Space.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配「\(query)」的页面")
                        .font(.system(size: Theme.Text.callout))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                pageList
            }
        }
            .background(Color(.systemGroupedBackground))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showGraph = true } label: {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                    }
                    .accessibilityLabel("关系图谱")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { newTitle = ""; showNew = true } label: {
                            Label("新建页面", systemImage: "square.and.pencil")
                        }
                        Button { Task { await importFromIma() } } label: {
                            Label("从 ima 导入素材", systemImage: "arrow.down.doc")
                        }
                        Divider()
                        // 直接切到首页那个 tab —— 访谈官本来就在第一个 tab，
                        // 再 fullScreenCover 开一个等于同一个页面出现两次
                        Button { state.requestedTab = 0 } label: {
                            Label("跟 AI 访谈官聊聊", systemImage: "bubble.left.and.bubble.right")
                        }
                        Button { showTags = true } label: {
                            Label("按标签浏览", systemImage: "number")
                        }
                        Divider()
                        // 危险操作 —— 必须二次确认，且用红色
                        Button(role: .destructive) { showClearAll = true } label: {
                            Label("清除所有页面", systemImage: "trash")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .fullScreenCover(isPresented: $showInterview) { InterviewView() }
            .sheet(isPresented: $showGraph) { KnowledgeGraphView(path: $path) }
            .sheet(isPresented: $showTags) { TagBrowserView(path: $path) }
            .alert("清除所有页面？", isPresented: $showClearAll) {
                Button("取消", role: .cancel) {}
                Button("全部清除", role: .destructive) {
                    try? store.deleteAll()
                    path.removeAll()
                }
            } message: {
                Text("会删掉知识库里的全部 \(allPages.count) 个页面，以及它们之间的所有链接。\n\n这个操作无法撤销。")
            }
            .alert("新建页面", isPresented: $showNew) {
                TextField("页面标题", text: $newTitle)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    if let p = try? store.createPage(title: t) { path.append(p) }
                }
            } message: {
                Text("标题要和你在正文里写的 [[标题]] 一致，才能连上。")
            }
            .task { consumeDevHooks() }
            .onChange(of: state.devOpenPageTitle) { _, _ in consumeDevHooks() }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .padding(.bottom, 20)
                        .task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            withAnimation { self.toast = nil }
                        }
                }
            }
    }

    // MARK: - 目录（按简历模块分组）

    private struct Folder: Identifiable {
        var id: String
        var name: String
        var symbol: String
        var pages: [WikiPage]
    }

    /// 页面按「简历模块」归档成目录 —— 上传的每份材料最终都会落到对应目录里。
    /// 不属于任何一个模块的（技能、人物、笔记）进「其他」。
    private var folders: [Folder] {
        var out: [Folder] = []
        var used = Set<String>()

        for m in ResumeModule.allCases {
            let ps = shown.filter { m.pageTypes.contains($0.type) }
            guard !ps.isEmpty else { continue }
            out.append(Folder(id: m.rawValue, name: m.rawValue, symbol: m.symbol, pages: ps))
            used.formUnion(ps.map(\.id))
        }

        let rest = shown.filter { !used.contains($0.id) }
        if !rest.isEmpty {
            out.append(Folder(id: "_other", name: "其他", symbol: "tray.full", pages: rest))
        }
        return out
    }

    private var pageList: some View {
        ScrollView {
            // 分组之间 22pt —— 之前 14pt，加上行内也挤，整页没有"段落感"
            LazyVStack(spacing: Theme.Space.xl) {
                ForEach(folders) { folder in
                    folderView(folder)
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.top, Theme.Space.xs)
            // 给 iOS 26 的悬浮 tab bar 让出位置，最后一个分组不会压在下巴底下
            .padding(.bottom, 56)
        }
    }

    private func folderView(_ folder: Folder) -> some View {
        let isOpen = expanded.contains(folder.id)
        return VStack(spacing: 0) {
            // 目录头
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isOpen { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
                }
            } label: {
                HStack(spacing: Theme.Space.md) {
                    // 左侧色条 —— 让「这是一层分组」一眼可见
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: 3, height: 15)

                    Image(systemName: folder.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 18)
                    Text(folder.name)
                        .font(.system(size: 14.5, weight: .bold))   // 比 17pt 收敛
                        .foregroundStyle(.primary)
                    Text("\(folder.pages.count)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Theme.accentSoft)
                        .clipShape(Capsule())
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                }
                .padding(.horizontal, Theme.Space.md)
                .padding(.vertical, 11)
                .background(isOpen ? Theme.accent.opacity(0.06) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                Hairline(inset: Theme.Space.lg)
                ForEach(Array(folder.pages.enumerated()), id: \.element.id) { idx, page in
                    NavigationLink(value: page) {
                        pageRow(page)
                    }
                    .buttonStyle(.plain)
                    if idx < folder.pages.count - 1 {
                        Hairline(inset: 56)
                    }
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .cardShadow()
    }

    /// 一行 = 标题 + 一行摘要 + 时间。
    ///
    /// **加了摘要**：之前是纯标题的单行列表（14pt + 11pt 竖向内边距），
    /// 一行只有十几个字，整页像一串目录编号 —— 这是"小气"的另一半原因。
    /// 摘要只取一行，不展开，保证列表仍然扫得快。
    private func pageRow(_ page: WikiPage) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: page.type.symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 17)
                .padding(.top, 2.5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(page.title)
                        .font(.system(size: 14, weight: .medium))    // 17 → 14
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let imp = page.importance {
                        importanceBadge(imp)
                    }
                }

                let excerpt = page.excerpt
                if !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
            }

            Spacer(minLength: Theme.Space.sm)

            Text(Self.dateText(page.updatedAt))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .padding(.top, 3)
        }
        .padding(.leading, Theme.Space.lg + 4)
        .padding(.trailing, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md + 2)
        .contentShape(Rectangle())
    }

    /// 重要程度徽标 —— 整理这一页时模型顺手打的分（0~1）。
    ///
    /// 为什么值得展示：这个分数**跟求职目标无关**，是这一页本身的分量。
    /// 看得见它，用户才知道「内容太多时被略过的会是哪些」。
    /// 用整数百分制显示，比「0.85」好读。
    @ViewBuilder
    private func importanceBadge(_ v: Double) -> some View {
        let pct = Int((v * 100).rounded())
        let tint: Color = v >= 0.7 ? Theme.accent : (v >= 0.4 ? Theme.warn : .secondary)
        HStack(spacing: 2.5) {
            Image(systemName: "star.fill").font(.system(size: 8))
            Text("\(pct)")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(0.12))
        .clipShape(Capsule())
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy.MM.dd"
        return f
    }()

    private static func dateText(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 {
            return "\(days) 天前"
        }
        return dayFormatter.string(from: d)
    }

    // MARK: - 显眼的入口

    /// 上传入口：**小一点，放在搜索框下面**。
    /// 原来是压在列表顶上的一整条大按钮，太占地方、也把搜索挤下去了。
    private var uploadButton: some View {
        Button {
            state.showMaterialPicker = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.plus").font(.system(size: 12, weight: .semibold))
                Text("上传文件").font(.system(size: Theme.Text.caption, weight: .semibold))
                Text("PDF · Word · PPT · 图片")
                    .font(.system(size: Theme.Text.caption))
                    .opacity(0.7)
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.accent.opacity(0.10))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.lg)
        .padding(.bottom, Theme.Space.md)
    }

    // MARK: - 搜索

    private var searchBar: some View {
        HStack(spacing: Theme.Space.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索标题和正文", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
            }
        }
        .font(.system(size: Theme.Text.body))
        .padding(.horizontal, Theme.Space.md + 1)
        .padding(.vertical, Theme.Space.md)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md)
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: Theme.Space.lg) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Theme.accent.opacity(0.3))
            VStack(spacing: Theme.Space.sm) {
                Text("知识库还是空的")
                    .font(.system(size: Theme.Text.title, weight: .semibold))
                Text("上传文件、或跟 AI 访谈官聊聊，\n你的经历会自动变成一页页 wiki。")
                    .font(.system(size: Theme.Text.callout))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }
            HStack(spacing: Theme.Space.md) {
                Button { state.showMaterialPicker = true } label: {
                    Label("上传文件", systemImage: "doc.badge.plus")
                }
                .buttonStyle(PrimaryButtonStyle())
                Button { showInterview = true } label: {
                    Label("聊聊", systemImage: "bubble.left.and.bubble.right")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.horizontal, 32)
            .padding(.top, Theme.Space.sm)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 其它

    private func importFromIma() async {
        guard state.imaConnected else { toast = "先去「设置」连接 ima"; return }
        let briefs = (try? store.existingPageBriefs()) ?? []
        guard let resp = await state.buildWikiDrafts(maxItems: 8, existingPages: briefs) else { return }
        do {
            let r = try store.apply(drafts: resp.pages)
            var msg = "新建 \(r.created) 页"
            if r.merged > 0 { msg += " · 合并 \(r.merged) 页" }
            if r.links > 0 { msg += " · 建链 \(r.links) 条" }
            toast = msg
        } catch {
            toast = "落库失败：\(error.localizedDescription)"
        }
    }

    /// 开发验收：直接打开某页 / 打开图谱或标签
    private func consumeDevHooks() {
        let args = ProcessInfo.processInfo.arguments
        if let t = state.devOpenPageTitle {
            state.devOpenPageTitle = nil
            if let p = try? store.page(named: t) { path = [p] }
        }
        if args.contains("-kbGraph") || args.contains("-kbTags") {
            let wantGraph = args.contains("-kbGraph")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if wantGraph { showGraph = true } else { showTags = true }
            }
        }
    }
}
