import SwiftUI

/// 知识库的两种形态。
///
/// · **本地知识库**：我们自己的 wiki 页面（含关系图谱）。这是产品的本体。
/// · **云端知识库**：你在腾讯 ima 里的知识库。它是**素材来源**，导入后才会变成本地页面。
enum KnowledgeMode: String, CaseIterable {
    case local = "本地知识库"
    case cloud = "云端知识库"
}

/// 知识库 tab 的顶层。
///
/// ⚠️ **导航栏、标题、分段控件都由这一层持有**，两个子视图只提供内容。
/// 之前每个子视图各带一个 NavigationStack，切换时整个导航栏被销毁重建 ——
/// 标题会闪一下、大小还会跳（一个 .large 一个 .inline）。现在标题固定不动，只换内容。
struct KnowledgeTabView: View {
    @State private var mode: KnowledgeMode = .local
    @State private var path: [WikiPage] = []

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                KnowledgeModePicker(mode: $mode)

                switch mode {
                case .local:
                    LocalKnowledgeContent(path: $path)
                case .cloud:
                    CloudKnowledgeView(mode: $mode)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("知识库")
            // .large：根页面用大标题撑住版面。
            // 之前为了"两个子视图切换时标题不跳"改成了 .inline，
            // 但那是子视图各自带 NavigationStack 造成的问题 —— 现在导航栏由这一层独占，不会再有跳动。
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: WikiPage.self) { p in
                PageReaderView(page: p, path: $path)
            }
        }
        .onAppear {
            // 开发验收：直接打开云端那一侧
            if ProcessInfo.processInfo.arguments.contains("-kbCloud") { mode = .cloud }
        }
    }
}

/// 分段控件（固定在标题下方）
struct KnowledgeModePicker: View {
    @Binding var mode: KnowledgeMode

    var body: some View {
        Picker("", selection: $mode) {
            ForEach(KnowledgeMode.allCases, id: \.self) { m in
                Text(m.rawValue).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, Theme.Space.lg)
        .padding(.top, Theme.Space.sm)
        .padding(.bottom, Theme.Space.md)
    }
}
