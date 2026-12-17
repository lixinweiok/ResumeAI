import SwiftUI
import SwiftData

struct GenerateView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Query private var pages: [WikiPage]
    @Query(sort: \JobTarget.createdAt, order: .forward) private var targets: [JobTarget]

    /// 当前选中的求职目标。用 AppStorage 存，重开 App 还停在同一个目标上。
    @AppStorage("currentJobTargetId") private var currentTargetId = ""

    @State private var showPreview = false
    @State private var showShare = false
    @State private var pdfURL: URL?
    @State private var showAppendPicker = false
    /// 主页面显示的 A4 分页结果 —— 和预览页、导出用的是**同一份** PDF
    @State private var pdfOutput: PDFExporter.Output?
    @State private var showEditor = false
    /// 浏览页里点开某条要点 / 某条经历 / 顶部个人信息后的编辑表单
    @State private var editingItem: ResumeItem?
    @State private var editingBullet: BulletRef?
    @State private var showProfileEdit = false
    /// 正在「增加一条」到哪个板块（工作经历 / 项目经历）
    @State private var addingToSection: String?
    /// 正在「增加一条要点」到哪个板块
    @State private var addingBulletToSection: String?
    /// 头像选择。
    /// ⚠️ 用 `fileImporter` 而**不是** `PhotosPicker` —— 后者会引入
    /// `PhotosUI.framework` + `_PhotosUI_SwiftUI.framework` 两个链接依赖，
    /// 而 LiveContainer 是 dlopen 加载二进制的，多一个框架就多一个加载失败点
    /// （表现就是「无法安装」）。项目里本来就有这条选图链路（JD 截图在用）。
    /// 相册选择器（会先申请照片访问权限）
    @State private var showAlbumPicker = false
    /// 空白态：模型根据知识库推荐的岗位
    @State private var suggestions: [SuggestedTarget] = []
    @State private var suggesting = false

    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    /// 当前目标；选中的被删掉时自动回落到第一个
    private var currentTarget: JobTarget? {
        targets.first { $0.id == currentTargetId } ?? targets.first
    }

    /// 有已生成的简历时，按钮就说「重新生成」；检测到新数据时更明确
    private var primaryActionTitle: String {
        if state.resumeStale { return "检测到新数据，重新生成" }
        return state.resume == nil ? "生成我的简历" : "重新生成"
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 14) {
                    // 求职目标横条永远在最上面 —— 简历是「针对某个目标」的，
                    // 不先说清投什么，下面的内容就没意义。
                    JobTargetBar(
                        targets: targets,
                        selectedId: Binding(
                            get: { currentTarget?.id ?? "" },
                            set: { currentTargetId = $0 }
                        ),
                        onAdd: { t, c, j in addTarget(t, c, j) },
                        onEdit: { target, t, c, j in editTarget(target, t, c, j) },
                        onDelete: { deleteTarget($0) }
                    )
                    .padding(.top, 6)

                    content.padding(.horizontal, 16)
                }
            }
            // 只允许上下滚动：简历纸不该能被左右拖
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("简历")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if state.resume != nil {
                            Button { showEditor = true } label: {
                                Label("编辑简历", systemImage: "square.and.pencil")
                            }
                        }
                        Button { exportPDF() } label: {
                            Label("导出 PDF", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                        Button { Task { await state.saveResumeToIma() } } label: {
                            Label("保存到 ima（新建笔记）", systemImage: "note.text.badge.plus")
                        }
                        Button { showAppendPicker = true } label: {
                            Label("追加到已有笔记…", systemImage: "text.append")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .disabled(state.resume == nil)
                }
            }
            .sheet(isPresented: $showPreview) {
                if let r = state.resume { ResumePreviewSheet(resume: r) }
            }
            .sheet(isPresented: $showEditor) {
                if let t = currentTarget, let r = state.resume {
                    ResumeEditorView(target: t, resume: r) { loadCurrentResume() }
                }
            }
            // 浏览页里点开某条要点 → 编辑（出处就在点开的面板里）
            .sheet(item: $editingBullet) { ref in
                BulletEditSheet(text: ref.bullet.text) { newText in
                    guard let t = currentTarget else { return }
                    // 既改这一版简历，也回写它的引用页（改标题不回写）
                    state.editBullet(ref.bullet, of: ref.item, to: newText,
                                     in: t, store: store)
                    loadCurrentResume()
                }
            }
            // 浏览页里点开某条经历 → 编辑
            .sheet(item: $editingItem) { item in
                ItemEditSheet(item: item) { title, org, role, period in
                    mutateOverride("改好了「\(title)」") { o in
                        o.edit(itemKey: item.itemKey,
                               .init(title: title, org: org, role: role, period: period))
                    }
                }
            }
            // 浏览页里「增加一条」→ 空表单，保存后插到该板块顶部
            .sheet(isPresented: Binding(
                get: { addingToSection != nil },
                set: { if !$0 { addingToSection = nil } }
            )) {
                if let section = addingToSection {
                    AddItemSheet(section: section) { title, org, role, period in
                        addBlankItem(to: section, title: title, org: org,
                                     role: role, period: period)
                    }
                }
            }
            // 浏览页里「增加一条要点」→ 选条目 + 写要点
            .sheet(isPresented: Binding(
                get: { addingBulletToSection != nil },
                set: { if !$0 { addingBulletToSection = nil } }
            )) {
                if let section = addingBulletToSection, let r = state.resume {
                    let items = r.sections.first(where: { $0.name == section })?.items ?? []
                    AddBulletSheet(section: section, items: items) { item, text in
                        addBullet(to: item, text: text)
                    }
                }
            }
            // 浏览页里点开顶部「个人信息」→ 编辑（姓名/定位/联系方式/求职城市）
            .sheet(isPresented: $showProfileEdit) {
                if let r = state.resume {
                    ProfileEditSheet(profile: r.profile) { name, headline, email, phone, city in
                        mutateOverride("改好了个人信息") { o in
                            o.editProfile(.init(name: name, headline: headline,
                                                email: email, phone: phone, city: city))
                        }
                    }
                }
            }
            .sheet(isPresented: $showAppendPicker) { NotePickerView(mode: .appendTarget) }
            .sheet(isPresented: $showShare) {
                if let url = pdfURL { ShareSheet(items: [url]) }
            }
            // 相册选头像：UIImagePickerController 会自己弹「允许访问照片」
            .sheet(isPresented: $showAlbumPicker) {
                PhotoLibraryPicker { img in
                    _ = state.setAvatar(img)
                    loadCurrentResume()
                }
                .ignoresSafeArea()
            }
            .onAppear {
                syncSelection()
                migrateLegacyHiddenIfNeeded()
                Task { await loadSuggestions() }
            }
            .onChange(of: targets.count) { _, _ in
                syncSelection()
                if targets.isEmpty { Task { await loadSuggestions() } }
            }
            .onChange(of: currentTargetId) { _, _ in loadCurrentResume() }
            .onChange(of: pages.count) { _, _ in
                loadCurrentResume()
                Task { await loadSuggestions() }
            }
            // 开发验收：-generateNow 走**和点按钮完全一样**的路径生成一次
            .task {
                if ProcessInfo.processInfo.arguments.contains("-generateNow") {
                    await generateNow()
                    NSLog("GEN 完成：简历=%@ 模块数=%d",
                          state.resume == nil ? "nil" : "有",
                          state.resume?.sections.count ?? 0)
                }
            }
        }
    }

    // MARK: - 旧数据迁移

    /// 老版本把「删掉的条目」存在全局 UserDefaults 里。多目标上线后改成按目标存，
    /// 这里把旧数据**一次性**种进第一个求职目标 —— 不能让用户之前删掉的东西悄悄复活。
    private func migrateLegacyHiddenIfNeeded() {
        guard let legacy = AppState.takeLegacyHiddenSets() else { return }
        guard let first = targets.first else {
            // 还没有任何求职目标，没地方种 —— 先留着不丢（下次进来再试）
            UserDefaults.standard.set(Array(legacy.items), forKey: "hiddenResumeItems")
            UserDefaults.standard.set(Array(legacy.bullets), forKey: "hiddenResumeBullets")
            UserDefaults.standard.set(Array(legacy.modules), forKey: "hiddenResumeModules")
            return
        }
        var o = first.override
        o.hiddenItems.formUnion(legacy.items)
        o.hiddenBullets.formUnion(legacy.bullets)
        o.hiddenModules.formUnion(legacy.modules)
        first.override = o
        try? store.save()
        loadCurrentResume()
    }

    // MARK: - 空白态：让模型推荐岗位

    private func loadSuggestions() async {
        guard targets.isEmpty, !pages.isEmpty, suggestions.isEmpty, !suggesting else { return }
        suggesting = true
        defer { suggesting = false }
        do {
            suggestions = try await APIClient.shared.suggestTarget(pages: knowledgeBriefs())
        } catch {
            // 推荐失败**不是错误路径** —— 用户照样能自己添加目标，静默降级即可
            suggestions = []
        }
    }

    private func knowledgeBriefs() -> [ExistingPageBrief] {
        pages.prefix(200).map {
            ExistingPageBrief(id: $0.id, title: $0.title, summary: $0.excerpt)
        }
    }

    /// 采纳建议：建好目标 → 直接用**这个**目标生成（不依赖 @Query 的异步刷新）
    private func useSuggestion(_ s: SuggestedTarget) {
        do {
            let t = try store.createTarget(title: s.title, company: s.company, jd: "")
            currentTargetId = t.id
            suggestions = []
            try? store.updateTarget(t, title: t.title, company: t.company,
                                    jd: "目标岗位：\(s.title)\n\(s.reason)")
            Task { await generateNow(for: t) }
        } catch {
            state.errorMessage = "创建求职目标失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 目标切换与缓存

    /// 选中项兜底：目标列表变了（新增/删除）之后保证 currentTargetId 指向存在的那个
    private func syncSelection() {
        if !targets.contains(where: { $0.id == currentTargetId }) {
            currentTargetId = targets.first?.id ?? ""
        }
        loadCurrentResume()
    }

    /// 把当前目标**缓存好的**简历读进内存 —— 零网络、零等待。
    /// 知识库变了的话，用该目标自己的指纹判断要不要提示重新生成。
    private func loadCurrentResume() {
        guard let t = currentTarget else {
            state.resume = nil
            pdfOutput = nil
            return
        }
        // ⚠️ 必须用 displayResume（原始结果 + 用户改动），
        // 直接用 resume 会让用户删掉的东西"复活"
        state.resume = t.displayResume
        state.refreshResumeStaleness(pages, storedFingerprint: t.resumeFingerprint)
        rebuildPDF()
    }

    /// 重排 A4 分页。**纯本地计算，不联网、不调模型** ——
    /// 所以换样式、切目标都能瞬间出结果。
    private func rebuildPDF() {
        guard let r = state.resume else { pdfOutput = nil; return }
        pdfOutput = PDFExporter.makePDF(resume: r, style: ResumeStyle.saved,
                                         avatar: state.avatar)
    }

    // MARK: - 浏览页上的逐条改动

    /// 查一条经历对应的**来源文件名** —— 点开某条要点时要展示「这条是哪份材料里的」。
    /// `ResumeItem.atomId` 就是知识库页面的 id（`PageToAtom` 就是这么生成的），
    /// 页面的 `sourceRefs` 里记着原始素材文件名。
    private func sourceFiles(for item: ResumeItem) -> [String] {
        guard let p = pages.first(where: { $0.id == item.atomId }) else { return [] }
        // 去重后排序，避免同一份材料被记了多次
        return Array(Set(p.sourceRefs.map(\.title).filter { !$0.isEmpty })).sorted()
    }

    /// 浏览页里所有改动的唯一出口（带撤销点 + 落库 + 重排）
    private func mutateOverride(_ note: String, _ change: (inout ResumeOverride) -> Void) {
        guard let t = currentTarget else { return }
        state.applyOverrideChange(to: t, store: store, note: note, change)
        loadCurrentResume()
    }

    private func deleteItem(_ item: ResumeItem) {
        mutateOverride("已删除「\(item.title)」") { $0.hide(itemKey: item.itemKey) }
    }

    private func deleteBullet(item: ResumeItem, bullet: Bullet) {
        mutateOverride("已删除「\(item.title)」里的一条要点") {
            $0.hide(bulletKey: item.bulletKey(bullet))
        }
    }

    /// 顶部「个人信息」的来源文件：姓名/联系方式是从哪份材料里来的。
    /// 先看简历里「个人信息」那条经历指向的页面；没有就退回所有「人物」类页面。
    private func headerSourceFiles() -> [String] {
        var files: Set<String> = []
        if let item = state.resume?
            .sections.first(where: { $0.name == ResumeModule.profile.rawValue })?.items.first,
           let p = pages.first(where: { $0.id == item.atomId }) {
            files.formUnion(p.sourceRefs.map(\.title))
        }
        if files.isEmpty {
            for p in pages where p.type == .person {
                files.formUnion(p.sourceRefs.map(\.title))
            }
        }
        return files.filter { !$0.isEmpty }.sorted()
    }

    private func deleteHeader() {
        mutateOverride("已删除个人信息") { $0.headerHidden = true }
    }

    /// 给某条经历追加一条要点（无知识库出处，judgeScore 记 0）
    private func addBullet(to item: ResumeItem, text: String) {
        let b = Bullet(text: text, citations: [], sourceTitles: nil, judgeScore: 0)
        mutateOverride("给「\(item.title)」加了一条要点") {
            $0.addBullet(b, toItem: item.itemKey)
        }
    }

    /// 在某个板块顶部新增一条**手工经历**（atomId 是本地造的，对应不到知识库页面，
    /// 所以没有"来源文件"，这是预期行为）。
    private func addBlankItem(to section: String, title: String, org: String,
                              role: String, period: String) {
        let item = ResumeItem(atomId: "manual-\(UUID().uuidString)",
                              title: title,
                              org: org.isEmpty ? nil : org,
                              role: role.isEmpty ? nil : role,
                              period: period,
                              bullets: [],
                              importance: nil,
                              relevance: nil)
        mutateOverride("新增了「\(title)」") { $0.add(item, toSection: section) }
    }


    private func addTarget(_ title: String, _ company: String, _ jd: String) {
        do {
            let t = try store.createTarget(title: title, company: company, jd: jd)
            currentTargetId = t.id
        } catch {
            state.errorMessage = "添加求职目标失败：\(error.localizedDescription)"
        }
    }

    private func editTarget(_ target: JobTarget, _ title: String, _ company: String, _ jd: String) {
        do {
            try store.updateTarget(target, title: title, company: company, jd: jd)
            // 目标内容变了 → 之前那份简历已经不是针对它的了，提示重新生成
            if target.resume != nil {
                state.resumeStale = true
            }
        } catch {
            state.errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func deleteTarget(_ target: JobTarget) {
        do {
            try store.deleteTarget(target)
            if currentTargetId == target.id { currentTargetId = "" }
            syncSelection()
        } catch {
            state.errorMessage = "删除失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 正文

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 14) {
            if targets.isEmpty {
                suggestCard
            } else if let r = state.resume {
                if let notice = state.undoNotice {
                    undoBar(notice)
                }
                existingResumeCard(r)

                // 浏览页用**可交互**版式 —— 点一条经历能删、点一条要点能看**出处**并编辑/删除。
                // PDF 那一套留给预览页和导出：PDF 是画出来的图片，点不动，
                // 之前把这里换成 PDF 就把这套交互整个弄没了。
                // 两边内容与样式参数完全一致，所以这里改完预览里的 PDF 立刻同步。
                ResumeBrowseView(
                    resume: r,
                    // 主页面**样式固定**（用户要求）：个人信息在左、头像在右，正文单栏。
                    // 只有「预览简历」里挑的样式会影响导出与预览，主页面不跟着变。
                    style: .classic,
                    sourceFiles: { sourceFiles(for: $0) },
                    onEditItem: { editingItem = $0 },
                    onDeleteItem: { deleteItem($0) },
                    onAddItem: { addingToSection = $0 },
                    onAddBullet: { addingBulletToSection = $0 },
                    onEditBullet: { item, b in editingBullet = BulletRef(item: item, bullet: b) },
                    onDeleteBullet: { item, b in deleteBullet(item: item, bullet: b) },
                    // 六个固定模块缺哪个都在简历末尾提示去补充（只是提示，不进 PDF）
                    requiredModules: ResumeModule.allCases.map(\.rawValue),
                    onSupplement: { _ in state.requestedTab = 0 },
                    // 顶部「个人信息」也能点开：看来源、编辑、删除
                    headerSourceFiles: { headerSourceFiles() },
                    onEditProfile: { showProfileEdit = true },
                    onDeleteHeader: { deleteHeader() },
                    fixedMainLayout: true,
                    avatar: state.avatar,
                    onPickAvatar: { showAlbumPicker = true },
                    onRemoveAvatar: {
                        state.removeAvatar()
                        loadCurrentResume()
                    }
                )

                if let out = pdfOutput { pageSummary(out) }
                ATSCard(resume: r)
            } else {
                notGeneratedYet
            }
        }
    }

    /// 撤销条：用户选了「访谈官不确认直接改」，撤销是唯一的兜底，得随手可点
    private func undoBar(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(Theme.accent)
            Text(notice).font(.system(size: 12.5)).lineLimit(2)
            Spacer(minLength: 4)
            Button("撤销") { undoLast() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
        }
        .padding(12)
        .background(Theme.accent.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func undoLast() {
        guard let last = state.popUndo(),
              let t = targets.first(where: { $0.id == last.targetId }) else {
            state.undoNotice = nil
            return
        }
        t.override = last.snapshot
        try? store.save()
        state.undoNotice = nil
        if t.id == currentTarget?.id { loadCurrentResume() }
    }

    /// 空白态：没有求职目标时，让模型看一眼知识库推荐几个值得投的岗位。
    /// **先建议、用户点了才生成** —— 不自动花模型调用，也不替用户定方向。
    @ViewBuilder
    private var suggestCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label(pages.isEmpty ? "先攒点经历" : "我看了你的知识库，建议投这些岗位",
                      systemImage: pages.isEmpty
                        ? "exclamationmark.triangle.fill" : "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pages.isEmpty ? Theme.warn : Theme.accent)

                if pages.isEmpty {
                    Text("知识库还是空的。回到「AI 访谈官」聊几分钟，或者上传文件，就能长出第一批经历。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if suggesting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在看你的经历…").font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                } else if suggestions.isEmpty {
                    Text("暂时看不出特别集中的方向。点上面的「＋ 添加目标」自己填一个也行。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("简历是「针对某个岗位」写的。选一个方向，我照它去知识库里挑最贴的经历。")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(suggestions) { s in
                        suggestionRow(s)
                    }
                }
            }
        }
        .cardShadow()
    }

    private func suggestionRow(_ s: SuggestedTarget) -> some View {
        Button { useSuggestion(s) } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(s.title).font(.system(size: 14, weight: .semibold))
                        if !s.company.isEmpty {
                            Text(s.company).font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !s.reason.isEmpty {
                        Text(s.reason)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 4)
                Text("用它生成")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 2)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.accent.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(state.busy)
    }

    /// 「共 2 页 · A4」+ 被略过的条数 —— 让用户知道这版长度是收敛的
    private func pageSummary(_ out: PDFExporter.Output) -> some View {
        let cut = out.dropped.filter { $0.kind == .bullet }.count
        return HStack(spacing: 8) {
            Image(systemName: out.pageCount > 1 ? "doc.on.doc" : "doc")
                .font(.system(size: 12))
                .foregroundStyle(Theme.accent)
            Text("共 \(out.pageCount) 页 · A4 · 可直接打印")
                .font(.system(size: 12, weight: .medium))
            Spacer()
            if cut > 0 {
                Text("略过 \(cut) 条")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warn)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
    }


    /// 还没生成过：只留一句话 + 生成按钮
    private var notGeneratedYet: some View {
        VStack(spacing: 16) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Label(pages.isEmpty ? "先攒点经历" : "这个目标还没有简历",
                          systemImage: pages.isEmpty
                            ? "exclamationmark.triangle.fill" : "doc.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(pages.isEmpty ? Theme.warn : Theme.accent)

                    Text(pages.isEmpty
                         ? "知识库还是空的。回到「AI 访谈官」聊几分钟，或者上传文件，就能长出第一批经历。"
                         : "知识库里已经有 \(pages.count) 个页面了。为「\(currentTarget?.displayName ?? "")」生成一版看看，之后随时能改、能重新生成。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        Task { await generateNow() }
                    } label: {
                        Label("生成我的简历", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PrimaryButtonStyle(enabled: !pages.isEmpty && !state.busy))
                    .disabled(pages.isEmpty || state.busy)
                }
            }
            .cardShadow()
        }
    }

    /// 生成 + 把结果**存进目标**（连同当时的知识库指纹）。
    /// - Parameter explicit: 刚建出来的目标可以直接传进来，
    ///   不必等 `@Query` 异步刷新（否则会生成到上一个目标上去）。
    private func generateNow(for explicit: JobTarget? = nil) async {
        guard let target = explicit ?? currentTarget else {
            state.errorMessage = "先添加一个求职目标"
            return
        }
        let fp = AppState.fingerprint(of: pages)
        guard let r = await state.generate(title: target.title,
                                           company: target.company,
                                           jd: target.jd,
                                           usingPages: pages) else { return }
        do {
            try store.saveResume(r, for: target, fingerprint: fp)
        } catch {
            state.errorMessage = "简历已生成，但存进这个求职目标时出错：\(error.localizedDescription)"
        }
        rebuildPDF()
    }


    // MARK: - 已生成的简历（进页面就看得到）

    /// 只渲染**顶部状态卡**（简历正文和 ATS 由外层 content 统一渲染）。
    /// ⚠️ 之前这里也渲染了一份，导致简历和 ATS 各出现两遍。
    @ViewBuilder
    private func existingResumeCard(_ r: Resume) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.fill").foregroundStyle(Theme.accent)
                    Text(r.profile.name.isEmpty ? "我的简历" : r.profile.name)
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(r.bulletCount) 条要点")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }

                if !r.sections.isEmpty {
                    Text("针对：\(currentTarget?.displayName ?? r.targetTitle)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                if state.resumeStale {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                            .font(.system(size: 12))
                        Text("「\(currentTarget?.displayName ?? "这个目标")」的素材有更新，重新生成会更准确")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Theme.warn)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warn.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                Button {
                    Task { await generateNow() }
                } label: {
                    Label(primaryActionTitle,
                          systemImage: state.resumeStale ? "arrow.clockwise" : "wand.and.stars")
                }
                .buttonStyle(PrimaryButtonStyle(enabled: !state.busy))
                .disabled(state.busy)

                Button {
                    showPreview = true
                } label: {
                    Label("预览简历", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .cardShadow()
    }

    private func exportPDF() {
        guard let r = state.resume else { return }
        let out = PDFExporter.makePDF(resume: r, style: ResumeStyle.saved,
                                      avatar: state.avatar)
        let name = "\(r.profile.name.isEmpty ? "resume" : r.profile.name)-\(r.targetTitle).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try out.data.write(to: url)
            pdfURL = url
            showShare = true
        } catch {
            state.errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 小组件

    private func labeled(_ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField(hint, text: text)
                .font(.system(size: 14))
                .padding(11)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

