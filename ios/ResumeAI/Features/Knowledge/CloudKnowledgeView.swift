import SwiftUI

/// 云端知识库 —— 展示用户在腾讯 ima 里的知识库内容。
///
/// 定位：**素材来源**。这里只读、只做导入；所有编辑都在本地知识库进行。
struct CloudKnowledgeView: View {
    @Binding var mode: KnowledgeMode

    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context

    @State private var items: [ImaKnowledgeItem] = []
    @State private var query = ""
    @State private var loading = false
    @State private var showConnect = false
    @State private var showKBPicker = false
    @State private var errorText: String?

    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    var body: some View {
        VStack(spacing: 0) {
            if !state.imaConnected {
                notConnected
            } else {
                // 搜索框在最上面、导入按钮固定在最下面，中间留给内容列表
                searchBar
                kbBar
                content
                importAllBar
            }
        }
            .background(Color(.systemGroupedBackground))
            .sheet(isPresented: $showConnect) { ConnectImaView() }
            .sheet(isPresented: $showKBPicker) { kbPicker }
            .task { await reloadIfNeeded() }
            .refreshable { await load() }
    }

    // MARK: - 未连接

    private var notConnected: some View {
        VStack(spacing: Theme.Space.lg) {
            Spacer()
            Image(systemName: "icloud.slash")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tertiary)
            VStack(spacing: Theme.Space.sm) {
                Text("还没有连接 ima")
                    .font(.system(size: Theme.Text.title, weight: .semibold))
                Text("云端知识库就是你在腾讯 ima 里的内容。\n连接后可以浏览、并一键导入到本地知识库。")
                    .font(.system(size: Theme.Text.callout))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }
            Button { showConnect = true } label: {
                Label("连接 ima 知识库", systemImage: "link")
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, 48)
            .padding(.top, Theme.Space.sm)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 知识库信息

    private var kbBar: some View {
        HStack(spacing: Theme.Space.md) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 16))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.selectedKB?.name ?? "未选择知识库")
                    .font(.system(size: Theme.Text.headline, weight: .medium))
                    .lineLimit(1)
                Text("腾讯 ima · 云端")
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("切换") { showKBPicker = true }
                .font(.system(size: Theme.Text.callout, weight: .medium))
                .foregroundStyle(Theme.accent)
        }
        .padding(Theme.Space.lg)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .padding(.horizontal, Theme.Space.lg)
        .padding(.top, Theme.Space.sm)
    }

    private var searchBar: some View {
        HStack(spacing: Theme.Space.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索云端内容", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onSubmit { Task { await load() } }
            if !query.isEmpty {
                Button { query = ""; Task { await load() } } label: {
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

    private var importAllBar: some View {
        Button {
            Task { await importAll() }
        } label: {
            HStack(spacing: Theme.Space.sm) {
                if loading && state.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 15))
                }
                Text("把这些素材导入到本地知识库")
                    .font(.system(size: Theme.Text.headline, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(.vertical, Theme.Space.md + 1)
            .frame(maxWidth: .infinity)
            .background(Theme.accent)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.Space.lg)
        .padding(.bottom, Theme.Space.md)
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
        if loading && items.isEmpty {
            Spacer()
            ProgressView("正在读取 ima…")
            Spacer()
        } else if let e = errorText {
            Spacer()
            VStack(spacing: Theme.Space.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30)).foregroundStyle(.orange)
                Text(e).font(.system(size: Theme.Text.footnote)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 32)
                Button("重试") { Task { await load() } }
                    .font(.system(size: Theme.Text.callout, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            Spacer()
        } else if items.isEmpty {
            Spacer()
            VStack(spacing: Theme.Space.md) {
                Image(systemName: "tray")
                    .font(.system(size: 36, weight: .light)).foregroundStyle(.tertiary)
                Text("这个知识库里还没有内容")
                    .font(.system(size: Theme.Text.callout)).foregroundStyle(.secondary)
            }
            Spacer()
        } else {
            ScrollView {
                LazyVStack(spacing: Theme.Space.md) {
                    ForEach(items) { item in
                        itemRow(item)
                    }
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.xxl)
            }
        }
    }

    private func itemRow(_ item: ImaKnowledgeItem) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: icon(for: item.mediaType ?? 0))
                .font(.system(size: 15))
                .foregroundStyle(Theme.accent)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: Theme.Text.headline))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(typeName(item.mediaType ?? 0))
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))
    }

    private func icon(for t: Int) -> String {
        switch t {
        case 1:  return "doc.text"
        case 3:  return "text.alignleft"
        case 9:  return "photo"
        case 11: return "note.text"
        case 15: return "waveform"
        default: return "doc"
        }
    }

    private func typeName(_ t: Int) -> String {
        switch t {
        case 1:  return "文档"
        case 3:  return "网页 / 文本"
        case 9:  return "图片"
        case 11: return "笔记"
        case 15: return "音频"
        default: return "其他"
        }
    }

    // MARK: - 知识库选择

    private var kbPicker: some View {
        NavigationStack {
            List(state.knowledgeBases) { kb in
                Button {
                    state.selectedKB = kb
                    showKBPicker = false
                    Task { await load() }
                } label: {
                    HStack {
                        Text(kb.name)
                        Spacer()
                        if state.selectedKB?.id == kb.id {
                            Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
            .navigationTitle("选择知识库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { showKBPicker = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新") { Task { await state.refreshKnowledgeBases() } }
                }
            }
        }
    }

    // MARK: - 数据

    private func reloadIfNeeded() async {
        guard state.imaConnected else { return }
        if state.knowledgeBases.isEmpty { await state.refreshKnowledgeBases() }
        if items.isEmpty { await load() }
    }

    private func load() async {
        loading = true; errorText = nil
        defer { loading = false }
        guard let kb = state.selectedKB else {
            errorText = "没有选中任何知识库。点「切换」选一个。"
            return
        }
        do {
            let q = query.trimmingCharacters(in: .whitespaces)
            items = q.isEmpty
                ? try await ImaClient.shared.browse(knowledgeBaseId: kb.id)
                : try await ImaClient.shared.search(knowledgeBaseId: kb.id, query: q)
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// 把云端素材导入到本地知识库（复用和上传文件完全相同的链路）
    private func importAll() async {
        let briefs = (try? store.existingPageBriefs()) ?? []
        guard let resp = await state.buildWikiDrafts(maxItems: 8, existingPages: briefs) else {
            errorText = state.errorMessage ?? "没能整理出内容"
            return
        }
        do {
            let r = try store.apply(drafts: resp.pages)
            var msg = "已导入并新建 \(r.created) 页"
            if r.merged > 0 { msg += " · 并入已有 \(r.merged) 页" }
            if r.links > 0 { msg += " · 自动建链 \(r.links) 条" }
            state.toast = msg
            mode = .local          // 导完切回本地看结果
        } catch {
            errorText = "落库失败：\(error.localizedDescription)"
        }
    }
}
