import Foundation
import UniformTypeIdentifiers

/// 本地文件导入：从「文件」App / iCloud / 微信分享过来的文件里读数据。
///
/// 注意：`fileImporter` 给的 URL 是**安全作用域**的，必须
/// `startAccessingSecurityScopedResource()` 之后才能读，否则会拿到空数据。
enum FileImporter {

    /// 允许选择的类型。包含 Office 三件套（它们的 UTType 名字很长，用字符串兜底）。
    /// 允许选择的类型。
    ///
    /// ⚠️ 这里**故意包含 `.item`（任意文件）**：
    /// 如果只允许我们支持的格式，用户手里是 `.doc` 时会发现「选都选不到」，
    /// 完全不知道发生了什么。允许选中、然后明确告诉他「这是旧格式，请另存为 .docx」，
    /// 体验远好于一个无声的空列表。
    static var allowedTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .text, .image, .spreadsheet,
                               .presentation, .rtf, .html, .commaSeparatedText,
                               .json, .xml]
        let byExtension = ["docx", "xlsx", "pptx", "doc", "xls", "ppt"]
        for ext in byExtension {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        types.append(.item)      // 兜底：任何文件都能选，选完给明确原因
        return types
    }

    /// 两端都读不了的格式 —— 直接给结论，别白跑一次后端
    static let definitelyUnsupported: [String: String] = [
        "doc": "这是旧版 .doc 格式（97-2003），手机上读不了。请在 Word 或 WPS 里「另存为」.docx 再上传",
        "ppt": "这是旧版 .ppt 格式（97-2003），手机上读不了。请在 PowerPoint 或 WPS 里「另存为」.pptx 再上传",
        "xls": "这是旧版 .xls 格式（97-2003），手机上读不了。请在 Excel 或 WPS 里「另存为」.xlsx 再上传",
        "pages": "苹果 Pages 格式暂不支持。请导出为 PDF 或 .docx 再上传",
        "key":   "苹果 Keynote 格式暂不支持。请导出为 PDF 或 .pptx 再上传",
        "numbers": "苹果 Numbers 格式暂不支持。请导出为 PDF 或 .xlsx 再上传",
        "mp3": "暂不支持音频。可以先把口述整理成文字再上传",
        "m4a": "暂不支持音频。可以先把口述整理成文字再上传",
        "wav": "暂不支持音频。可以先把口述整理成文字再上传",
        "mp4": "暂不支持视频。可以先把里面的文字整理成文档再上传",
        "mov": "暂不支持视频。可以先把里面的文字整理成文档再上传",
    ]

    static func unsupportedReason(for filename: String) -> String? {
        let ext = filename.components(separatedBy: ".").last?.lowercased() ?? ""
        return definitelyUnsupported[ext]
    }

    struct Loaded {
        var filename: String
        var data: Data
    }

    /// `Result` 的失败类型必须实现 Error，所以包一层
    struct ImportFailure: Error {
        var message: String
        var errorDescription: String? { message }
    }

    /// 读出文件内容（处理安全作用域）
    static func load(_ url: URL, maxBytes: Int = 40 * 1024 * 1024) -> Result<Loaded, ImportFailure> {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard !data.isEmpty else { return .failure(ImportFailure(message: "文件是空的")) }
            guard data.count <= maxBytes else {
                return .failure(ImportFailure(message: "文件超过 \(maxBytes / 1024 / 1024)MB，太大了"))
            }
            return .success(Loaded(filename: name, data: data))
        } catch {
            return .failure(ImportFailure(message: error.localizedDescription))
        }
    }
}
