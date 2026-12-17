import SwiftUI
import SwiftData

/// 标签浏览：按标签筛选页面。
///
/// 参考 Obsidian 的 tag pane —— 上面是标签云（带计数），选中后下面是该标签下的页面。
struct TagBrowserView: View {
    @Binding var path: [WikiPage]

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var pages: [WikiPage]

    @State private var selected: String?
    @State private var query = ""

    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    /// 标签 → 页面数
    private var tagCounts: [(tag: String, count: Int)] {
        var m: [String: Int] = [:]
        for p in pages { for t in p.tags { m[t, default: 0] += 1 } }
        return m.map { (tag: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.tag < $1.tag : $0.count > $1.count }
    }

    private var shownTags: [(tag: String, count: Int)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return tagCounts }
        return tagCounts.filter { $0.tag.lowercased().contains(q) }
    }

    private var pagesForSelected: [WikiPage] {
        guard let s = selected else { return [] }
        return pages.filter { $0.tags.contains(s) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if tagCounts.isEmpty {
                    emptyState
                } else {
                    searchBar
                    tagCloud
                    Divider().padding(.top, 4)

                    if let s = selected {
                        HStack(spacing: Theme.Space.sm) {
                            Text("#\(s)").font(.system(size: Theme.Text.headline, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                            Text("\(pagesForSelected.count) 页")
                                .font(.system(size: Theme.Text.footnote)).foregroundStyle(.secondary)
                            Spacer()
                            Button("取消筛选") { selected = nil }
                                .font(.system(size: Theme.Text.footnote, weight: .medium))
                        }
                        .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.md)

                        ScrollView {
                            LazyVStack(spacing: Theme.Space.md) {
                                ForEach(pagesForSelected) { p in
                                    NavigationLink(value: p) {
                                        compactRow(p)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, Theme.Space.lg).padding(.bottom, Theme.Space.xxl)
                        }
                    } else {
                        Spacer()
                        Text("选一个标签看看")
                            .font(.system(size: Theme.Text.callout)).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("标签")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: WikiPage.self) { p in
                PageReaderView(page: p, path: $path)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: Theme.Space.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索标签", text: $query)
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
        .padding(.horizontal, Theme.Space.lg).padding(.vertical, Theme.Space.md)
    }

    private var tagCloud: some View {
        ScrollView {
            FlowRow(spacing: Theme.Space.sm) {
                ForEach(shownTags, id: \.tag) { item in
                    Button {
                        selected = (selected == item.tag) ? nil : item.tag
                    } label: {
                        HStack(spacing: 5) {
                            Text("#\(item.tag)")
                                .font(.system(size: Theme.Text.callout, weight: .medium))
                            Text("\(item.count)")
                                .font(.system(size: Theme.Text.caption))
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.55))
                                .clipShape(Capsule())
                        }
                        .foregroundStyle(selected == item.tag ? .white : Theme.accent)
                        .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm)
                        .background(selected == item.tag ? Theme.accent : Theme.accentSoft)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.bottom, Theme.Space.md)
        }
        .frame(maxHeight: 220)
    }

    /// 紧凑行 —— 和知识库首页一致：标题 + 一行摘要
    private func compactRow(_ p: WikiPage) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: p.type.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 18)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 4) {
                Text(p.title)
                    .font(.system(size: Theme.Text.headline, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                let excerpt = p.excerpt
                if !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.system(size: Theme.Text.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Theme.Space.sm)

            let n = (try? store.backlinks(for: p).count) ?? 0
            if n > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.turn.up.left")
                    Text("\(n)")
                }
                .font(.system(size: Theme.Text.caption))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md + 2)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.insetRadius, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.md) {
            Spacer()
            Image(systemName: "number")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("还没有标签")
                .font(.system(size: Theme.Text.headline, weight: .semibold))
            Text("给页面打上标签后，这里可以按标签筛选")
                .font(.system(size: Theme.Text.footnote))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
