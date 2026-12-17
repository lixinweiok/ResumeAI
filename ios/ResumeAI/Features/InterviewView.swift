import SwiftUI
import SwiftData

struct InterviewView: View {
    /// 作为「首页」内嵌时：不显示关闭按钮，标题也换成首页的
    var embedded: Bool = false

    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    /// 访谈官要能直接改简历，所以得知道当前是哪个求职目标
    @Query(sort: \JobTarget.createdAt, order: .forward) private var targets: [JobTarget]
    @AppStorage("currentJobTargetId") private var currentTargetId = ""

    private var currentTarget: JobTarget? {
        targets.first { $0.id == currentTargetId } ?? targets.first
    }

    @State private var answer = ""
    /// 相册选择器（上传图片用）
    @State private var showAlbumPicker = false
    @State private var showConnect = false
    @State private var similar: [KnowledgeStore.SimilarCandidate] = []
    @State private var showSimilar = false
    /// 高风险操作（删页 / 合并页）等用户点确认
    @State private var pendingConfirm: ResumeAgentRunner.PendingConfirmation?
    @FocusState private var focused: Bool

    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            welcomeCard

                            ForEach(state.interviewHistory) { turn in
                                bubble(turn).id(turn.id)
                            }

                            if let q = state.currentQuestion, !q.done, !q.question.isEmpty {
                                questionCard(q).id("current")
                            }

                            if state.currentQuestion?.done == true {
                                doneCard
                            }

                            // 局部加载态 —— 只占对话区，不锁整个 App
                            if let status = state.interviewStatus {
                                thinkingBubble(status)
                            }

                            // 连不上后端等错误：就地显示，并给出口
                            if let err = state.interviewError {
                                errorCard(err)
                            }
                        }
                        .padding(16)
                    }
                    .background(Color(.systemGroupedBackground))
                    .onChange(of: state.interviewHistory.count) { _, _ in
                        withAnimation { proxy.scrollTo("current", anchor: .bottom) }
                    }
                    // 往下滑就把键盘收起来
                    .scrollDismissesKeyboard(.interactively)
                    // 点对话区空白处也收键盘
                    .contentShape(Rectangle())
                    .onTapGesture { focused = false }
                }

                inputBar
            }
            .navigationTitle("AI 访谈官")
            .navigationBarTitleDisplayMode(embedded ? .inline : .inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if state.currentQuestion == nil && !state.busy {
                        Button {
                            Task { await state.loadNextQuestion() }
                        } label: {
                            Label("继续", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
            .sheet(isPresented: $showSimilar) {
                SimilarTitleSheet(candidates: similar) {
                    showSimilar = false
                    similar = []
                }
            }
            .sheet(isPresented: $showConnect) {
                ConnectImaView()
            }
            // 删除 / 归纳按钮会真的删页面，而知识库**没有撤销栈** —— 必须让用户自己点
            .alert(pendingConfirm?.title ?? "", isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            )) {
                Button("取消", role: .cancel) { pendingConfirm = nil }
                Button("确认", role: .destructive) {
                    guard let p = pendingConfirm else { return }
                    pendingConfirm = nil
                    Task { await confirmPending(p) }
                }
            } message: {
                Text(pendingConfirm?.message ?? "")
            }
            // 注意：这里用 onAppear + 独立 Task，而不是 .task。
            // `.task` 绑在视图生命周期上，视图一重绘就会被取消，
            // 会让「答完一轮后取下一题」的请求半路断掉（报"已取消"）。
            .onAppear {
                Task {
                    // 用状态判断，而不是 history 是否为空（见 startInterviewIfNeeded 的说明）
                    await state.startInterviewIfNeeded()
                    // 开发验收：自动答一轮，验证「回答 → 生成 wiki 页面」
                    if ProcessInfo.processInfo.arguments.contains("-interviewTest"),
                       state.currentQuestion != nil {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        let args = ProcessInfo.processInfo.arguments
                        await submit(args.contains("-askTest") ? "帮我查一下，我那个会员体系重构的复购率是多少？"
                                     : (args.contains("-phoneTest") ? "我的电话是 173-1621-3454"
                                        : "2024年上半年我主导了结算页重构，把支付成功率从92%提升到96.5%，客诉量下降了四成。"))
                    }
                }
            }
        }
    }

    // MARK: - 局部加载 / 错误（不再是全屏遮罩）

    private func thinkingBubble(_ text: String) -> some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(Capsule())
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text("连不上后端")
                    .font(.system(size: 14, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 9) {
                Button {
                    Task { await state.loadNextQuestion() }
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PrimaryButtonStyle())

                Button {
                    state.initialTab = 3          // 切到「设置」
                } label: {
                    Label("去设置", systemImage: "gearshape")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    // MARK: - 欢迎 + 素材入口（都在对话框内）

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.accent)
                Text("我是你的 AI 访谈官")
                    .font(.system(size: 16, weight: .bold))
            }

            Text("我问你答，聊出来的内容会直接整理成知识库页面。**想聊多久聊多久**，不想聊了点右上角结束。")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            // 两条入口：上传文档 / 接入知识库
            HStack(spacing: 9) {
                entryButton("上传简历或文档", "doc.badge.plus") { state.showMaterialPicker = true }
                entryButton(state.imaConnected ? "从 ima 取素材" : "接入 ima 知识库",
                            "arrow.down.doc") {
                    if state.imaConnected { Task { await importFromIma() } }
                    else { showConnect = true }
                }
            }

            // 支持的格式写清楚
            VStack(alignment: .leading, spacing: 4) {
                Text("支持的文件格式")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("PDF · Word(.docx) · PPT(.pptx) · Excel(.xlsx) · 图片(jpg/png/heic，自动 OCR) · txt · md · csv · html")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("旧版 .doc / .ppt / .xls 请在 Office 或 WPS 里另存为新格式再上传")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)

            if state.imaConnected {
                Text("已连接 ima").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .cardShadow()
    }

    private func entryButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12))
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.accentSoft)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func importFromIma() async {
        let briefs = (try? store.existingPageBriefs()) ?? []
        guard let resp = await state.buildWikiDrafts(maxItems: 8, existingPages: briefs) else { return }
        do {
            let r = try store.apply(drafts: resp.pages)
            var msg = "已从 ima 新建 \(r.created) 页"
            if r.merged > 0 { msg += " · 合并 \(r.merged) 页" }
            state.toast = msg
        } catch {
            state.errorMessage = "落库失败：\(error.localizedDescription)"
        }
    }

    /// 回答一轮：记历史 → （可能改简历）→ 生成 wiki 页面 → 落库 → 下一题
    private func submit(_ text: String) async {
        // 先取问题（appendInterviewAnswer 会把它清掉）
        let question = state.currentQuestion?.question ?? ""
        state.appendInterviewAnswer(question: question, answer: text)

        let store = KnowledgeStore(context: context)

        // ── ① 先看这句是不是在**操作简历** ──
        // 只有本地粗筛命中才去调 /api/agent；模型返回 0 个动作就原样交回下面的正常流程，
        // 所以误判的代价只是多一次调用，不会把用户的话吞掉。
        if AppState.looksLikeAgentCommand(text) {
            let handled = await runAgentCommand(text, store: store)
            if handled { return }
        }

        let briefs = (try? store.existingPageBriefs()) ?? []

        // ── 用户如果是在**提问**，就走知识库检索回答，而不是硬把它当经历来抽 ──
        if AppState.looksLikeQuestion(text) {
            state.interviewStatus = "正在查知识库…"
            defer { state.interviewStatus = nil }
            let all = (try? store.allPages()) ?? []
            if let answer = await state.askKnowledge(text, pages: all) {
                state.appendAiMessage(answer)
            }
            await state.loadNextQuestion()
            return
        }

        state.interviewStatus = "正在把这段经历整理成页面…"
        defer { state.interviewStatus = nil }

        defer { Task { await state.loadNextQuestion() } }
        let resp = await state.buildDraftsFromAnswer(text, question: question, existingPages: briefs)

        if let resp, !resp.pages.isEmpty {
            do {
                let r = try store.apply(drafts: resp.pages)
                if !r.similar.isEmpty { similar = r.similar; showSimilar = true }
                var msg = "已建立 \(r.created) 页"
                if r.merged > 0 { msg = "已并入已有的 \(r.merged) 页" }
                state.toast = msg
            } catch {
                state.interviewError = "存进知识库时出错：\(error.localizedDescription)"
            }
        } else {
            // 整理不出页面是**正常情况**（比如只报了个电话/姓名），
            // 不能弹「出问题了」—— 把这段先攒起来，等会儿并进「个人信息」页。
            await state.absorbIntoProfilePage("（\(question.prefix(12))…）\(text)")
            if let draft = state.profilePageDraft() {
                _ = try? store.apply(drafts: [draft])
                state.clearProfileNotes()
            }
            state.toast = "已记下，并存入「个人信息」"
        }

        await state.loadNextQuestion()
    }

    /// 让访谈官把这句话解析成动作并执行。
    ///
    /// - Returns: 是否已经由命令链路处理。`true` 时不能再把用户原话当访谈素材落库；
    ///   `false` 只用于本地粗筛误命中，交回正常访谈流程。
    private func runAgentCommand(_ text: String, store: KnowledgeStore) async -> Bool {
        // ⚠️ **不能因为"没有求职目标"就提前退出**：
        // 查/改/删/归纳知识库都不需要求职目标，提前 return 会让这些能力全哑掉。
        // 缺目标时由执行器针对"简历侧"的动作单独提示。
        let target = currentTarget

        var summary = (target?.displayResume?.sections ?? []).flatMap { s in
            s.items.map {
                AgentResumeItem(section: s.name, title: $0.title,
                                period: $0.period, bullets: $0.bullets.map(\.text))
            }
        }
        if let p = target?.displayResume?.profile {
            let fields = [("姓名", p.name), ("一句话定位", p.headline), ("邮箱", p.email),
                          ("电话", p.phone), ("求职城市", p.city)]
                .filter { !$0.1.isEmpty }
                .map { "\($0.0)：\($0.1)" }
            if !fields.isEmpty {
                summary.insert(AgentResumeItem(section: ResumeModule.profile.rawValue,
                                               title: "个人信息",
                                               period: "",
                                               bullets: fields), at: 0)
            }
        }
        let pages = ((try? store.allPages()) ?? []).prefix(200).map {
            ExistingPageBrief(id: $0.id, title: $0.title, summary: $0.excerpt,
                              body: $0.body)
        }

        state.interviewStatus = "正在看你的简历…"
        defer { state.interviewStatus = nil }

        do {
            let resp = try await APIClient.shared.agent(
                utterance: text, resumeSummary: summary, pages: Array(pages))
            // 没解析出动作也要明确说“没有执行”，绝不能沿用模型的完成口吻。
            guard !resp.actions.isEmpty else {
                let detail = resp.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if AppState.looksLikeQuestion(text), !detail.isEmpty {
                    // 能力询问不是操作命令。直接展示访谈官对能力的真实说明，
                    // 不能把它回答成“只能查资料，不能修改”。
                    state.appendAiMessage(detail)
                } else {
                    state.appendAiMessage(
                        detail.isEmpty ? "没有执行任何更改。" : "没有执行任何更改。\n\(detail)")
                }
                return true
            }

            let runner = ResumeAgentRunner(store: store, state: state)
            let out = await runner.run(resp.actions, for: target)

            // 只展示执行器确认过的结果；模型自己的 reply 不能决定“完成/没完成”。
            state.appendAiMessage(out.statusMessage)
            if out.resumeChanged {
                // 撤销只服务于真正改动过的简历侧操作，不能被知识库动作污染。
                state.undoNotice = out.undoNote ?? "已更新简历"
            }
            if let need = out.pending {
                pendingConfirm = need          // 弹确认框，等用户自己点
            }
            if out.needsGenerate, let target {
                await generateInto(target, store: store)
            }
            return true
        } catch {
            // 已经识别成操作命令时，出错也不能把它降级成“访谈素材”后静默入库。
            state.interviewError = "改简历时出错了：\(error.localizedDescription)"
            return true
        }
    }

    /// 用户在确认框里点了「确认」之后才真正删页 / 归纳
    private func confirmPending(_ p: ResumeAgentRunner.PendingConfirmation) async {
        let store = KnowledgeStore(context: context)
        let runner = ResumeAgentRunner(store: store, state: state)
        state.interviewStatus = "正在处理…"
        defer { state.interviewStatus = nil }
        let out = await runner.confirm(p)
        let msg = out.notes.isEmpty ? "好了。" : out.notes.map { "· " + $0 }.joined(separator: "\n")
        state.appendAiMessage(msg)
        // 注意：**不要**去动 state.undoNotice。
        // 知识库的删/合并本来就不可撤销，撤销条上如果还挂着上一次改简历的撤销点，
        // 那是用户仍然需要的入口，不能因为这次操作把它清掉。
    }

    /// 访谈官说「重新生成」时走这里 —— 复用和「简历」页完全一样的生成 + 落库链路
    private func generateInto(_ target: JobTarget, store: KnowledgeStore) async {
        let all = (try? store.allPages()) ?? []
        guard !all.isEmpty else {
            state.appendAiMessage("知识库还是空的，没什么可生成的。先跟我聊几句，或者上传点材料。")
            return
        }
        let fp = AppState.fingerprint(of: all)
        guard let r = await state.generate(title: target.title, company: target.company,
                                           jd: target.jd, usingPages: all) else { return }
        do {
            try store.saveResume(r, for: target, fingerprint: fp)
            state.appendAiMessage("简历重新生成好了，去「简历」页看看。")
        } catch {
            state.interviewError = "生成好了，但存进求职目标时出错：\(error.localizedDescription)"
        }
    }

    private func bubble(_ turn: InterviewTurn) -> some View {
        HStack {
            if turn.role == .user { Spacer(minLength: 40) }
            Text(turn.text)
                .font(.system(size: 14))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(turn.role == .user ? Theme.accent : Color(.secondarySystemGroupedBackground))
                .foregroundStyle(turn.role == .user ? .white : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if turn.role == .ai { Spacer(minLength: 40) }
        }
    }

    private func questionCard(_ q: InterviewQuestion) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text(q.question)
                    .font(.system(size: 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if !q.why.isEmpty {
                    Label(q.why, systemImage: "lightbulb")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if !q.gap.isEmpty {
                    Text("正在补：\(q.gap)")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                }
            }
        }
    }

    private var doneCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("够啦", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.success)
                Text("现在有 \(state.atoms.count) 条经历。去「生成简历」页填上目标岗位，就能出简历了。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Button("去看看简历") {
                    dismiss()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    /// 输入区：美化过的输入框 + 上传按钮 + 发送按钮。
    ///
    /// 上传按钮在**发送按钮左边**（用户指定的位置），点开可选：
    ///   · 上传文件 → 走挂在根视图上的全局文件选择器
    ///   · 从相册选图片 → 相册里挑一张，落成临时文件后走**同一条**解析入库流程
    /// 两条最终都进 `MaterialImportModifier`，和以前「上传文件」完全一样。
    private var inputBar: some View {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSend = !text.isEmpty && !state.busy
        return VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("说说你最近做了什么…",
                          text: $answer, axis: .vertical)
                    .lineLimit(2...6)
                    .font(.system(size: 14.5))
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    // 聚焦时描一圈主色边 —— 一眼看出"在跟谁说话"
                    .overlay(
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .stroke(focused ? Theme.accent.opacity(0.5) : Color.clear,
                                    lineWidth: 1.2)
                    )
                    .animation(.easeInOut(duration: 0.15), value: focused)

                Menu {
                    Button { state.showMaterialPicker = true } label: {
                        Label("上传文件", systemImage: "doc.badge.plus")
                    }
                    Button { showAlbumPicker = true } label: {
                        Label("从相册选图片", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36)
                        .background(Theme.accent.opacity(0.12))
                        .clipShape(Circle())
                }
                .accessibilityLabel("添加素材")     // 图标按钮没有文字，读屏和 UI 测试都靠这个
                .disabled(state.busy)
                .opacity(state.busy ? 0.4 : 1)

                Button {
                    let outgoing = answer
                    answer = ""
                    focused = false
                    Task { await submit(outgoing) }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(canSend ? Theme.accent : Color.gray.opacity(0.35))
                        .clipShape(Circle())
                }
                .accessibilityLabel("发送")
                .disabled(!canSend)
                .animation(.easeInOut(duration: 0.15), value: canSend)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(.bar)
            .sheet(isPresented: $showAlbumPicker) {
                PhotoLibraryPicker { img in importPickedImage(img) }
                    .ignoresSafeArea()
            }
        }
    }

    /// 相册选的图 → 落成临时文件 → 交给全局导入流程
    /// （不走文件选择器，但后面**完全一样**：端侧解析 → 整理成页面 → 入库）
    private func importPickedImage(_ img: UIImage) {
        guard let data = img.jpegData(compressionQuality: 0.9) else {
            state.errorMessage = "这张图读不出来，换一张试试"
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("album-\(Int(Date().timeIntervalSince1970)).jpg")
        do {
            try data.write(to: url)
            state.pendingMaterialURLs = [url]
        } catch {
            state.errorMessage = "图片没存下来：\(error.localizedDescription)"
        }
    }
}
