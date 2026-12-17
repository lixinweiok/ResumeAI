import SwiftUI
import SwiftData

/// 标题相似时的确认弹窗。
///
/// 页面已经**照常建好了**（内容不会丢），这里只问「要不要把它并进已有那一页」：
///   · 合并 → 内容并过去，删掉刚建的新页
///   · 分开 → 保持两页（「会员体系重构」和「会员体系重构二期」就属于这种）
struct SimilarTitleSheet: View {
    let candidates: [KnowledgeStore.SimilarCandidate]
    var onDone: () -> Void

    @Environment(\.modelContext) private var context
    private var store: KnowledgeStore { KnowledgeStore(context: context) }

    @State private var handled: Set<String> = []
    @State private var mergedCount = 0

    private var remaining: [KnowledgeStore.SimilarCandidate] {
        candidates.filter { !handled.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if remaining.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 38)).foregroundStyle(Theme.success)
                            Text("处理完了").font(.system(size: 16, weight: .semibold))
                            if mergedCount > 0 {
                                Text("合并了 \(mergedCount) 组")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    } else {
                        Text("这些新页面和已有的很像，要我合并过去吗？")
                            .font(.system(size: 14, weight: .medium))
                        Text("内容都已经存下来了，这里只是决定**放一页还是分两页**。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        ForEach(remaining) { c in
                            card(c)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("看起来有点重复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(remaining.isEmpty ? "完成" : "全部保持分开") {
                        onDone()
                    }
                }
            }
        }
    }

    private func card(_ c: KnowledgeStore.SimilarCandidate) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 7) {
                    row("新页面", c.draft.title, Theme.accent)
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 10)).foregroundStyle(.tertiary)
                        Text("和下面这一页很像").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    row("已有", c.existing.title, .secondary)
                }

                HStack(spacing: 9) {
                    Button {
                        do {
                            try store.mergeDraft(c.draft, into: c.existing)
                            // 合并后把刚建的那个重复页删掉
                            if let dup = try? store.page(named: c.draft.title) {
                                try store.delete(dup)
                            }
                            mergedCount += 1
                            handled.insert(c.id)
                        } catch { handled.insert(c.id) }
                    } label: {
                        Text("合并过去").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderless)

                    Spacer()

                    Button {
                        handled.insert(c.id)          // 什么都不做 = 保持两页
                    } label: {
                        Text("保持分开").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.top, 2)
            }
        }
        .cardShadow()
    }

    private func row(_ label: String, _ title: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
