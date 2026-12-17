import SwiftUI

struct RootView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            // 首页就是访谈官本体 —— 打开 App 直接能聊，素材入口在对话框里
            InterviewView(embedded: true)
                .tabItem { Label("AI 访谈官", systemImage: "bubble.left.and.bubble.right") }
                .tag(0)

            KnowledgeTabView()
                .tabItem { Label("知识库", systemImage: "books.vertical") }
                .tag(1)

            GenerateView()
                .tabItem { Label("简历", systemImage: "doc.text") }
                .tag(2)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .overlay {
            if state.busy {
                BusyOverlay(text: state.busyText)
            }
        }
        .alert("出问题了", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.82))
                    .clipShape(Capsule())
                    .padding(.bottom, 90)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        withAnimation { state.toast = nil }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.toast)
        .materialImport()
        .onChange(of: state.initialTab) { _, v in tab = v }
        .onChange(of: state.requestedTab) { _, v in
            guard let v else { return }
            tab = v
            state.requestedTab = nil
        }
        .onAppear {
            tab = state.initialTab
            consumeDevHooks()
        }
        .onChange(of: state.devSeedKnowledge) { _, _ in consumeDevHooks() }
    }

    /// 开发验收：灌示例知识库
    private func consumeDevHooks() {
        if state.devSeedKnowledge {
            state.devSeedKnowledge = false
            try? KnowledgeStore(context: context).seedDemoIfEmpty()
        }
        // 开发验收：反复切 tab，验证首页不会重复请求下一题
        if ProcessInfo.processInfo.arguments.contains("-tabSwitchTest") {
            Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)   // 等首次加载完
                for _ in 0..<3 {
                    state.initialTab = 1
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    state.initialTab = 0
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
                NSLog("TAB_TEST 切了 3 个来回，请求下一题次数=%d", state.interviewLoadCount)
            }
        }
    }
}
