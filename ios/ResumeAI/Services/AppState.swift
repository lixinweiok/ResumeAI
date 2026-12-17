import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {

    // MARK: - 连接
    @Published var imaConnected = false
    /// 连上了但没列出知识库时的提示（不阻断连接）
    @Published var kbWarning: String?
    @Published var knowledgeBases: [ImaKnowledgeBase] = []
    @Published var selectedKB: ImaKnowledgeBase?
    @Published var imaClientId = ""
    @Published var imaApiKey = ""
    /// 模拟器直连本机；真机走 Mac 的局域网地址（可在「设置」里改）
    static var defaultBackendURL: String {
        #if targetEnvironment(simulator)
        return "http://127.0.0.1:8756"
        #else
        // 用 .local 主机名而不是 IP —— 局域网 IP 会随路由器重新分配而变，
        // 写死 IP 的话换个网络环境就整个连不上了。
        return "http://localhost:8756"
        #endif
    }

    @Published var backendURL = AppState.defaultBackendURL
    @Published var backendMock = false
    /// 后端是否可达（nil = 还没测过）。用于在需要联网的地方就地提示。
    @Published var backendReachable: Bool?

    // MARK: - 素材与经历
    @Published var atoms: [ExperienceAtom] = []
    @Published var importedCount = 0
    @Published var syncLog: [String] = []
    /// 写回 ima 后的结果（笔记 ID 或错误）
    @Published var writeBackInfo: String?
    /// 上一次「上传文件」的逐文件结果 —— 让用户看到**每个**文件到底怎么了
    @Published var lastImportResults: [ImportItemResult] = []
    /// 最近一次「单批整理」失败的原因 —— 分批导入时由调用方汇总展示，
    /// 不用 `errorMessage` 是为了避免每一批失败都弹一次全局 alert。
    @Published var lastBatchError: String?
    /// 全局「选文件」开关 —— 任何页面置 true 即可，真正的 picker 挂在根视图上
    @Published var showMaterialPicker = false
    /// 不走系统文件选择器、而是**外部已经拿到**的文件（例如相册里选的图先落成临时文件）。
    /// 交给挂在根视图上的 `MaterialImportModifier` 走**完全同一条**解析 → 入库流程。
    @Published var pendingMaterialURLs: [URL]?
    /// 「请切到第 N 个 tab」。
    ///
    /// ⚠️ 不要用 `initialTab` 来切页 —— 它是启动时的初值，可能**本来就等于目标值**，
    /// 那样赋值不会产生变化，`onChange` 不触发，按钮点了像没反应（「去补充」就是这么坏的）。
    /// 这里用 Optional，用完立刻置 nil，保证每次都算一次变化。
    @Published var requestedTab: Int?
    /// 知识库相比「上次生成简历时」有没有变化 —— 变了就提示重新生成
    @Published var resumeStale = false
    /// 「已删除「XXX」· 撤销」这条提示条的内容。
    /// 用户选择了「访谈官不确认直接改」，撤销是唯一的兜底，所以要显眼。
    @Published var undoNotice: String?

    /// 头像（用户级，一张脸走天下）。启动时从 Documents 读回。
    @Published var avatar: UIImage?

    func loadAvatar() {
        avatar = AvatarStore.load()
    }

    /// 设置头像并落盘。失败时给用户明确提示，不静默。
    func setAvatar(_ image: UIImage) -> Bool {
        do {
            try AvatarStore.save(image)
            avatar = AvatarStore.load()
            return true
        } catch {
            errorMessage = "头像没存上：\(error.localizedDescription)"
            return false
        }
    }

    func removeAvatar() {
        AvatarStore.delete()
        avatar = nil
    }

    /// 撤销栈：**每一步改动之前**把该求职目标的覆盖层压进来。
    /// 只存在内存里（最多 20 步）—— 撤销是「手滑了马上救回来」，
    /// 不是版本历史，没必要落盘。
    private var undoStack: [(targetId: String, snapshot: ResumeOverride)] = []

    /// 撤销栈深度 —— 给测试用：验证"这句话没改动简历就不该留下撤销点"
    var undoStackDepth: Int { undoStack.count }

    /// 记录一次改动的旧状态。**必须在真正改动之前调用。**
    func pushUndo(targetId: String, snapshot: ResumeOverride) {
        undoStack.append((targetId, snapshot))
        if undoStack.count > 20 { undoStack.removeFirst() }
    }

    /// 弹出最近一次改动 —— 由视图负责写回并重排。
    func popUndo() -> (targetId: String, snapshot: ResumeOverride)? {
        undoStack.popLast()
    }

    /// 改一条**要点**：既写当前这一版简历（覆盖层），也**同步回它引用的知识库页面**。
    ///
    /// 为什么只有要点走这里：用户明确要求「改标题不用回写，改要点写到引用页」。
    /// 回写失败**不影响**这次编辑 —— 同步是附加动作，不能因为知识库那边出问题
    /// 就把用户刚改的内容丢掉。
    func editBullet(_ bullet: Bullet, of item: ResumeItem, to newText: String,
                    in target: JobTarget, store: KnowledgeStore) {
        applyOverrideChange(to: target, store: store, note: "改了一条要点") { o in
            o.edit(bulletKey: item.bulletKey(bullet), to: newText)
        }

        // 引用页：优先用这条要点自己引用的页面，退回它所属经历的来源页
        let pageId = bullet.citations.first { (try? store.page(id: $0)) != nil } ?? item.atomId
        _ = try? store.syncBulletEdit(pageId: pageId, oldText: bullet.text, newText: newText)
    }

    /// **所有简历改动的唯一出口**：压撤销点 → 改覆盖层 → 落库 → 给提示。
    ///
    /// 顺序不能反 —— 先压后改，撤销才能回到改动**之前**的样子。
    /// 之所以收成一个方法：浏览页、编辑器、访谈官三条路径都要改简历，
    /// 各写一份迟早会漏掉撤销点或者漏掉 save。
    func applyOverrideChange(to target: JobTarget,
                             store: KnowledgeStore,
                             note: String,
                             _ change: (inout ResumeOverride) -> Void) {
        pushUndo(targetId: target.id, snapshot: target.override)
        var o = target.override
        change(&o)
        target.override = o
        try? store.save()
        undoNotice = note
    }

    func clearUndo() {
        undoStack.removeAll()
        undoNotice = nil
    }

    /// 老版本把「删掉的条目/要点/模块」存在 UserDefaults 里（**全局**，不分求职目标）。
    /// 多目标上线后那套做法会互相污染，已改成每个 JobTarget 自带覆盖层。
    /// 这个函数把旧数据读出来供一次性迁移，读完就删键 ——
    /// 不能让用户在旧版本里删掉的东西，升级之后悄悄复活。
    static func takeLegacyHiddenSets() -> (items: Set<String>, bullets: Set<String>,
                                           modules: Set<String>)? {
        let d = UserDefaults.standard
        let items = Set(d.stringArray(forKey: "hiddenResumeItems") ?? [])
        let bullets = Set(d.stringArray(forKey: "hiddenResumeBullets") ?? [])
        let modules = Set(d.stringArray(forKey: "hiddenResumeModules") ?? [])
        guard !(items.isEmpty && bullets.isEmpty && modules.isEmpty) else { return nil }
        d.removeObject(forKey: "hiddenResumeItems")
        d.removeObject(forKey: "hiddenResumeBullets")
        d.removeObject(forKey: "hiddenResumeModules")
        return (items, bullets, modules)
    }
    /// 上传整理进度 —— **局部状态**，不占全局遮罩，不锁 App
    @Published var importStatus: String?
    /// 访谈是否已经结束（素材够了）
    @Published var interviewEnded = false
    /// 是否正在请求下一题（防止切 tab 时并发重复请求）
    private var interviewLoading = false
    /// 访谈里没整理成页面的回答，先攒着，最后并进「个人信息」页
    @Published var pendingProfileNotes: [String] = []
    /// 访谈官正在忙什么 —— **局部加载态**，不设 `busy`，所以不会锁住整个 App。
    /// 非 nil 时在对话区显示一条气泡。
    @Published var interviewStatus: String?
    /// 访谈加载失败的本地提示（就地显示在对话里，不用全局弹窗）
    @Published var interviewError: String?
    /// 开发验收：请求下一题的次数（用来验证切 tab 不会重复请求）
    @Published var interviewLoadCount = 0
    /// 允许把本机解析不了的文件发给后端（关掉则文件绝不出手机）
    @Published var allowServerParsing = true

    // MARK: - 访谈
    @Published var interviewHistory: [InterviewTurn] = []
    @Published var currentQuestion: InterviewQuestion?
    @Published var askedCount = 0

    // MARK: - 目标与结果
    @Published var jd = ""
    @Published var targetTitle = ""
    @Published var targetCompany = ""
    @Published var profile = PersonProfile()
    @Published var resume: Resume?

    // MARK: - 通用 UI 状态
    @Published var busy = false
    @Published var busyText = ""
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published var initialTab = 0
    @Published var autoOpenConnect = false
    /// 开发验收：启动时灌入示例知识库
    @Published var devSeedKnowledge = false
    /// 开发验收：启动后直接打开某一页
    @Published var devOpenPageTitle: String?

    // MARK: - 启动

    func bootstrap() async {
        loadAvatar()
        if let v = Keychain.get(Keychain.Key.backendURL) { backendURL = v }
        await APIClient.shared.setBaseURL(backendURL)

        imaClientId = Keychain.get(Keychain.Key.imaClientId) ?? ""
        imaApiKey = Keychain.get(Keychain.Key.imaApiKey) ?? ""
        if !imaClientId.isEmpty && !imaApiKey.isEmpty {
            await ImaClient.shared.configure(clientId: imaClientId, apiKey: imaApiKey)
        }
        if let id = Keychain.get(Keychain.Key.imaKnowledgeBaseId),
           let name = Keychain.get(Keychain.Key.imaKnowledgeBaseName) {
            selectedKB = ImaKnowledgeBase(id: id, name: name)
        }
        await refreshHealth()

        // 开发用：命令行带 -seedAtoms / -seedFull 时注入样例并跑通链路，便于验收与截图
        let args = ProcessInfo.processInfo.arguments
        autoOpenConnect = args.contains("-openConnect")
        // 开发验收：强制把云端那侧渲染成「已连接」，用来核对布局（不需要真连 ima）
        if args.contains("-fakeIma") {
            imaConnected = true
            knowledgeBases = [ImaKnowledgeBase(id: "kb_demo", name: "我的资料库")]
            selectedKB = knowledgeBases.first
        }
        devSeedKnowledge = args.contains("-kbSeed")
        if let i = args.firstIndex(of: "-kbOpen"), i + 1 < args.count {
            devOpenPageTitle = args[i + 1]
        }
        if args.contains("-ocrTest") { runOCRTest() }
        // 开发验收：-tab N 直接切到第 N 个 tab
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let n = Int(args[i + 1]) {
            initialTab = n
        }
        if args.contains("-seedFull") {
            initialTab = 2
            await runDemoSeed(generateToo: true)
        } else if args.contains("-seedAtoms") {
            await runDemoSeed(generateToo: false)
        }
    }

    /// 开发验收：画一张中文图 → 走本地 OCR → 打日志
    private func runOCRTest() {
        let size = CGSize(width: 820, height: 300)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 2
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 27),
                .foregroundColor: UIColor.black,
            ]
            let t = """
            2024年度述职报告
            会员复购率由18%提升至27%
            首单转化率从9.2%提升到14.6%
            第1步：复制提示词
            """
            t.draw(in: CGRect(x: 24, y: 24, width: 772, height: 252), withAttributes: attrs)
        }
        guard let png = img.pngData() else {
            NSLog("OCR_TEST_FAIL=无法生成测试图")
            return
        }
        do {
            let out = try LocalDocumentParser.extract(filename: "scan.png", data: png)
            let joined = out.text.replacingOccurrences(of: "\n", with: " / ")
            NSLog("OCR_TEST_OK method=%@ chars=%d text=%@",
                  out.method.rawValue, out.text.count, joined)
        } catch {
            NSLog("OCR_TEST_FAIL=%@", error.localizedDescription)
        }
    }

    /// 仅用于开发验收：走真实后端接口注入样例素材
    private func runDemoSeed(generateToo: Bool) async {
        let demo = """
        2023年4月到2024年11月，我主导了会员增长体系的重构。会员复购率由18%提升至27%，会员规模突破120万。
        2023年上半年我重做了新用户首单路径，砍掉3个冗余步骤，首单转化率从9.2%提到14.6%，用Excel做了漏斗分析。
        2021年到2022年我在某内容社区负责推荐策略的迭代评估，做过多次A/B测试，用SQL拉数。
        """
        targetTitle = "增长产品经理"
        targetCompany = "字节跳动"
        jd = "负责会员增长与留存，要求熟悉 SQL、A/B 测试，能独立做漏斗分析"
        profile = PersonProfile(name: "张三", headline: "5 年增长产品经验",
                                email: "zhangsan@example.com", phone: "138****8888", city: "上海")
        await syncFromImaDemo(text: demo)

        if generateToo {
            // 开发钩子：不经过 JobTarget，直接用当前这几个字段生成一版
            await generate(title: targetTitle, company: targetCompany, jd: jd)
        }
        if ProcessInfo.processInfo.arguments.contains("-pdfDump"), let r = resume {
            dumpPDFForDev(r)
        }
    }

    /// 开发用：把导出的 PDF 落到 App 沙盒 Documents，便于自动化验收
    private func dumpPDFForDev(_ r: Resume) {
        let out = PDFExporter.makePDF(resume: r, style: ResumeStyle.saved,
                                      avatar: avatar)
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("resume.pdf")
        try? out.data.write(to: url)
        // 页数与被丢弃的条数一起打出来 —— 自动验收直接读这两行即可
        NSLog("PDF_DUMP_PATH=%@ bytes=%d pages=%d dropped=%d",
              url.path, out.data.count, out.pageCount, out.dropped.count)
    }

    /// 开发用：不经 ima，直接把一段文本当作素材送去抽取
    func syncFromImaDemo(text: String) async {
        busy = true; busyText = "正在抽取经历…"; errorMessage = nil
        defer { busy = false }
        do {
            let got = try await APIClient.shared.extract(docs: [
                SourceDoc(sourceId: "demo_1", externalId: "media_demo",
                          title: "述职报告2024", text: text, mediaType: 1)
            ])
            merge(atoms: got)
            toast = "抽出 \(got.count) 条经历"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 「简历是不是过期了」

    /// 知识库指纹：页面 ID + 最后修改时间。
    /// 只要导入/编辑/删除过页面，指纹就变 —— 用来判断「要不要提示重新生成」。
    static func fingerprint(of pages: [WikiPage]) -> String {
        pages
            .map { "\($0.id)@\(Int($0.updatedAt.timeIntervalSince1970))" }
            .sorted()
            .joined(separator: "|")
    }

    /// 当前知识库和「生成这份简历时」比，是否已经有变化。
    ///
    /// - Parameter storedFingerprint: **该求职目标自己的**指纹。
    ///   多目标场景下每个目标各有一份简历，各记各的指纹才不会互相误报。
    ///   传 nil 或空串一律当成「还没记过」→ 不提示，避免刚生成完就冒「有新内容」。
    ///
    /// 注：以前这里还有一个全局指纹兜底（存在 UserDefaults 里）。
    /// 改成每个 JobTarget 自带指纹之后它就是死代码了，已删除 ——
    /// 两份指纹并存只会让「到底该信哪个」变成新的 bug 来源。
    func refreshResumeStaleness(_ pages: [WikiPage], storedFingerprint: String?) {
        // ⚠️ pages 还没加载完时不要判断 —— @Query 在 onAppear 那一刻可能还是空的，
        // 拿空指纹去比会永远判定「有新数据」，刚生成完就冒提示。
        guard !pages.isEmpty else { return }
        guard resume != nil else { resumeStale = false; return }
        let fp = Self.fingerprint(of: pages)
        let last = (storedFingerprint?.isEmpty == false) ? storedFingerprint : nil
        resumeStale = (last != nil) && (last != fp)
    }

    /// 这句话是不是在**让访谈官动手**（改简历 / 动知识库）？
    ///
    /// 只有"动作词"，或"查询词 + 数据对象"才算命令；
    /// 单独出现"简历/知识库"更可能是在回答问题，不能拦走正常访谈。
    static func looksLikeAgentCommand(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }

        let actionVerbs = [
            "删", "清空", "清理", "清除", "移除", "去掉", "脱敏",
            "新增", "增加", "添加", "加入", "加进", "加到", "放进",
            "改成", "改为", "换成", "修改", "编辑", "更新", "重写",
            "润色", "优化", "重新生成", "生成一份", "归纳", "合并",
            "汇总", "整理成", "总结成", "并成一页", "合成一页",
        ]
        if actionVerbs.contains(where: { t.contains($0) }) { return true }

        let objects = ["简历", "知识库", "页面", "条目", "要点", "经历", "个人信息", "文件"]
        let operationIntents = [
            "操作", "增删改查", "处理", "管理", "维护", "替换", "隐藏",
            "改写", "改写一下", "改一下", "整理", "归纳", "合并",
        ]
        if objects.contains(where: { t.contains($0) })
            && operationIntents.contains(where: { t.contains($0) }) { return true }

        let readVerbs = ["列出", "列一下", "查看", "看一下", "查一下", "找一下", "读取", "打开"]
        return readVerbs.contains { t.contains($0) } && objects.contains { t.contains($0) }
    }

    /// 用户这句是在**提问**还是在**回答访谈问题**？
    /// 简单启发式就够了 —— 命中疑问词/动词就当成提问，走知识库检索。
    static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.hasSuffix("?") || t.hasSuffix("？") { return true }
        let markers = ["帮我", "找一下", "查一下", "看一看", "看一下", "多少", "是什么",
                       "有哪些", "哪些", "哪里", "怎么", "能不能", "可以吗", "有没有",
                       "总结", "汇总", "润色", "改写", "整理", "列出", "记得"]
        return markers.contains { t.contains($0) }
    }

    /// 从知识库里挑出和问题最相关的几页。
    ///
    /// 中文没法按空格切词，这里用**二元字组**（每两个字一个片段）算重叠度 ——
    /// 简单、无需分词库，对这种规模的语料足够。
    static func relevantPages(for question: String, from pages: [WikiPage], limit: Int = 6) -> [WikiPage] {
        func bigrams(_ s: String) -> Set<String> {
            let clean = s.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
            guard clean.count >= 2 else { return [clean] }
            let chars = Array(clean)
            return Set((0..<(chars.count - 1)).map { String(chars[$0...$0+1]) })
        }
        let q = bigrams(question)
        guard !q.isEmpty else { return Array(pages.prefix(limit)) }

        let scored = pages.map { p -> (WikiPage, Int) in
            let t = bigrams(p.title), b = bigrams(p.body)
            // 标题命中权重更高
            return (p, q.intersection(t).count * 4 + q.intersection(b).count)
        }
        return scored.filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    /// 问知识库，把答案返回给访谈官
    func askKnowledge(_ question: String, pages: [WikiPage]) async -> String? {
        let hits = Self.relevantPages(for: question, from: pages)
        guard !hits.isEmpty else {
            return "知识库里暂时没有和这个问题相关的内容。你可以先把相关材料传上来，或者直接跟我讲讲。"
        }
        do {
            let r = try await APIClient.shared.ask(
                question: question,
                pages: hits.map { ($0.title, $0.body) }
            )
            return r.answer
        } catch {
            return "查资料时出错了：\(error.localizedDescription)"
        }
    }

    /// 快速探测后端是否可达（默认 3 秒）。
    /// 上传这种重操作前先探一下 —— 连不上就立刻告诉用户，
    /// 而不是把文件都解析完了再卡在网络上。
    func pingBackend(seconds: Double = 3) async -> Bool {
        await APIClient.shared.setBaseURL(backendURL)
        do {
            _ = try await APIClient.shared.health(timeout: seconds)
            backendReachable = true
            return true
        } catch {
            backendReachable = false
            return false
        }
    }

    func refreshHealth() async {
        do {
            let h = try await APIClient.shared.health()
            backendMock = h.mock
            backendReachable = true
        } catch {
            backendMock = false
            // ⚠️ 这里**不弹全局框** —— 各功能会自己就地提示（如访谈官的错误卡片）。
            // 之前会同时弹一个全局 alert，和就地提示重复，很吵。
            backendReachable = false
        }
    }

    // MARK: - 连接 ima

    func saveBackendURL(_ s: String) async {
        backendURL = s.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(backendURL, for: Keychain.Key.backendURL)
        await APIClient.shared.setBaseURL(backendURL)
        await refreshHealth()
    }

    /// 返回 nil 表示成功；否则返回给用户看的错误文案。
    /// 故意不写 errorMessage —— 连接是在 sheet 里做的，全局 alert 会把 sheet 顶掉。
    func connectIma(clientId: String, apiKey: String) async -> String? {
        let cid = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty, !key.isEmpty else {
            return "Client ID 和 API Key 都要填"
        }

        busy = true; busyText = "正在连接 ima…"
        defer { busy = false }

        await ImaClient.shared.configure(clientId: cid, apiKey: key)
        do {
            let list = try await ImaClient.shared.listKnowledgeBases()

            // 只要凭证有效就算连上 —— 知识库列表为空不该阻断连接
            imaClientId = cid
            imaApiKey = key
            knowledgeBases = list
            imaConnected = true
            Keychain.set(cid, for: Keychain.Key.imaClientId)
            Keychain.set(key, for: Keychain.Key.imaApiKey)

            if list.isEmpty {
                kbWarning = "凭证有效，已连接。但没能列出你的知识库——可能你还没在 ima 里建过知识库。"
                toast = "已连接"
            } else {
                kbWarning = nil
                if selectedKB == nil { selectKB(list[0]) }   // 默认用第一个
                toast = "已连接，看到 \(list.count) 个知识库"
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 重新拉一次知识库列表（用户说"我明明有库"时用）
    func refreshKnowledgeBases() async {
        guard imaConnected else { return }
        busy = true; busyText = "正在重新获取知识库…"
        defer { busy = false }
        do {
            let list = try await ImaClient.shared.listKnowledgeBases()
            knowledgeBases = list
            if list.isEmpty {
                kbWarning = "还是没列出知识库。确认一下：这个 Key 是不是在 ima 里为「当前这个账号」生成的；以及账号下确实有知识库。"
            } else {
                kbWarning = nil
                if selectedKB == nil { selectKB(list[0]) }
                toast = "看到 \(list.count) 个知识库"
            }
        } catch {
            kbWarning = "获取失败：\(error.localizedDescription)"
        }
    }

    /// 按名字搜索知识库（空查询列不出来时的手动兜底）
    func searchKnowledgeBases(named name: String) async {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true; busyText = "正在搜索「\(q)」…"
        defer { busy = false }
        do {
            let list = try await ImaClient.shared.searchKnowledgeBases(query: q)
            if list.isEmpty {
                kbWarning = "没搜到叫「\(q)」的知识库。确认一下名字是否完全一致。"
            } else {
                knowledgeBases = list
                kbWarning = nil
                if selectedKB == nil { selectKB(list[0]) }
                toast = "找到 \(list.count) 个知识库"
            }
        } catch {
            kbWarning = "搜索失败：\(error.localizedDescription)"
        }
    }

    func selectKB(_ kb: ImaKnowledgeBase) {
        selectedKB = kb
        Keychain.set(kb.id, for: Keychain.Key.imaKnowledgeBaseId)
        Keychain.set(kb.name, for: Keychain.Key.imaKnowledgeBaseName)
    }

    func disconnectIma() {
        Keychain.delete(Keychain.Key.imaClientId)
        Keychain.delete(Keychain.Key.imaApiKey)
        Keychain.delete(Keychain.Key.imaKnowledgeBaseId)
        Keychain.delete(Keychain.Key.imaKnowledgeBaseName)
        imaConnected = false
        imaClientId = ""; imaApiKey = ""
        knowledgeBases = []; selectedKB = nil; kbWarning = nil
        atoms = []; importedCount = 0; syncLog = []
    }

    // MARK: - 从 ima 拉素材并抽取

    /// 按目标岗位关键词去 ima 检索命中的素材 → 取正文 → 抽成经历原子
    /// 从 ima 收集素材并解析成纯文本。
    /// **知识库导入和经历抽取共用这一段** —— 所以把「怎么拿到文本」和「拿到之后干什么」拆开。
    /// 返回 nil 表示失败（`errorMessage` 已设）。
    private func collectImaSources(maxItems: Int) async -> [SourceDoc]? {
        guard let kb = selectedKB else { errorMessage = "请先选择一个知识库"; return nil }

        // 用 JD / 目标岗位里的词去检索；没有就退化为浏览最近内容
        let query = [targetTitle, targetCompany]
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: " ")

        var targets: [ImaKnowledgeItem] = []
        do {
            if !query.isEmpty {
                targets = try await ImaClient.shared.search(knowledgeBaseId: kb.id, query: query)
                syncLog.append("按「\(query)」命中 \(targets.count) 条")
            }
            if targets.isEmpty {
                targets = try await ImaClient.shared.browse(knowledgeBaseId: kb.id)
                syncLog.append("浏览知识库，共 \(targets.count) 条")
            }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }

        targets = Array(targets.prefix(maxItems))
        guard !targets.isEmpty else {
            errorMessage = "这个知识库里没有找到内容。先去 ima 里放点素材吧。"
            return nil
        }

        var docs: [SourceDoc] = []
        for (i, item) in targets.enumerated() {
            busyText = "读取原文 \(i + 1)/\(targets.count)…"
            do {
                let c = try await ImaClient.shared.fetchContent(mediaId: item.mediaId)

                var body = c.text

                // ima 只给**原始文件**，解析得我们自己做。
                // 优先在手机本地解析 —— 文件不出设备；本机搞不定的才发给后端。
                if body == nil, let raw = c.data {
                    let fname = c.filename.isEmpty ? item.title : c.filename
                    busyText = "解析文档 \(i + 1)/\(targets.count)…"

                    var localError: String?
                    if LocalDocumentParser.canParse(fname) {
                        do {
                            let out = try LocalDocumentParser.extract(
                                filename: fname, data: raw, mimeType: c.mimeType
                            )
                            body = out.text
                            let icon = out.method == .ocr ? "🔍" : "📱"
                            syncLog.append("\(icon) \(item.title)（本机·\(out.method.rawValue)）")
                        } catch {
                            localError = error.localizedDescription
                        }
                    }

                    if body == nil {
                        guard allowServerParsing else {
                            syncLog.append("✗ \(item.title)：\(localError ?? "本机解析不了，且已禁止上传")")
                            continue
                        }
                        do {
                            body = try await APIClient.shared.parseDocument(
                                filename: fname, mimeType: c.mimeType, data: raw
                            )
                            syncLog.append("☁️ \(item.title)（后端解析）")
                        } catch {
                            syncLog.append("✗ \(item.title)：\(error.localizedDescription)")
                            continue
                        }
                    }
                }

                if let text = body, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    docs.append(SourceDoc(sourceId: "ima_\(i)", externalId: item.mediaId,
                                          title: item.title, text: String(text.prefix(20000)),
                                          mediaType: item.mediaType))
                    syncLog.append("✓ \(item.title)")
                } else {
                    syncLog.append("✗ \(item.title)：\(c.failReason ?? "读不到正文")")
                }
            } catch {
                syncLog.append("✗ \(item.title)：\(error.localizedDescription)")
            }
        }

        guard !docs.isEmpty else {
            errorMessage = "这些素材都没读到正文，请在 ima 客户端里确认内容可读。"
            return nil
        }
        return docs
    }

    /// 读 ima 素材 → 抽成经历原子（原有能力）
    func syncFromIma(maxItems: Int = 8) async {
        busy = true; busyText = "正在读取素材…"; errorMessage = nil; syncLog = []
        defer { busy = false }

        guard let docs = await collectImaSources(maxItems: maxItems) else { return }

        busyText = "正在抽取经历（\(docs.count) 份素材）…"
        do {
            let got = try await APIClient.shared.extract(docs: docs)
            merge(atoms: got)
            importedCount += docs.count
            toast = "读到 \(docs.count) 份素材，抽出 \(got.count) 条经历"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// **文件 → 素材文本**（端侧解析优先，本机搞不定才回退后端）。
    ///
    /// 只做解析、**不调大模型** —— 因为「整理成页面」必须分批做，
    /// 而分批的节奏由调用方（`MaterialImportModifier`）掌握：
    /// 只有它知道每一批落库之后，知识库里多了哪些页可以给下一批做归并目标。
    func parseFilesForImport(_ urls: [URL]) async -> [SourceDoc]? {
        importStatus = "正在读取文件…"; errorMessage = nil; syncLog = []
        lastImportResults = []
        defer { importStatus = nil }

        var docs: [SourceDoc] = []
        var results: [ImportItemResult] = []

        for (i, url) in urls.enumerated() {
            importStatus = "读取 \(i + 1)/\(urls.count)：\(url.lastPathComponent)"

            let outcome = await loadOneFile(url)

            if let t = outcome.text {
                results.append(ImportItemResult(filename: outcome.filename, ok: true,
                                                method: outcome.method))
                let icon = outcome.method.contains("OCR") ? "🔍"
                    : (outcome.method.contains("后端") ? "☁️" : "📱")
                syncLog.append("\(icon) \(outcome.filename)（\(outcome.method)）")
                docs.append(SourceDoc(sourceId: "file_\(i)", externalId: "",
                                      title: outcome.filename,
                                      text: String(t.prefix(20000)), mediaType: nil))
            } else {
                let reason = outcome.failure ?? "未知原因"
                results.append(ImportItemResult(filename: outcome.filename, ok: false, reason: reason))
                syncLog.append("✗ \(outcome.filename)：\(reason)")
            }
        }

        lastImportResults = results

        guard !docs.isEmpty else {
            errorMessage = "这 \(urls.count) 个文件都没读到内容"
            return nil
        }
        return docs
    }

    /// 把**一批**素材交给 `/api/to-wiki` 整理成 wiki 草稿。
    ///
    /// ⚠️ 故意**不写 `errorMessage`**：分批导入时每一批都可能失败，
    /// 写全局错误会让 RootView 每批弹一次 alert，很吵。
    /// 失败原因放 `lastBatchError`，由调用方汇总成一份报告。
    func toWikiOnce(_ docs: [SourceDoc],
                    existingPages: [(id: String, title: String, summary: String)]) async -> ToWikiResponse? {
        do {
            return try await APIClient.shared.toWiki(sources: docs, existingPages: existingPages)
        } catch {
            lastBatchError = error.localizedDescription
            return nil
        }
    }

    /// 把素材切成若干批。
    ///
    /// **为什么必须分批**（实测数据）：一次把 100 份素材交给 `/api/to-wiki`，
    /// prompt 就要 106,819 tokens，留给输出的上下文所剩无几 —— 而 100 份素材
    /// 实际需要的输出 >32,000 tokens（给到 32000 仍被截断）。
    /// 两头加起来在上下文里放不下，所以单次调用是**算术上不可能成功**的。
    ///
    /// **为什么不能只按份数切**：8 份大文件同样能把上下文撑爆，
    /// 所以份数和总字数哪个先到就切。
    /// 量级依据：单份素材约 1.1K prompt tokens，一批 8 份 ≈ 10K；
    /// 输出按每份 500–800 tokens 估，8 份 ≈ 6K，配 16K 的 max_tokens 余量充足。
    static func batch(_ docs: [SourceDoc],
                      maxItems: Int = 8,
                      maxChars: Int = 40_000) -> [[SourceDoc]] {
        var out: [[SourceDoc]] = []
        var cur: [SourceDoc] = []
        var chars = 0
        for d in docs {
            if !cur.isEmpty && (cur.count >= maxItems || chars + d.text.count > maxChars) {
                out.append(cur)
                cur = []
                chars = 0
            }
            cur.append(d)
            chars += d.text.count
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// 单个文件的解析结果
    private struct FileOutcome {
        var filename: String
        var text: String?
        var method: String = ""
        var failure: String?
    }

    /// 处理一个文件：读 → 本机解析 → 必要时回退后端。
    /// 拆成独立函数是为了让主循环保持线性可读（之前嵌套太深，容易看漏分支）。
    private func loadOneFile(_ url: URL) async -> FileOutcome {
        var out = FileOutcome(filename: url.lastPathComponent)

        // ① 读文件（处理安全作用域）
        let loaded: FileImporter.Loaded
        switch FileImporter.load(url) {
        case .failure(let f):
            out.failure = f.message
            return out
        case .success(let f):
            loaded = f
            out.filename = f.filename
        }

        // ② 已知两端都读不了的格式 → 直接给结论，省掉一次无用往返
        if let reason = FileImporter.unsupportedReason(for: loaded.filename) {
            out.failure = reason
            return out
        }

        // ③ 本机解析（PDF / Office / 文本 / 图片 OCR）
        importStatus = "解析 \(loaded.filename)…"
        if LocalDocumentParser.canParse(loaded.filename) {
            do {
                let r = try LocalDocumentParser.extract(filename: loaded.filename, data: loaded.data)
                let cleaned = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty {
                    out.failure = "读到 0 个字。文档可能整份都是图片或文本框 —— 截图后再上传试试"
                } else {
                    out.text = cleaned
                    out.method = "本机·\(r.method.rawValue)"
                    return out
                }
            } catch {
                out.failure = error.localizedDescription      // 记下原因，可能回退后端
            }
        } else {
            out.failure = "手机上不支持 .\(fileExt(loaded.filename)) 格式"
        }

        // ④ 本机没拿到 → 回退后端
        guard allowServerParsing else {
            out.failure = (out.failure ?? "本机解析不了") + "；且已关闭「发给后端处理」"
            return out
        }
        importStatus = "上传 \(loaded.filename) 给后端解析…"
        do {
            let t = try await APIClient.shared.parseDocument(
                filename: loaded.filename, mimeType: "", data: loaded.data)
            let cleaned = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                out.failure = "后端也读到 0 个字"
            } else {
                out.text = cleaned
                out.method = "后端解析"
                out.failure = nil
            }
        } catch {
            out.failure = "后端解析失败：\(error.localizedDescription)"
        }
        return out
    }

    private func fileExt(_ name: String) -> String {
        name.components(separatedBy: ".").last?.lowercased() ?? "?"
    }

    /// 读 ima 素材 → **整理成 wiki 页面草稿**（落库由视图层用 KnowledgeStore 完成）
    func buildWikiDrafts(maxItems: Int = 8,
                         existingPages: [(id: String, title: String, summary: String)]) async -> ToWikiResponse? {
        busy = true; busyText = "正在读取素材…"; errorMessage = nil; syncLog = []
        defer { busy = false }

        guard let docs = await collectImaSources(maxItems: maxItems) else { return nil }

        busyText = "正在整理成 wiki 页面（\(docs.count) 份素材）…"
        do {
            return try await APIClient.shared.toWiki(sources: docs, existingPages: existingPages)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// 合并去重（按 title + summary 前 20 字）
    private func merge(atoms new: [ExperienceAtom]) {
        var seen = Set(atoms.map { $0.title + $0.summary.prefix(20) })
        for a in new {
            let k = a.title + a.summary.prefix(20)
            if seen.contains(k) { continue }
            seen.insert(k)
            atoms.append(a)
        }
    }

    // MARK: - 从 ima 笔记导入素材

    /// 把选中的笔记读出来抽成经历原子
    func syncFromNotes(_ notes: [ImaNote]) async {
        guard !notes.isEmpty else { return }
        busy = true; busyText = "正在读取笔记…"; errorMessage = nil; syncLog = []
        defer { busy = false }

        var docs: [SourceDoc] = []
        for (i, n) in notes.enumerated() {
            busyText = "读取笔记 \(i + 1)/\(notes.count)…"
            do {
                let text = try await ImaClient.shared.getNoteContent(noteId: n.noteId)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    syncLog.append("✗ \(n.title)：笔记是空的")
                    continue
                }
                docs.append(SourceDoc(sourceId: "note_\(i)", externalId: n.noteId,
                                      title: n.title, text: String(text.prefix(20000)),
                                      mediaType: 11))
                syncLog.append("✓ \(n.title)")
            } catch {
                syncLog.append("✗ \(n.title)：\(error.localizedDescription)")
            }
        }

        guard !docs.isEmpty else {
            errorMessage = "这些笔记都没读到内容"
            return
        }

        busyText = "正在抽取经历（\(docs.count) 篇笔记）…"
        do {
            let got = try await APIClient.shared.extract(docs: docs)
            merge(atoms: got)
            toast = "读了 \(docs.count) 篇笔记，抽出 \(got.count) 条经历"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 把简历写回 ima 笔记

    /// 新建一篇笔记存放这版简历
    func saveResumeToIma() async {
        guard let r = resume else { return }
        busy = true; busyText = "正在写回 ima…"; errorMessage = nil
        defer { busy = false }
        do {
            let md = ResumeMarkdown.render(r)
            _ = try await ImaClient.shared.createNote(markdown: md)
            writeBackInfo = "已新建笔记并保存"
            toast = "已写回 ima 笔记"
        } catch {
            writeBackInfo = "写回失败：\(error.localizedDescription)"
            errorMessage = "写回 ima 失败：\(error.localizedDescription)"
        }
    }

    /// 生成「经历总览」并发到 ima：新建笔记 → 加进知识库
    func publishOverviewToIma() async {
        guard !atoms.isEmpty else {
            errorMessage = "还没有任何经历，先读素材或做个访谈"
            return
        }
        busy = true; busyText = "正在整理经历总览…"; errorMessage = nil; writeBackInfo = nil
        defer { busy = false }

        do {
            let md = ExperienceMarkdown.render(atoms: atoms, profile: profile)
            let title = "我的经历总览"

            // ① 新建笔记
            busyText = "正在写入 ima 笔记…"
            let noteId = try await ImaClient.shared.createNote(markdown: md)
            writeBackInfo = "已写入 ima 笔记"

            // ② 加进知识库（用户选了库才做）
            if let kb = selectedKB {
                busyText = "正在加入知识库「\(kb.name)」…"
                try await ImaClient.shared.addNoteToKnowledgeBase(
                    noteId: noteId, knowledgeBaseId: kb.id, title: title
                )
                writeBackInfo = "已写入笔记并加入「\(kb.name)」"
                toast = "经历总览已存入知识库"
            } else {
                toast = "经历总览已写入 ima 笔记"
            }
        } catch {
            writeBackInfo = "写回失败：\(error.localizedDescription)"
            errorMessage = error.localizedDescription
        }
    }

    /// 追加到用户指定的已有笔记
    func appendResumeToIma(noteId: String) async {
        guard let r = resume else { return }
        busy = true; busyText = "正在追加到笔记…"; errorMessage = nil
        defer { busy = false }
        do {
            let md = ResumeMarkdown.render(r)
            try await ImaClient.shared.appendToNote(
                noteId: noteId,
                markdown: "\n\n---\n\n## \(ResumeMarkdown.appendHeader(r))\n\n" + md
            )
            writeBackInfo = "已追加到已有笔记"
            toast = "已追加到 ima 笔记"
        } catch {
            writeBackInfo = "追加失败：\(error.localizedDescription)"
            errorMessage = "追加到 ima 失败：\(error.localizedDescription)"
        }
    }

    /// 跑一遍接口诊断
    func runDiagnostics() async -> [ImaClient.DiagLine] {
        await ImaClient.shared.diagnose(knowledgeBaseId: selectedKB?.id)
    }

    /// 列出最近笔记 / 搜索笔记（给选择器用）
    func loadNotes(search: String) async -> [ImaNote] {
        do {
            let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
            return q.isEmpty
                ? try await ImaClient.shared.listNotes()
                : try await ImaClient.shared.searchNotes(query: q)
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    // MARK: - AI 访谈官

    /// 首页出现时调用：只在**确实需要**时才请求下一题。
    ///
    /// 不能用「interviewHistory 是否为空」来判断 —— 问题现在只在 `currentQuestion` 里，
    /// 用户还没回答之前 history 一直是空的，会导致每次切回首页都重新请求。
    func startInterviewIfNeeded() async {
        if currentQuestion != nil { return }        // 已经有一道题在等回答
        if interviewEnded { return }                 // 已经聊完
        await loadNextQuestion()
    }

    func loadNextQuestion() async {
        guard !interviewLoading else { return }      // 防并发（切 tab 会触发多次 onAppear）
        interviewLoading = true
        defer { interviewLoading = false }

        interviewStatus = "访谈官正在想下一个问题…"
        interviewError = nil
        interviewLoadCount += 1
        defer { interviewStatus = nil }
        do {
            let q = try await APIClient.shared.interviewNext(
                jd: jd, known: atoms, history: interviewHistory, askedCount: askedCount
            )
            currentQuestion = q
            interviewEnded = q.done
            // ⚠️ 问题**只放在 currentQuestion 里**，不要同时写进 interviewHistory ——
            // 视图会既渲染 history 气泡、又渲染问题卡片，同一句话就出现两遍。
            // 等用户回答时，再把「问题 + 回答」成对写进 history。
            if q.done {
                interviewHistory.append(InterviewTurn(
                    role: .ai,
                    text: q.why.isEmpty ? "素材已经够了，我们去看知识库吧" : q.why))
            } else if !q.question.isEmpty {
                askedCount += 1
            }
        } catch {
            // 就地提示，不弹全局框、不阻塞 —— 用户照样能切 tab 去看知识库
            interviewError = describeConnectionError(error)
        }
    }

    /// 把网络错误翻译成用户能看懂、并且知道怎么修的话
    func describeConnectionError(_ error: Error) -> String {
        let msg = error.localizedDescription
        if msg.contains("timed out") || msg.contains("超时") || msg.contains("无法连接")
            || msg.contains("Could not connect") || msg.contains("refused")
            || msg.contains("offline") || msg.contains("网络") {
            return "连不上后端（\(backendURL)）。\n请确认 Mac 上的后端在运行，且手机和 Mac 在同一个 Wi-Fi。"
        }
        return msg
    }

    /// 把访谈官（AI）说的话记进对话历史 —— 用于「查知识库回答用户」这条路径
    func appendAiMessage(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        interviewHistory.append(InterviewTurn(role: .ai, text: t))
    }

    /// 记下这一轮问答（问题 + 回答成对入 history，真正的落库在视图层）
    func appendInterviewAnswer(question: String, answer: String) {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !question.isEmpty {
            interviewHistory.append(InterviewTurn(role: .ai, text: question))
        }
        interviewHistory.append(InterviewTurn(role: .user, text: text))
        currentQuestion = nil
    }

    /// 访谈回答 → **wiki 页面草稿**。
    ///
    /// 访谈回答本质上就是一份「素材」，所以直接复用 `/api/to-wiki` ——
    /// 这样访谈和文件导入走的是**同一条产出链路**，知识库不会有两种结构。
    func buildDraftsFromAnswer(_ answer: String, question: String,
                               existingPages: [(id: String, title: String, summary: String)]) async -> ToWikiResponse? {
        let doc = SourceDoc(
            sourceId: "interview",
            externalId: "",
            title: question.isEmpty ? "访谈记录" : "访谈：" + String(question.prefix(20)),
            text: answer,
            mediaType: nil
        )
        do {
            return try await APIClient.shared.toWiki(sources: [doc], existingPages: existingPages)
        } catch {
            // 访谈里的短回答常常「整理不出页面」（比如只报了个电话），
            // 这不是错误，交给调用方兜底累积进「个人信息」页即可。
            NSLog("INTERVIEW to-wiki 失败（按正常情况处理）：%@", error.localizedDescription)
            return nil
        }
    }

    /// 把一段没整理成页面的回答，累积进「个人信息」页。
    ///
    /// 为什么需要：访谈官问电话/姓名/城市时，模型认为这够不上一页就什么都不返回 ——
    /// 以前这条信息就丢了，简历的「个人信息」永远空着。
    func absorbIntoProfilePage(_ answer: String) async {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pendingProfileNotes.append(text)
    }

    /// 开发者可在别处调用的「个人信息」页落盘
    func profilePageDraft() -> WikiPageDraft? {
        guard !pendingProfileNotes.isEmpty else { return nil }
        let body = pendingProfileNotes.map { "- \($0)" }.joined(separator: "\n")
        return WikiPageDraft(
            action: "create", targetPageId: nil, title: "个人信息", type: PageType.person.rawValue,
            tags: ["个人信息"], bodyMarkdown: "从访谈里收集到的个人信息：\n\n" + body,
            links: [], metrics: [], sourceRefs: []
        )
    }

    func clearProfileNotes() { pendingProfileNotes.removeAll() }

    // MARK: - 生成

    /// 生成简历。
    /// **素材优先取自知识库页面**（新的真相源），没页面时才退回旧的经历原子。
    ///
    /// 求职目标（岗位 / 公司 / JD）由调用方**显式传进来**：AppState 不碰 SwiftData，
    /// 「哪个目标 → 哪份简历」的归属关系全部留在视图层，这样切换目标时
    /// 存错了对象一眼就能看出来。返回生成的简历，由调用方落库到对应目标。
    @discardableResult
    func generate(title: String, company: String, jd: String,
                  usingPages pages: [WikiPage] = []) async -> Resume? {
        let derived = PageToAtom.atoms(from: pages)
        let source = derived.isEmpty ? atoms : derived
        guard !source.isEmpty else {
            errorMessage = "还没有任何经历，先去首页跟 AI 访谈官聊聊"
            return nil
        }
        busy = true; busyText = "正在定制简历…"; errorMessage = nil
        defer { busy = false }
        do {
            var r = try await APIClient.shared.generate(
                jd: jd, title: title, company: company,
                atoms: source, profile: profile
            )
            // ⚠️ 这里**不再**过滤「用户删掉的条目」。
            // 那些改动现在存在 `JobTarget.override` 里（按求职目标隔离），
            // 由 `ResumeOverride.apply(to:)` 在显示/导出前统一套用 ——
            // 好处是「重新生成」不会把用户删掉的东西又带回来。
            resume = r
            // 指纹不由这里记 —— 由调用方（GenerateView）连同简历一起存进对应的
            // JobTarget，因为「这次生成时知识库长什么样」只有视图手里的 @Query 知道。
            return r
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: - 溯源

    func atom(for id: String) -> ExperienceAtom? {
        atoms.first { $0.atomId == id }
    }
}
