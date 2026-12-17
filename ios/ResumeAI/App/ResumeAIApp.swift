import SwiftUI
import SwiftData

@main
struct ResumeAIApp: App {
    @StateObject private var state = AppState()

    /// 本地知识库（SwiftData）。
    /// 存储模式由 `KnowledgeStoreConfig` 决定：现在本机，拿到开发者账号后一行切到 iCloud。
    let container: ModelContainer = {
        do {
            return try KnowledgeStoreConfig.makeContainer()
        } catch {
            fatalError("知识库容器初始化失败：\(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .tint(Theme.accent)
                .task { await state.bootstrap() }
        }
        .modelContainer(container)
    }
}
