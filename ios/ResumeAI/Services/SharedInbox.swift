import Foundation

/// 分享扩展 → 主 App 的「收件箱」。
///
/// 两边通过 **App Group** 共享一个目录：
///   扩展把内容写进去就退出；主 App 下次启动时取出来解析、整理成 wiki 页面。
///
/// ⚠️ App Group 需要 entitlement。如果侧载工具的签名把它去掉了，
/// `containerURL` 会返回 nil —— 这里所有方法都会安全地变成空操作。
struct SharedInbox {

    static let appGroup = "group.com.example.resumeai"
    private static let manifestName = "pending.json"

    /// 一条待处理项：要么是纯文本，要么是已拷进来的文件
    struct Item: Codable {
        var id: String
        var kind: String        // "text" | "file"
        var text: String?
        var filename: String?
        var addedAt: Date
    }

    private var dir: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup)?
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    private var manifestURL: URL? { dir?.appendingPathComponent(Self.manifestName) }

    private func ensureDir() -> URL? {
        guard let dir else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 写（扩展侧）

    func queueText(_ text: String) {
        append(Item(id: UUID().uuidString, kind: "text", text: text, addedAt: Date()))
    }

    func queueFile(named name: String) {
        append(Item(id: UUID().uuidString, kind: "file", filename: name, addedAt: Date()))
    }

    /// 给文件分配一个目标路径（扩展负责把文件拷进去）
    func newFileURL(name: String?) -> URL? {
        guard let dir = ensureDir() else { return nil }
        let safe = (name?.isEmpty == false ? name! : "shared-\(UUID().uuidString)")
            .replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(safe)")
    }

    private func append(_ item: Item) {
        guard ensureDir() != nil, let url = manifestURL else { return }
        var list = readManifest()
        list.append(item)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url)
        }
    }

    // MARK: - 读 / 清（主 App 侧）

    func pending() -> [Item] { readManifest() }

    func fileURL(for item: Item) -> URL? {
        guard let dir, let name = item.filename else { return nil }
        return dir.appendingPathComponent(name)
    }

    /// 处理完就清空，避免重复导入
    func clear() {
        guard let dir else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files { try? FileManager.default.removeItem(at: f) }
    }

    private func readManifest() -> [Item] {
        guard let url = manifestURL, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Item].self, from: data)) ?? []
    }
}
