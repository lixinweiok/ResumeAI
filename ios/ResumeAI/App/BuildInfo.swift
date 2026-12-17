import Foundation

/// 构建标识 —— 用来确认手机上装的到底是哪一版。
///
/// 之前排查「上传不了」时来回好几轮，根本原因就是**两边看到的不是同一个包**，
/// 却谁都没意识到。有了这个，打开设置就能一眼确认。
enum BuildInfo {

    /// 语义版本（人工维护）
    static let version = "0.1.0"

    /// 可执行文件的构建时间 —— **自动读取，不会忘记更新**
    static var builtAt: String {
        guard let exe = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: exe.path),
              let date = attrs[.modificationDate] as? Date else { return "未知" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    /// 展示用的一行：`0.1.0 · 构建于 09-19 16:20`
    static var display: String { "\(version) · 构建于 \(builtAt)" }
}
