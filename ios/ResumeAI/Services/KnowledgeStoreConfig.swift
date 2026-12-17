import Foundation
import SwiftData

/// 知识库存储配置 —— 本地 / iCloud 两种模式一键切换。
///
/// 为什么现在是本地模式：
///   CloudKit 同步需要在 Apple Developer 后台创建 iCloud 容器，
///   并给 App 签 `com.apple.developer.icloud-container-identifiers` 权限，
///   **这些都要求付费开发者账号**（99 美元/年）。
///
/// 账号到手后：把 `useCloudKit` 改成 `true`，再按《iCloud启用清单.md》走一遍即可，
/// **业务代码一行都不用改**（模型已经按 CloudKit 约束写好）。
enum KnowledgeStoreConfig {

    /// ⚠️ 拿到付费开发者账号后改成 true
    static let useCloudKit = false

    /// 要和 Apple Developer 后台创建的 iCloud 容器 ID 一致
    static let cloudKitContainerID = "iCloud.com.example.resumeai"

    static var schema: Schema {
        // 加 JobTarget 属于「新增模型」，SwiftData 的轻量迁移能自动处理，
        // 不需要写自定义迁移也不会清库。
        Schema([WikiPage.self, WikiLink.self, JobTarget.self])
    }

    /// 当前模式的中文说明（设置页展示用）
    static var modeLabel: String {
        useCloudKit ? "iCloud 同步（跨设备）" : "仅本机（未开启 iCloud）"
    }

    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = self.schema

        if inMemory {
            return try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
        }

        if useCloudKit {
            let config = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: false,
                cloudKitDatabase: .private(cloudKitContainerID)
            )
            return try ModelContainer(for: schema, configurations: [config])
        }

        // 本地模式：显式关掉 CloudKit，避免在没配好权限时启动崩溃
        let config = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }
}
