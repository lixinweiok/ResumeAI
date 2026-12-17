import SwiftUI
import SwiftData

/// 素材导入（选文件 → 解析 → 整理成页面 → 落库）的**全局唯一入口**。
///
/// 为什么要做成 modifier 挂在根视图上：
/// 之前把它放在某个具体页面里，结果出现过两次事故 ——
///   ① 放在引导页 → 上传成功后知识库从空变非空，引导页被销毁，报告弹窗跟着消失；
///   ② 移到中间层 → 那个层后来被删掉，知识库页的「上传文件」就静默失效了。
/// 挂在根视图上，任何页面只要设置 `state.showMaterialPicker = true` 就能用。
struct MaterialImportModifier: ViewModifier {
    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    /// 用 `.sheet(item:)` 而不是 `.sheet(isPresented:)` ——
    /// item 形式由「数据存在」驱动，不会被选择器关闭时的时序问题吞掉。
    private struct Report: Identifiable {
        let id = UUID()
        var text: String
    }
    @State private var report: Report?
    @State private var importing = false
    @State private var similar: [KnowledgeStore.SimilarCandidate] = []
    @State private var showSimilar = false
    /// ⚠️ 必须用**局部的 @State** 来驱动 fileImporter，不能直接用 `@Published` 的属性。
    /// 用 `$state.showMaterialPicker` 时，置为 true 会触发 objectWillChange → 视图重建
    /// → 呈现被取消，表现就是「按钮点了、标志位也 true，但选择器不出现」。
    @State private var showPicker = false

    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    /// 弹「上传结果」。
    ///
    /// ⚠️ 不能直接 `showReport = true`：`.fileImporter` 和 `.sheet` 挂在同一个视图上，
    /// 选择器刚关闭时立刻弹 sheet，**iOS 会静默拒绝** —— 用户看到的就是「点打开后没反应」。
    /// 隔一拍再弹就稳了。
    private func presentReport(_ text: String) {
        // 兜底：先弹一个 toast（走 RootView 的另一套呈现机制）。
        // 万一 sheet 因为时序问题又没弹出来，至少用户能看到结果，不会「没反应」。
        state.toast = text.split(separator: "\n").first.map(String.init) ?? text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            report = Report(text: text)
        }
    }

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $showPicker,
                allowedContentTypes: FileImporter.allowedTypes,
                allowsMultipleSelection: true
            ) { result in
                // 立刻给个可见反馈 —— 否则「选完文件什么都没发生」时
                // 用户完全不知道是没选中、还是在处理。
                if case .success(let u) = result, !u.isEmpty {
                    state.importStatus = "已选择 \(u.count) 个文件，开始处理…"
                }
                Task { await run(result) }
            }
            .onChange(of: state.showMaterialPicker) { _, v in
                guard v else { return }
                // 转成局部状态再呈现：立刻复位外部标志，避免下次进不来
                state.showMaterialPicker = false
                showPicker = true
            }
            .onAppear {
                // 万一在 modifier 挂载之前标志位就已经是 true
                if state.showMaterialPicker {
                    state.showMaterialPicker = false
                    showPicker = true
                }
            }
            .sheet(item: $report) { r in
                ImportReportSheet(results: state.lastImportResults, summary: r.text) {
                    report = nil
                    // 报告关掉后，如果发现标题很像的页面，接着问要不要合并
                    if !similar.isEmpty { showSimilar = true }
                }
            }
            .sheet(isPresented: $showSimilar) {
                SimilarTitleSheet(candidates: similar) {
                    showSimilar = false
                    similar = []
                }
            }
            // 非阻塞进度条 —— 任何 tab 都能看到，但不挡操作
            .overlay(alignment: .top) {
                if let status = state.importStatus {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text(status)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial)
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // 外部（相册选图等）拿到的文件 → 走和「上传文件」**完全一样**的流程
            .onChange(of: state.pendingMaterialURLs) { _, urls in
                guard let urls, !urls.isEmpty else { return }
                state.pendingMaterialURLs = nil
                Task { await run(.success(urls)) }
            }
            // 从「存入知识库」分享扩展收下来的东西，回到前台就处理掉
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await drainSharedInbox() } }
            }
            .task { await drainSharedInbox() }
            // 开发验收：把 Documents 里的文件当成「用户选中的文件」，
            // 走**和真实点击完全一样**的 run() 路径
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("-uploadTest") {
                    Task { await runFromDocuments() }
                }
            }
    }

    /// 处理分享扩展投递进来的内容。
    ///
    /// 扩展只负责「原样收下」，真正解析和整理在这里做 ——
    /// 扩展有严格的时间/内存限制，在里面等大模型基本会被系统杀掉。
    func drainSharedInbox() async {
        let inbox = SharedInbox()
        let items = inbox.pending()
        guard !items.isEmpty else { return }
        NSLog("SHARE 收到 %d 项", items.count)

        var urls: [URL] = []
        for it in items {
            if it.kind == "text", let t = it.text, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // 纯文本落成一个临时文件，这样能完全复用「上传文件」那条链路
                let u = FileManager.default.temporaryDirectory
                    .appendingPathComponent("分享-\(it.id.prefix(6)).txt")
                if (try? t.write(to: u, atomically: true, encoding: .utf8)) != nil {
                    urls.append(u)
                }
            } else if let u = inbox.fileURL(for: it) {
                urls.append(u)
            }
        }
        inbox.clear()
        guard !urls.isEmpty else { return }
        await run(.success(urls))
    }

    /// 开发验收：读取 Documents 下的全部文件并导入
    private func runFromDocuments() async {
        guard let docs = try? FileManager.default.url(for: .documentDirectory,
                                                      in: .userDomainMask,
                                                      appropriateFor: nil, create: false) else { return }
        let urls = ((try? FileManager.default.contentsOfDirectory(
            at: docs, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !urls.isEmpty else {
            NSLog("UPLOAD_TEST 没有找到测试文件")
            return
        }
        await run(.success(urls))
        for r in state.lastImportResults {
            NSLog("UPLOAD_TEST %@ | %@ | %@", r.ok ? "OK" : "FAIL",
                  r.filename, r.ok ? r.method : r.reason)
        }
        NSLog("UPLOAD_TEST 汇总: %@", report?.text ?? "-")
    }

    private func run(_ result: Result<[URL], Error>) async {
        guard !importing else { return }        // 防重入
        importing = true
        defer { importing = false }

        let urls: [URL]
        switch result {
        case .failure(let e):
            presentReport("选择文件失败：\(e.localizedDescription)")
            return
        case .success(let u):
            urls = u
        }
        // 兜底：万一拿到空数组，别静默返回（那样用户看到的就是「没反应」）
        guard !urls.isEmpty else {
            presentReport("没有选中任何文件。请重新点「上传文件」，选中后再点「打开」。")
            return
        }

        // ── 上传前先花 3 秒探一下后端 ──
        // 整理页面必须走 /api/to-wiki，连不上就没必要先把文件解析一遍再卡在网络上。
        state.importStatus = "正在检查后端…"
        if !(await state.pingBackend(seconds: 3)) {
            state.importStatus = nil
            presentReport("""
            连不上后端（\(state.backendURL)）。

            请确认：
            · Mac 上的后端正在运行
            · 手机和 Mac 在同一个 Wi-Fi
            · 首次打开时点了「允许」本地网络访问

            文件这次没有上传，修好网络后可以放心重试。
            """)
            return
        }

        // ── ① 先把文件解析成素材（端侧优先，这一步不调大模型）──
        guard let docs = await state.parseFilesForImport(urls) else {
            presentReport(state.errorMessage ?? "没能整理出内容")
            return
        }

        // ── ② 分批整理，且**每批整理完就落库** ──
        //
        // 为什么必须分批（实测数据）：一次把 100 份素材交给 /api/to-wiki，
        // prompt 要 106,819 tokens，而 100 份素材需要的输出 >32,000 tokens
        // （给到 32000 照样被截断）—— 两头加起来在上下文里放不下，
        // 单次调用是**算术上不可能成功**的。
        //
        // 为什么每批都要落库：整理下一批时，把前面几批**已经建好的页面**
        // 当作「已有页面」传过去，同一个项目出现在不同批次里才会被并成一页 ——
        // 不落库的话第 3 批和第 70 批会各建一页，知识库立刻出现重复。
        let batches = AppState.batch(docs)
        var created = 0, merged = 0, links = 0
        var found: [KnowledgeStore.SimilarCandidate] = []
        var failures: [String] = []
        var consecutiveFailures = 0

        for (i, chunk) in batches.enumerated() {
            state.importStatus = batches.count > 1
                ? "正在整理第 \(i + 1)/\(batches.count) 批（\(chunk.count) 份素材）…"
                : "正在整理成 wiki 页面（\(chunk.count) 份素材）…"

            let briefs = (try? store.existingPageBriefs()) ?? []
            guard let resp = await state.toWikiOnce(chunk, existingPages: briefs) else {
                let why = state.lastBatchError ?? "未知原因"
                failures.append("第 \(i + 1)/\(batches.count) 批：\(why)")
                consecutiveFailures += 1
                // 连着两批都挂，多半是后端或网络真出问题了 ——
                // 别让用户对着十几批依次干等，直接停下来说清楚。
                if consecutiveFailures >= 2 { break }
                continue
            }
            consecutiveFailures = 0

            do {
                let r = try store.apply(drafts: resp.pages)
                created += r.created
                merged += r.merged
                links += r.links
                found.append(contentsOf: r.similar)
            } catch {
                failures.append("第 \(i + 1)/\(batches.count) 批落库失败：\(error.localizedDescription)")
            }
        }
        state.importStatus = nil

        similar = found                      // 报告关掉后弹窗问用户
        var msg = "新建 \(created) 页"
        if merged > 0 { msg += " · 并入已有 \(merged) 页" }
        if links > 0 { msg += " · 自动建链 \(links) 条" }
        if !failures.isEmpty {
            msg += "\n\n有 \(failures.count) 批没成功（其余批次已经存好了）：\n"
                + failures.prefix(3).joined(separator: "\n")
            if failures.count > 3 { msg += "\n…" }
        }
        presentReport(msg)
    }
}

extension View {
    func materialImport() -> some View { modifier(MaterialImportModifier()) }
}
