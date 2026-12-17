import SwiftUI
import SwiftData

/// 知识库图谱：把页面和它们之间的 `[[双向链接]]` 画成一张关系网。
///
/// 设计要点：
///   · **每个点都有文字** —— 之前只有度数高的才显示，一多半的点是光秃秃的圆
///   · **标签做避让** —— 贪心算法把重叠的标签往下挪，不再糊成一团
///   · 顶部有图例 + 一句话说明，点开就看得懂
///   · 点节点弹出详情卡，可以直接跳进那一页
struct KnowledgeGraphView: View {
    @Binding var path: [WikiPage]

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var pages: [WikiPage]
    @Query private var links: [WikiLink]

    private let maxNodes = 200
    /// 一个中心最多画多少个邻居（最终还会被画布容量再压一次）
    private let maxNeighbors = 24

    @State private var nodes: [GraphNode] = []
    @State private var edges: [GraphEdge] = []
    @State private var labels: [GraphLabel] = []
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    /// 正在捏合（期间单指拖拽让位，免得两个手势抢着改 offset）
    @State private var pinching = false
    /// 捏合开始时的缩放/偏移 + 锚点，整段手势都用这一组基准
    @State private var pinchStartScale: CGFloat = 1
    @State private var pinchStartOffset: CGSize = .zero
    @State private var pinchAnchor: CGPoint = .zero
    /// 上一次拖拽的累计位移（用增量算，手势被打断也不会跳）
    @State private var lastTranslation: CGSize = .zero
    @State private var selected: Int?
    @State private var showHelp = false
    @State private var truncated = false
    /// 局部图谱的中心页；nil = 还没定，启动时取"被引用最多"的那页
    @State private var centerId: String?
    /// 换中心的浏览历史，支持「返回上一个中心」
    @State private var centerHistory: [String] = []
    /// 默认显示全部页面；"只看一个页面的关系"是菜单里的可选视角
    @State private var showAll = true
    /// 信息条要显示的中心页标题 / 被折起来的邻居数
    @State private var centerTitle = ""
    @State private var hiddenNeighbors = 0
    /// 图谱建好的时刻 —— 用来算入场动画进度
    @State private var builtAt = Date()
    /// 入场动画期间需要持续重绘（否则 paused 会让点长不出来，甚至是空白）
    @State private var appearing = false
    /// 上一次真正用于布局的尺寸
    @State private var builtSize: CGSize = .zero

    private var store: KnowledgeStore { KnowledgeStore(context: context) }
    private var selectedPage: WikiPage? {
        guard let i = selected, nodes.indices.contains(i) else { return nil }
        return pages.first { $0.id == nodes[i].id }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    background

                    if nodes.isEmpty {
                        emptyState
                    } else {
                        // ⚠️ 缩放**不做在图层上**（`scaleEffect` 是把画好的位图拉大，
                        // 圆点会糊、也不是真的"跟着放大"）。改成把缩放/平移做进
                        // `draw` 里的绘制上下文 —— 每一帧都按当前倍率**重新清晰绘制**。
                        //
                        // 用 TimelineView 驱动重绘：Canvas 不会自己对状态变化做插值，
                        // 想要连续动画（选中结点的呼吸光晕）就得自己按帧重绘。
                        // 没选中任何节点时暂停，不白烧电。
                        // 暂停条件：既没选中、也不在入场动画里
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                                paused: selected == nil && !appearing)) { timeline in
                            Canvas { ctx, size in
                                draw(ctx: ctx, size: size,
                                     now: timeline.date.timeIntervalSinceReferenceDate)
                            }
                        }
                        .gesture(dragGesture)
                        .simultaneousGesture(magnifyGesture)
                        .onTapGesture { loc in handleTap(at: loc, in: geo.size) }
                    }

                    VStack(spacing: 0) {
                        topBar
                        Spacer()
                        if let p = selectedPage { detailCard(p) }
                    }
                    .padding(14)
                }
                .onAppear { buildIfNeeded(geo.size) }
                // ⚠️ GeometryReader 在 onAppear 时经常还是 0×0（弹层没布局完）。
                // 之前用 max(size.width, 340) 把 0 悄悄兜成了 340×420，
                // 于是整张图永远按一个**虚构的盒子**排布，又小又偏、填不满屏幕。
                .onChange(of: geo.size) { _, s in buildIfNeeded(s) }
                .onChange(of: pages.count) { _, _ in build(in: geo.size) }
                .onChange(of: links.count) { _, _ in build(in: geo.size) }
            }
            .navigationTitle("关系图谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showHelp = true } label: {
                            Label("这是什么？", systemImage: "questionmark.circle")
                        }
                        Button { animateFitAll() } label: {
                            Label("缩放到全部", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        Button { animateViewport(to: 1, centerOnHubOffset()) } label: {
                            Label("定位到最核心的页面", systemImage: "scope")
                        }
                        if !showAll, !centerHistory.isEmpty {
                            Button { goBackCenter() } label: {
                                Label("返回上一个中心", systemImage: "arrow.uturn.backward")
                            }
                        }
                        Button { toggleShowAll() } label: {
                            Label(showAll ? "只看一个页面的关系" : "查看全部页面",
                                  systemImage: showAll ? "scope" : "circle.hexagongrid")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(isPresented: $showHelp) { helpSheet }
        }
    }

    // MARK: - 视角

    /// 画布中心 —— `draw` / `handleTap` / 手势共用的变换锚点
    private var viewportCenter: CGPoint {
        CGPoint(x: builtSize.width / 2, y: builtSize.height / 2)
    }

    /// 顶部信息条会盖住画面，所以"看着在正中"和"几何中心"不是一回事。
    /// 把内容对准这里，才不会被信息条压住。
    private var visualCenter: CGPoint {
        let topInset: CGFloat = 100
        return CGPoint(x: builtSize.width / 2,
                       y: topInset + (builtSize.height - topInset) / 2)
    }

    /// 把"最核心的那一页"摆到屏幕正中，倍率回到 1:1。
    /// 这就是刚进图谱时的样子 —— 中心是节点最密的那一块，字看得清。
    private func centerOnHub() {
        scale = 1
        offset = centerOnHubOffset()
    }

    /// "最核心的页面正好落在屏幕正中、倍率 1:1"对应的位移。
    /// 变换是 `screen = offset + center + scale * (p - center)`，
    /// 令 `screen(hub) == center` 即得 `offset = center - hub`。
    private func centerOnHubOffset() -> CGSize {
        guard let i = GraphLayout.hubIndex(nodes) else { return .zero }
        let hub = nodes[i]
        // 倍率 1:1 时 screen(p) = offset + p，所以 offset = 目标点 - hub
        let t = visualCenter
        return CGSize(width: t.x - hub.position.x, height: t.y - hub.position.y)
    }

    /// 缩放到"刚好看得见全部点"的倍率与位移
    private func fitAllViewport() -> (scale: CGFloat, offset: CGSize)? {
        guard !nodes.isEmpty else { return nil }
        let c = viewportCenter
        let xs = nodes.map(\.position.x), ys = nodes.map(\.position.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!

        // 可用区域要扣掉顶部信息条，否则最上面一排的标签会被盖住
        let topInset: CGFloat = 100
        let usable = CGRect(x: 0, y: topInset,
                            width: builtSize.width,
                            height: max(160, builtSize.height - topInset))
        let pad: CGFloat = 46                       // 再给标签留点边
        let s = min((usable.width - pad * 2) / max(maxX - minX, 1),
                    (usable.height - pad * 2) / max(maxY - minY, 1))
        let target = min(max(s, 0.35), 3.5)

        // 让内容中心落到可用区域的中心：
        //   targetCenter = offset + c + s * (contentCenter - c)
        let cc = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let tc = CGPoint(x: usable.midX, y: usable.midY)
        return (target, CGSize(width: tc.x - c.x - target * (cc.x - c.x),
                               height: tc.y - c.y - target * (cc.y - c.y)))
    }

    /// 平滑地把视角挪到目标状态。
    /// `Canvas` 是"给我什么状态我就画什么"，不受 `withAnimation` 管辖，
    /// 只能自己按帧插值 —— 不然复位是硬跳。
    private func animateViewport(to targetScale: CGFloat, _ targetOffset: CGSize) {
        let s0 = scale, o0 = offset
        let started = Date()
        Task { @MainActor in
            while true {
                let t = min(1, Date().timeIntervalSince(started) / 0.36)
                let e = 1 - pow(1 - t, 3)          // easeOutCubic
                scale = s0 + (targetScale - s0) * CGFloat(e)
                offset = CGSize(width: o0.width + (targetOffset.width - o0.width) * CGFloat(e),
                                height: o0.height + (targetOffset.height - o0.height) * CGFloat(e))
                if t >= 1 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)   // ~60fps
            }
            scale = targetScale
            offset = targetOffset
        }
    }

    /// 动画缩放到"看得见全部点"
    private func animateFitAll() {
        guard let target = fitAllViewport() else { return }
        animateViewport(to: target.scale, target.offset)
    }

    // MARK: - 切换中心

    /// 以某一页为新中心重新长图（并记进历史，可以退回去）
    private func recenter(on page: WikiPage) {
        guard centerId != page.id else { return }
        if let cur = centerId { centerHistory.append(cur) }
        centerId = page.id
        showAll = false
        selected = nil
        resetViewport()
        build(in: builtSize)
    }

    private func goBackCenter() {
        guard let prev = centerHistory.popLast() else { return }
        centerId = prev
        showAll = false
        selected = nil
        resetViewport()
        build(in: builtSize)
    }

    private func toggleShowAll() {
        showAll.toggle()
        selected = nil
        resetViewport()
        build(in: builtSize)
    }

    /// 立刻把视角复位（换中心时用，配合入场动画已经够顺了）
    private func resetViewport() {
        scale = 1
        offset = .zero
        pinching = false
        lastTranslation = .zero
    }

    // MARK: - 背景

    private var background: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            // 一点径向渐变，让中间亮、四周暗，视觉上聚焦到网络中心
            RadialGradient(colors: [Theme.accent.opacity(0.10), .clear],
                           center: .center, startRadius: 40, endRadius: 420)
                .ignoresSafeArea()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 38)).foregroundStyle(.tertiary)
            Text("还没有可展示的关系")
                .font(.system(size: 15, weight: .medium))
            Text("页面之间用 [[标题]] 建立链接后，这里会长出一张网络图。")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("这是什么？") { showHelp = true }
                .font(.system(size: 13))
                .padding(.top, 4)
        }
        .padding(.horizontal, 40)
    }

    // MARK: - 顶部信息条

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 13)).foregroundStyle(Theme.accent)
                Text(showAll
                     ? "\(nodes.count) 个页面 · \(edges.count) 条链接"
                     : "「\(centerTitle)」· \(max(0, nodes.count - 1)) 个相连页面")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button { showHelp = true } label: {
                    Image(systemName: "questionmark.circle").font(.system(size: 13))
                }
            }
            if showAll, nodes.count > 8 {
                Text("双指缩小可看到全部 \(nodes.count) 个点")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            } else if showAll, truncated {
                Text("（只显示连接最多的 \(maxNodes) 个页面）")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            } else if !showAll, nodes.count == 1 {
                Text("这一页还没有和别的页面建立链接")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            } else if !showAll, hiddenNeighbors > 0 {
                Text("还有 \(hiddenNeighbors) 个相连页面没画（点「查看全图」看全部）")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            legend
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    /// 图例：颜色 = 页面类型，大小 = 被引用次数。
    /// 压成**一行**（原来占两行 + 一大块留白，把图挤到中间一小条）。
    private var legend: some View {
        FlowRow(spacing: 10) {
            ForEach(presentTypes, id: \.self) { t in
                HStack(spacing: 4) {
                    Circle().fill(Self.color(for: t)).frame(width: 7, height: 7)
                    Text(t.label).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 4) {
                Circle().fill(Color.secondary.opacity(0.40)).frame(width: 5, height: 5)
                Circle().fill(Color.secondary.opacity(0.40)).frame(width: 9, height: 9)
                Text("越大引用越多").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
    }

    /// 图里实际出现的类型（按数量降序）
    private var presentTypes: [PageType] {
        var count: [PageType: Int] = [:]
        for p in pages { count[p.type, default: 0] += 1 }
        return count.sorted { $0.value > $1.value }.map(\.key)
    }

    // MARK: - 选中详情卡

    private func detailCard(_ p: WikiPage) -> some View {
        HStack(spacing: 11) {
            Image(systemName: p.type.symbol)
                .font(.system(size: 15)).foregroundStyle(Self.color(for: p.type))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(p.excerpt.isEmpty ? p.type.label : p.excerpt)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            if !showAll, p.id != centerId {
                Button { recenter(on: p) } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(7)
                        .background(Theme.accent.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("以此为中心")
            }
            Button {
                path = [p]
                dismiss()
            } label: {
                Text("打开").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Theme.accent).clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - 说明

    private var helpSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    helpBlock("这个图在看什么",
                              "每个**圆点**是你知识库里的一页；每条**线**表示两页之间用 `[[标题]]` 互相引用。\n\n图不是按时间或目录排的 —— 它按「谁引用了谁」自己长出来：联系越多的页面越靠近中心。")
                    helpBlock("怎么读",
                              "· **颜色**表示页面类型（项目、技能、公司…），上方图例有对照\n· **点的大小**表示被多少页面引用过 —— 越大越是你的核心经历\n· 位置是自动算的，只反映连接关系，没有别的含义")
                    helpBlock("怎么操作",
                              "· 单指拖动平移，双指捏合缩放（以你捏的位置为中心）\n· 点节点会弹出卡片：可以打开那一页，也可以**以它为中心**换一张图\n· 右上角「重置视角」把缩放和位移复位")
                    helpBlock("图太稀怎么办",
                              "线少说明页面之间还没连起来。两条路：\n\n1. 在页面正文里用 `[[另一个页面标题]]` 手动加链接\n2. 上传新素材时，后端会自动识别同一家公司/同一个项目/同一段时间的内容并建立链接")
                }
                .padding(18)
            }
            .navigationTitle("关系图谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("知道了") { showHelp = false } }
            }
        }
    }

    private func helpBlock(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(.init(body))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 手势

    /// 单指拖拽。用**增量**而不是「起点 + 累计位移」：
    /// 捏合期间拖拽会让位，用累计位移的话手势一恢复就会跳一下。
    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { v in
                guard !pinching else { return }
                let dx = v.translation.width - lastTranslation.width
                let dy = v.translation.height - lastTranslation.height
                offset = CGSize(width: offset.width + dx, height: offset.height + dy)
                lastTranslation = v.translation
            }
            .onEnded { _ in lastTranslation = .zero }
    }

    /// 以**两指中心**为锚点缩放 —— 地图 / 相册的手感：
    /// 手指按住的那个点在屏幕上保持不动，图从那儿向外长。
    ///
    /// 之前只用了 `magnification`，锚点被写死成画布正中心，
    /// 在角落捏合时，想看的那一块会被直接推出屏幕。
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if !pinching {
                    pinching = true
                    pinchStartScale = scale
                    pinchStartOffset = offset
                    pinchAnchor = v.startLocation      // 整段捏合共用一个锚点
                }
                let newScale = min(max(pinchStartScale * v.magnification, 0.35), 3.5)
                offset = GraphViewport.anchoredOffset(
                    anchor: pinchAnchor,
                    center: CGPoint(x: builtSize.width / 2, y: builtSize.height / 2),
                    startOffset: pinchStartOffset,
                    startScale: pinchStartScale,
                    newScale: newScale)
                scale = newScale
            }
            .onEnded { _ in pinching = false }
    }

    private func handleTap(at location: CGPoint, in viewSize: CGSize) {
        let p = GraphViewport.graph(location, offset: offset, scale: scale,
                                    center: CGPoint(x: viewSize.width / 2,
                                                    y: viewSize.height / 2))
        // 命中半径按**屏幕**上的 26pt 折算回图谱坐标 —— 放大缩小时手感一致。
        // 若直接固定 26 图谱单位，缩到 0.35 倍时只剩 9pt 几乎点不中。
        let hit = 26 / max(scale, 0.01)
        var best: (Int, CGFloat)?
        for (i, n) in nodes.enumerated() {
            let d = hypot(n.position.x - p.x, n.position.y - p.y)
            if d < hit, best == nil || d < best!.1 { best = (i, d) }
        }
        selected = best?.0
    }

    // MARK: - 构建与布局

    /// 只在拿到**真实**尺寸、且与上次真正用过的不一样时才重建
    private func buildIfNeeded(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }        // 0×0 直接丢掉
        guard abs(size.width - builtSize.width) > 8
           || abs(size.height - builtSize.height) > 8 else { return }
        build(in: size)
    }

    private func build(in size: CGSize) {
        // 0 或非法尺寸时算出来的坐标全是错的，宁可不画
        guard size.width > 1, size.height > 1 else { return }
        builtSize = size
        let all = pages
        guard !all.isEmpty else {
            nodes = []; edges = []; labels = []
            centerTitle = ""; hiddenNeighbors = 0
            return
        }

        // 度数 = 被多少页面引用（出链 + 入链都算）
        var degree: [String: Int] = [:]
        for l in links {
            if let tid = l.toPageId { degree[tid, default: 0] += 1 }
            degree[l.fromPageId, default: 0] += 1
        }

        let w = max(size.width, 340), h = max(size.height, 420)

        // ⚠️ 画布要**比屏幕大**。
        // 50+ 个点全铺在一屏里，只能把点画得很小、还互相压。
        // 这里按"每个点分到一块自己的地盘"来放画布：点数越多画布越大，
        // 于是点与点之间能留足空隙，放大后名字看得清；
        // 想看全局时再捏合缩小。
        let canvasSize = GraphLayout.canvasSize(nodeCount: all.count,
                                               viewport: CGSize(width: w, height: h))
        let canvas = CGRect(origin: .zero, size: canvasSize)

        if showAll {
            buildGlobal(in: canvas, all: all, degree: degree)
        } else {
            // 局部视角本来就只有十几个点，不套用按 50 个点算出来的大画布
            buildLocal(in: CGRect(x: 0, y: 0, width: w, height: h),
                       all: all, degree: degree)
        }

        // 刚进来时视角对准"被链接最多"的那个点 —— 它在屏幕正中
        centerOnHub()
        builtAt = Date()
        appearing = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            appearing = false
        }
    }

    /// 以某个页面为中心，只画它和**直接相连**的页面。
    ///
    /// 以前是把整个知识库（现在 50+ 页）全塞进一屏 —— 点只能画得很小、
    /// 还互相压，什么都看不清。只画一度邻居之后节点数掉到十几个，
    /// 同一块画布上每个点分到的空间大了好几倍。
    private func buildLocal(in band: CGRect, all: [WikiPage], degree: [String: Int]) {
        // 中心：显式指定的那页，否则取**被引用最多**的一页
        let center = centerId.flatMap { id in all.first { $0.id == id } }
            ?? all.max { (degree[$0.id] ?? 0) < (degree[$1.id] ?? 0) }
        guard let center else { nodes = []; edges = []; labels = []; return }
        centerId = center.id
        centerTitle = center.title

        // 一度邻居（出链 + 入链）
        var neighborIds = Set<String>()
        for l in links {
            if l.fromPageId == center.id, let t = l.toPageId, t != center.id { neighborIds.insert(t) }
            if l.toPageId == center.id, l.fromPageId != center.id { neighborIds.insert(l.fromPageId) }
        }
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let sorted = neighborIds.filter { byId[$0] != nil }
            .sorted { (degree[$0] ?? 0, $1) > (degree[$1] ?? 0, $0) }

        let hub = CGPoint(x: band.midX, y: band.midY)
        var ns: [GraphNode] = [
            GraphNode(id: center.id, title: center.title, type: center.type,
                      position: hub, degree: degree[center.id] ?? 0, hop: 0)
        ]

        // 环半径：既要塞得下圆点，也要塞得下标签
        let maxNbrR = sorted.prefix(maxNeighbors).map { id in
            GraphNode(id: id, title: "", type: .note, position: .zero,
                      degree: degree[id] ?? 0, hop: 1).radius
        }.max() ?? 16
        let slot = max(maxNbrR * 2 + 16, 78)          // 每个邻居在环上占的弧长
        let ringR = max(90, min(band.width, band.height) / 2 - maxNbrR - 30)
        let capacity = max(4, Int(2 * .pi * ringR / slot))
        let shown = Array(sorted.prefix(min(maxNeighbors, capacity)))
        hiddenNeighbors = sorted.count - shown.count

        for (i, id) in shown.enumerated() {
            guard let pg = byId[id] else { continue }
            // 从**正上方**开始顺时针铺开 —— 看起来是有意排的，不是随机撒的
            let a = -Double.pi / 2 + Double(i) / Double(max(shown.count, 1)) * 2 * .pi
            ns.append(GraphNode(id: pg.id, title: pg.title, type: pg.type,
                                position: CGPoint(x: hub.x + ringR * CGFloat(cos(a)),
                                                  y: hub.y + ringR * CGFloat(sin(a))),
                                degree: degree[pg.id] ?? 0, hop: 1))
        }

        let indexOf = Dictionary(uniqueKeysWithValues: ns.enumerated().map { ($0.element.id, $0.offset) })
        var es: [GraphEdge] = []
        var seen = Set<String>()
        for l in links {
            guard let tid = l.toPageId,
                  let a = indexOf[l.fromPageId], let b = indexOf[tid], a != b else { continue }
            let key = a < b ? "\(a)-\(b)" : "\(b)-\(a)"
            if seen.contains(key) { continue }
            seen.insert(key)
            es.append(GraphEdge(a: a, b: b))
        }

        GraphLayout.separate(&ns, in: band)           // 环上本就不会叠，兜个底
        nodes = ns
        edges = es
        // 标签优先放到环的**外侧**，一圈看下来最清爽
        labels = GraphLabel.pack(nodes: ns, in: band, outwardFrom: hub)
    }

    /// 全图（老行为）：所有页面铺在一屏里。留给"我就想看全局"的场合。
    private func buildGlobal(in band: CGRect, all: [WikiPage], degree: [String: Int]) {
        truncated = false
        centerTitle = ""; hiddenNeighbors = 0

        let picked: [WikiPage]
        if all.count > maxNodes {
            truncated = true
            picked = all.sorted { (degree[$0.id] ?? 0) > (degree[$1.id] ?? 0) }.prefix(maxNodes).map { $0 }
        } else {
            picked = all
        }

        var ns: [GraphNode] = picked.enumerated().map { i, p in
            // 椭圆起手，先把点铺到带子的四周，再让力导收敛
            let angle = Double(i) / Double(max(picked.count, 1)) * 2 * .pi
            return GraphNode(id: p.id, title: p.title, type: p.type,
                             position: CGPoint(x: band.midX + band.width * 0.42 * cos(angle),
                                               y: band.midY + band.height * 0.42 * sin(angle)),
                             degree: degree[p.id] ?? 0, hop: 1)
        }

        let indexOf = Dictionary(uniqueKeysWithValues: picked.enumerated().map { ($0.element.id, $0.offset) })
        var es: [GraphEdge] = []
        var seen = Set<String>()
        for l in links {
            guard let tid = l.toPageId,
                  let a = indexOf[l.fromPageId], let b = indexOf[tid], a != b else { continue }
            let key = a < b ? "\(a)-\(b)" : "\(b)-\(a)"
            if seen.contains(key) { continue }
            seen.insert(key)
            es.append(GraphEdge(a: a, b: b))
        }

        GraphLayout.simulate(&ns, edges: es, in: band)
        GraphLayout.fit(&ns, into: band)          // 先铺满
        GraphLayout.separate(&ns, in: band)       // 再把叠住的圆点硬推开
        nodes = ns
        edges = es
        labels = GraphLabel.pack(nodes: ns, in: band)
    }

    // MARK: - 绘制

    private func draw(ctx: GraphicsContext, size: CGSize, now: TimeInterval) {
        var ctx = ctx
        // 平移 + 以**中心**为锚点缩放（和原来的 scaleEffect 语义一致，
        // 这样 handleTap 里的逆变换不用改）
        ctx.translateBy(x: offset.width, y: offset.height)
        ctx.translateBy(x: size.width / 2, y: size.height / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -size.width / 2, y: -size.height / 2)

        let elapsed = now - builtAt.timeIntervalSinceReferenceDate
        let appear = min(1, max(0, elapsed / 1.1))      // 入场总时长
        let pulse = 1 + 0.12 * sin(now * 3.2)           // 选中结点的呼吸
        let hasSelection = selected != nil

        // ---------- 连线 ----------
        for (ei, e) in edges.enumerated() {
            // 逐条"画出来"：比整片闪一下明显得多
            let t = min(1, max(0, (appear - Double(ei) * 0.012) / 0.65))
            guard t > 0.02 else { continue }

            let a = nodes[e.a].position, b = nodes[e.b].position
            let mid = CGPoint(x: (a.x + b.x) / 2 + (b.y - a.y) * 0.06,
                              y: (a.y + b.y) / 2 - (b.x - a.x) * 0.06)
            var path = Path()
            path.move(to: a)
            path.addQuadCurve(to: b, control: mid)
            let drawn = path.trimmedPath(from: 0, to: t)

            let hot = selected.map { $0 == e.a || $0 == e.b } ?? false
            let ca = Self.color(for: nodes[e.a].type)
            let cb = Self.color(for: nodes[e.b].type)

            if hot {
                // 高亮连线：两端颜色的渐变
                ctx.stroke(drawn,
                           with: .linearGradient(Gradient(colors: [ca, cb]),
                                                 startPoint: a, endPoint: b),
                           style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                // 再叠一层流动的白色虚线 —— 像信息在链路上跑
                ctx.stroke(drawn, with: .color(.white.opacity(0.5)),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round,
                                              dash: [4, 9], dashPhase: CGFloat(-now * 26)))
            } else {
                let alpha = (hasSelection ? 0.07 : 0.20) * appear
                ctx.stroke(drawn,
                           with: .linearGradient(
                                Gradient(colors: [ca.opacity(alpha), cb.opacity(alpha)]),
                                startPoint: a, endPoint: b),
                           style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
        }

        // ---------- 节点 ----------
        for (i, n) in nodes.enumerated() {
            let t = min(1, max(0, (appear - Double(i) * 0.02) / 0.6))
            guard t > 0 else { continue }
            let eased = 1 - pow(1 - t, 3)                 // easeOutCubic

            let isSel = selected == i
            let r = n.radius * (0.45 + 0.55 * eased) * (isSel ? 1.15 : 1)
            let c = Self.color(for: n.type)
            let rect = CGRect(x: n.position.x - r, y: n.position.y - r,
                              width: r * 2, height: r * 2)

            if isSel {
                // 呼吸光晕
                ctx.fill(Path(ellipseIn: rect.insetBy(dx: -13 * pulse, dy: -13 * pulse)),
                         with: .color(c.opacity(0.15)))
            }
            // 底色 + 投影，让圆点浮起来
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 2))
                layer.fill(Path(ellipseIn: rect), with: .color(c.opacity(eased)))
            }
            // 左上角一小块高光 —— 变成球而不是色片
            if r > 5 {
                ctx.fill(Path(ellipseIn: rect.insetBy(dx: r * 0.30, dy: r * 0.30)
                                                .offsetBy(dx: -r * 0.20, dy: -r * 0.22)),
                         with: .color(.white.opacity(0.30 * eased)))
            }
            ctx.stroke(Path(ellipseIn: rect),
                       with: .color(.white.opacity(isSel ? 1 : 0.88)),
                       lineWidth: isSel ? 2.4 : 1.3)
        }

        // ---------- 标签 ----------
        for l in labels {
            let t = min(1, max(0, (appear - Double(l.index) * 0.02) / 0.6))
            guard t > 0 else { continue }
            let isSel = selected == l.index
            // 选中时只保留"它自己 + 直接相连的那些"标签，其余压暗
            let connected: Bool
            if let s = selected {
                connected = isSel || edges.contains {
                    ($0.a == s && $0.b == l.index) || ($0.b == s && $0.a == l.index)
                }
            } else {
                connected = true
            }
            let alpha = t * (connected ? 1 : 0.28)
            let strong = isSel || nodes[l.index].degree >= 3

            let text = Text(l.text)
                .font(.system(size: strong ? 12 : 11,
                              weight: isSel ? .bold : (strong ? .semibold : .medium)))
                .foregroundColor(isSel ? .primary : Color.primary.opacity(0.70))
            // 胶囊底 + 细描边，压在连线上也读得清；选中时描边转成主题色
            let bg = CGRect(x: l.rect.minX - 4, y: l.rect.minY - 2,
                            width: l.rect.width + 8, height: l.rect.height + 4)
            let pill = Path(roundedRect: bg, cornerRadius: bg.height / 2)
            ctx.fill(pill, with: .color(Color(.systemBackground).opacity(0.92 * alpha)))
            ctx.stroke(pill,
                       with: .color((isSel ? Theme.accent : Color.primary)
                                        .opacity((isSel ? 0.45 : 0.07) * alpha)),
                       lineWidth: isSel ? 1.4 : 1)
            ctx.opacity = alpha
            ctx.draw(text, at: CGPoint(x: l.rect.midX, y: l.rect.midY), anchor: .center)
            ctx.opacity = 1
        }
    }

    static func color(for type: PageType) -> Color {
        switch type {
        case .experience: return Theme.accent
        case .project:    return Color(red: 0.20, green: 0.62, blue: 0.86)
        case .role:       return Color(red: 0.36, green: 0.72, blue: 0.44)
        case .skill:      return Color(red: 0.90, green: 0.60, blue: 0.20)
        case .company:    return Color(red: 0.62, green: 0.42, blue: 0.85)
        case .person:     return Color(red: 0.88, green: 0.42, blue: 0.52)
        case .education:  return Color(red: 0.40, green: 0.55, blue: 0.95)
        case .strength:   return Color(red: 0.95, green: 0.72, blue: 0.24)
        case .note:       return Color.gray
        }
    }
}

// MARK: - 数据结构

struct GraphNode {
    var id: String
    var title: String
    var type: PageType
    var position: CGPoint
    var degree: Int
    /// 0 = 中心页，1 = 直接相连。中心画得更大，一眼分得清主次
    var hop: Int = 0

    /// 被引用越多越大；中心页再放大 1.5 倍
    var radius: CGFloat {
        let base = 9 + CGFloat(min(degree, 10)) * 1.9
        return hop == 0 ? base * 1.5 : base
    }
}

struct GraphEdge {
    var a: Int
    var b: Int
}

/// 一个已经算好位置、且**不和别人重叠**的标签
struct GraphLabel {
    var index: Int
    var text: String
    var rect: CGRect

    /// 贪心避让：先放节点正下方，撞了就往下挪，再撞就试上方。
    /// 现在还会**躲开别人的圆点**（原来只躲标签，文字经常压在点上）。
    /// 实在没地方就退回正下方 —— 宁可挤，也不让某个点没名字。
    static func pack(nodes: [GraphNode], in box: CGRect,
                     outwardFrom hub: CGPoint? = nil) -> [GraphLabel] {
        // 圆点本身也是障碍物
        let discs: [CGRect] = nodes.map { n in
            let r = n.radius
            return CGRect(x: n.position.x - r - 2, y: n.position.y - r - 2,
                          width: (r + 2) * 2, height: (r + 2) * 2)
        }

        var placed: [CGRect] = []
        var out: [GraphLabel] = []

        // 度数高的先放 —— 它们的标签更重要，优先占好位置
        let order = nodes.indices.sorted { nodes[$0].degree > nodes[$1].degree }

        for i in order {
            let n = nodes[i]
            let r = n.radius
            let strong = n.degree >= 3
            let fs: CGFloat = strong ? 12 : 11
            let w = max(32, CGFloat(n.title.count) * fs + 10)
            let h: CGFloat = fs + 6

            func find(avoidDiscs: Bool, limit: Int) -> CGRect? {
                for dir in [CGFloat(1), CGFloat(-1)] {
                    for step in 0..<limit {
                        let y = dir > 0
                            ? n.position.y + r + 4 + CGFloat(step) * (h + 2)
                            : n.position.y - r - 4 - h - CGFloat(step) * (h + 2)
                        var cand = CGRect(x: n.position.x - w / 2, y: y, width: w, height: h)
                        cand.origin.x = min(max(cand.origin.x, box.minX + 2), box.maxX - w - 2)
                        cand.origin.y = min(max(cand.origin.y, box.minY + 2), box.maxY - h - 2)
                        if placed.contains(where: { $0.intersects(cand.insetBy(dx: -3, dy: -2)) }) {
                            continue
                        }
                        if avoidDiscs,
                           discs.indices.contains(where: { $0 != i && discs[$0].intersects(cand) }) {
                            continue
                        }
                        return cand
                    }
                }
                return nil
            }

            // 局部图谱是环形的：先试"沿半径推到圆环外侧"，一圈看下来最清爽。
            // 中心页自己就在圆心，跳过这一步走下面的上下避让。
            func outward() -> CGRect? {
                guard let hub else { return nil }
                let dx = n.position.x - hub.x, dy = n.position.y - hub.y
                let d = hypot(dx, dy)
                guard d > 1 else { return nil }
                let ux = dx / d, uy = dy / d
                var cand = CGRect(x: n.position.x + ux * (r + 12) - w / 2,
                                  y: n.position.y + uy * (r + 12) - h / 2,
                                  width: w, height: h)
                cand.origin.x = min(max(cand.origin.x, box.minX + 2), box.maxX - w - 2)
                cand.origin.y = min(max(cand.origin.y, box.minY + 2), box.maxY - h - 2)
                if placed.contains(where: { $0.intersects(cand.insetBy(dx: -3, dy: -2)) }) { return nil }
                if discs.indices.contains(where: { $0 != i && discs[$0].intersects(cand) }) { return nil }
                return cand
            }

            let rect = outward()
                ?? find(avoidDiscs: true, limit: 9)
                ?? find(avoidDiscs: false, limit: 14)
                ?? CGRect(x: n.position.x - w / 2, y: n.position.y + r + 4, width: w, height: h)

            placed.append(rect)
            out.append(GraphLabel(index: i, text: n.title, rect: rect))
        }
        return out
    }
}

extension GraphLayout {
    /// 谁是这张图的"中心页"：**被引用最多**的那一页。
    /// 并列时取先出现的（列表本身按度数排过序），保证结果稳定。
    static func hubIndex(_ nodes: [GraphNode]) -> Int? {
        guard !nodes.isEmpty else { return nil }
        var best = 0
        for i in nodes.indices where nodes[i].degree > nodes[best].degree { best = i }
        return best
    }

    /// 布局画布的尺寸 —— **必须比屏幕大**。
    ///
    /// 50+ 个点全铺进一屏，只能把点画得很小、还互相压。
    /// 这里按"每个点分到一块边长 `cell` 的地盘"来放画布：点数越多画布越大，
    /// 点与点之间才留得出空隙，放大后名字看得清；想看全局再捏合缩小。
    ///
    /// - 长宽比跟随屏幕，拖动时不会觉得别扭
    /// - 至少是屏幕的 `minFactor` 倍，小图也留出余量
    static func canvasSize(nodeCount: Int, viewport: CGSize,
                           cell: CGFloat = 120, minFactor: CGFloat = 1.3) -> CGSize {
        let aspect = max(0.5, min(2.0, viewport.width / max(viewport.height, 1)))
        let needed = sqrt(CGFloat(max(nodeCount, 1)) * cell * cell * aspect)
        let width = max(viewport.width * minFactor, needed)
        return CGSize(width: width, height: max(viewport.height * minFactor, width / aspect))
    }
}

extension GraphLayout {
    /// 把模拟结果整体缩放/平移到带子里。
    ///
    /// 力导收敛后经常挤成一个团（**位置挤 ≠ 圆点会变小**，半径是固定的），
    /// 所以最后这一步做归一化：按包围盒等比放大到填满可用区域。
    /// 位置被拉开 2~3 倍之后，原本叠在一起的圆点自然就分开了。
    /// 两轴缩放比最多差 1.7 倍，避免把图拉得面目全非。
    static func fit(_ nodes: inout [GraphNode], into box: CGRect, padding: CGFloat = 24) {
        guard nodes.count > 1 else { return }
        let xs = nodes.map(\.position.x), ys = nodes.map(\.position.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return }

        let spanX = max(maxX - minX, 1)
        let spanY = max(maxY - minY, 1)
        let inner = box.insetBy(dx: padding, dy: padding)

        var sx = inner.width / spanX
        var sy = inner.height / spanY
        let ratio = max(sx, sy) / min(sx, sy)
        if ratio > 1.7 {
            if sx > sy { sy = sx / 1.7 } else { sx = sy / 1.7 }
        }

        let cx0 = (minX + maxX) / 2, cy0 = (minY + maxY) / 2
        for i in nodes.indices {
            nodes[i].position = CGPoint(
                x: inner.midX + (nodes[i].position.x - cx0) * sx,
                y: inner.midY + (nodes[i].position.y - cy0) * sy)
        }
    }
}

extension GraphLayout {
    /// 硬性去重叠：力导的"理想间距"是按面积均摊算的，
    /// 遇到半径 9~28 大小不一的圆点，仍然会叠成一片。
    /// 这里直接按「两圆半径之和 + 间隙」把挨太近的点推开。
    static func separate(_ nodes: inout [GraphNode], gap: CGFloat = 10,
                         in box: CGRect, iterations: Int = 160) {
        let n = nodes.count
        guard n > 1 else { return }
        let inner = box.insetBy(dx: 22, dy: 22)

        for _ in 0..<iterations {
            var moved = false
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let need = nodes[i].radius + nodes[j].radius + gap
                    var dx = nodes[i].position.x - nodes[j].position.x
                    var dy = nodes[i].position.y - nodes[j].position.y
                    var d = hypot(dx, dy)
                    if d >= need { continue }
                    if d < 0.01 { dx = 1; dy = 0; d = 1 }
                    let push = (need - d) / 2
                    let ux = dx / d, uy = dy / d
                    nodes[i].position.x += ux * push
                    nodes[i].position.y += uy * push
                    nodes[j].position.x -= ux * push
                    nodes[j].position.y -= uy * push
                    moved = true
                }
            }
            // 推开后别越出带子
            for i in 0..<n {
                nodes[i].position.x = min(max(nodes[i].position.x, inner.minX), inner.maxX)
                nodes[i].position.y = min(max(nodes[i].position.y, inner.minY), inner.maxY)
            }
            if !moved { break }
        }
    }
}

/// 图谱的「图坐标 ↔ 屏幕坐标」变换**只在这里定义一份**。
///
/// 绘制、命中测试、缩放手势三处都要用同一个变换；以前各写一套，
/// 改一处忘两处就会「点不准」「缩放不跟手」。
///
///     screen = offset + center + scale * (point - center)
enum GraphViewport {
    /// 图坐标 → 屏幕坐标
    static func screen(_ p: CGPoint, offset: CGSize, scale: CGFloat, center: CGPoint) -> CGPoint {
        CGPoint(x: offset.width + center.x + scale * (p.x - center.x),
                y: offset.height + center.y + scale * (p.y - center.y))
    }

    /// 屏幕坐标 → 图坐标（`screen` 的逆）
    static func graph(_ s: CGPoint, offset: CGSize, scale: CGFloat, center: CGPoint) -> CGPoint {
        let k = max(scale, 0.0001)
        return CGPoint(x: (s.x - center.x - offset.width) / k + center.x,
                       y: (s.y - center.y - offset.height) / k + center.y)
    }

    /// 以 `anchor` 为**不动点**缩放时的新偏移量。
    ///
    /// 令锚点下面的那个图坐标在缩放前后落在同一屏幕位置，解得：
    ///     newOffset = (anchor - center) * (1 - r) + startOffset * r,  r = newScale / startScale
    static func anchoredOffset(anchor: CGPoint, center: CGPoint,
                               startOffset: CGSize, startScale: CGFloat,
                               newScale: CGFloat) -> CGSize {
        let r = newScale / max(startScale, 0.0001)
        return CGSize(width: (anchor.x - center.x) * (1 - r) + startOffset.width * r,
                      height: (anchor.y - center.y) * (1 - r) + startOffset.height * r)
    }
}

/// 简化的 Fruchterman-Reingold：斥力推开、引力拉近、向心力兜底、退火收敛。
enum GraphLayout {
    static func simulate(_ nodes: inout [GraphNode], edges: [GraphEdge],
                         in box: CGRect, iterations: Int = 360) {
        let n = nodes.count
        guard n > 1 else {
            if n == 1 { nodes[0].position = CGPoint(x: box.midX, y: box.midY) }
            return
        }

        let area = Double(box.width * box.height)
        let k = sqrt(area / Double(n)) * 1.0        // 理想间距（比之前放宽一点，更透气）
        var disp = [CGPoint](repeating: .zero, count: n)
        var temp = Double(min(box.width, box.height)) * 0.20

        for _ in 0..<iterations {
            for i in 0..<n { disp[i] = .zero }

            for i in 0..<n {
                for j in (i + 1)..<n {
                    var dx = Double(nodes[i].position.x - nodes[j].position.x)
                    var dy = Double(nodes[i].position.y - nodes[j].position.y)
                    var d2 = dx*dx + dy*dy
                    if d2 < 0.01 {
                        dx = Double.random(in: -1...1); dy = Double.random(in: -1...1); d2 = 0.01
                    }
                    let d = sqrt(d2)
                    let f = (k * k) / d
                    let ux = dx / d, uy = dy / d
                    disp[i].x += CGFloat(ux * f); disp[i].y += CGFloat(uy * f)
                    disp[j].x -= CGFloat(ux * f); disp[j].y -= CGFloat(uy * f)
                }
            }

            for e in edges {
                var dx = Double(nodes[e.a].position.x - nodes[e.b].position.x)
                var dy = Double(nodes[e.a].position.y - nodes[e.b].position.y)
                var d2 = dx*dx + dy*dy
                if d2 < 0.01 { dx = 0.1; dy = 0.1; d2 = 0.02 }
                let d = sqrt(d2)
                let f = (d * d) / k
                let ux = dx / d, uy = dy / d
                disp[e.a].x -= CGFloat(ux * f); disp[e.a].y -= CGFloat(uy * f)
                disp[e.b].x += CGFloat(ux * f); disp[e.b].y += CGFloat(uy * f)
            }

            let cx = Double(box.midX), cy = Double(box.midY)
            for i in 0..<n {
                disp[i].x += CGFloat((cx - Double(nodes[i].position.x)) * 0.003)
                disp[i].y += CGFloat((cy - Double(nodes[i].position.y)) * 0.003)
            }

            for i in 0..<n {
                let len = hypot(Double(disp[i].x), Double(disp[i].y))
                let limited = min(len, temp)
                guard len > 0.0001 else { continue }
                let ux = Double(disp[i].x) / len, uy = Double(disp[i].y) / len
                var x = Double(nodes[i].position.x) + ux * limited
                var y = Double(nodes[i].position.y) + uy * limited
                // 夹在带子里，别钻到顶部信息条 / 底部详情卡底下
                x = min(max(x, Double(box.minX) + 26), Double(box.maxX) - 26)
                y = min(max(y, Double(box.minY) + 26), Double(box.maxY) - 26)
                nodes[i].position = CGPoint(x: x, y: y)
            }
            temp *= 0.974
        }
    }
}
