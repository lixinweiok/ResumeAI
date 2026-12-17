import Foundation
import PDFKit
import Compression
import UIKit

/// 在**手机本地**把原始文件解析成纯文本 —— 文件不出设备。
///
/// 覆盖：
///   · PDF                → PDFKit（iOS 原生）
///   · html / htm         → NSAttributedString（iOS 原生）
///   · txt / md / csv / json / log → 直接解码（utf-8 / gb18030 / utf-16）
///   · docx / pptx / xlsx → ZIP + XML（自己解，见下面的 MiniZip）
///
/// 解析不了就抛 `Unsupported`，由上层决定是否回退到后端。
enum LocalDocumentParser {

    enum ParseError: LocalizedError {
        case unsupported(String)
        case empty(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let s): return "手机上解析不了 \\(s)"
            case .empty(let s):       return s
            }
        }
    }

    static let supportedExtensions: Set<String> = [
        "pdf", "html", "htm", "txt", "md", "markdown", "csv", "json", "log",
        "docx", "pptx", "xlsx", "xml",
        // 图片走 OCR
        "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "bmp", "webp",
    ]

    static func canParse(_ filename: String) -> Bool {
        supportedExtensions.contains(ext(of: filename))
    }

    private static func ext(of name: String) -> String {
        let parts = name.lowercased().components(separatedBy: ".")
        return parts.count > 1 ? (parts.last ?? "") : ""
    }

    // MARK: - 入口

    /// 解析方式，用于给用户显示"这条是怎么读出来的"
    enum Method: String {
        case textLayer = "文本"
        case ocr       = "OCR 识别"
        case office    = "文档解析"
    }

    struct Outcome {
        var text: String
        var method: Method
    }

    static func extract(filename: String, data: Data,
                        mimeType: String = "") throws -> Outcome {
        let e = ext(of: filename)
        let likelyOCR = e == "pdf"
            || ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "bmp", "webp"].contains(e)
        let text = try extractText(filename: filename, data: data, mimeType: mimeType)

        // 判断到底走没走 OCR：图片必然是；PDF 看文字层厚不厚
        var method: Method = .office
        if e == "pdf" {
            method = isScannedLikely(data) ? .ocr : .textLayer
        } else if likelyOCR {
            method = .ocr
        } else if ["txt", "md", "markdown", "csv", "json", "log", "xml", "html", "htm"].contains(e) {
            method = .textLayer
        }
        return Outcome(text: text, method: method)
    }

    /// 粗略判断这个 PDF 是不是扫描件（文字层很薄）
    static func isScannedLikely(_ data: Data) -> Bool {
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else { return false }
        var chars = 0
        for i in 0..<doc.pageCount {
            chars += doc.page(at: i)?.string?.count ?? 0
        }
        return chars < 50 || chars / max(doc.pageCount, 1) < 20
    }

    static func extractText(filename: String, data: Data, mimeType: String = "") throws -> String {
        guard !data.isEmpty else { throw ParseError.empty("文件是空的") }
        let e = ext(of: filename)

        let text: String
        switch e {
        case "pdf":
            text = try pdf(data)
        case "html", "htm":
            text = try html(data)
        case "docx":
            text = try office(data, kind: .docx)
        case "pptx":
            text = try office(data, kind: .pptx)
        case "xlsx":
            text = try office(data, kind: .xlsx)
        case "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "bmp", "webp":
            text = try imageOCR(data)
        case "doc", "ppt", "xls":
            // 这几个是 97-2003 的二进制格式（OLE 复合文档），不是 ZIP，解不开
            throw ParseError.unsupported(
                "旧版 .\(e) 格式。请在 Word / WPS 里「另存为」新格式（.docx / .pptx / .xlsx）再上传")

        case "mp3", "m4a", "wav", "aac", "flac", "mp4", "mov", "avi", "mkv":
            throw ParseError.unsupported("暂不支持音频 / 视频。可以先把里面的文字整理成文档再上传")

        case "txt", "md", "markdown", "csv", "json", "log", "xml":
            text = try plainText(data)
        default:
            // 没有扩展名时靠 MIME 猜
            if mimeType.contains("pdf") { text = try pdf(data) }
            else if mimeType.contains("html") { text = try html(data) }
            else if data.starts(with: Array("%PDF-".utf8)) { text = try pdf(data) }
            else { text = try plainText(data) }
        }

        let cleaned = normalize(text)
        guard !cleaned.isEmpty else {
            throw ParseError.empty("解析出来是空的（可能是扫描件或纯图片）")
        }
        return String(cleaned.prefix(200_000))
    }

    // MARK: - 各格式

    private static func pdf(_ data: Data) throws -> String {
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            throw ParseError.unsupported("pdf（文件损坏或加密）")
        }
        var parts: [String] = []
        for i in 0..<doc.pageCount {
            if let t = doc.page(at: i)?.string, !t.isEmpty { parts.append(t) }
        }
        let textLayer = parts.joined(separator: "\n\n")

        // 文字层太薄 → 判定为扫描件 / 纯图片 PDF → 交给 OCR
        let perPage = textLayer.count / max(doc.pageCount, 1)
        if textLayer.count < 50 || perPage < 20 {
            if let ocr = try? OCR.recognizePDF(data) {
                let ocrText = normalize(ocr.text)
                // OCR 拿到更多内容才采用，否则保留原文字层
                if ocrText.count > textLayer.count { return ocrText }
            }
        }
        return textLayer
    }

    /// 图片 → OCR
    private static func imageOCR(_ data: Data) throws -> String {
        guard let image = UIImage(data: data) else {
            throw ParseError.unsupported("图片（无法解码）")
        }
        return try OCR.recognize(image: image)
    }

    private static func html(_ data: Data) throws -> String {
        let opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        if let attr = try? NSAttributedString(data: data, options: opts, documentAttributes: nil) {
            let s = attr.string
            if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        }
        // 退路：粗暴去标签
        return try plainText(data).replacingOccurrences(
            of: "<[^>]+>", with: " ", options: .regularExpression
        )
    }

    private static func plainText(_ data: Data) throws -> String {
        for enc in [String.Encoding.utf8, .init(rawValue: 0x8000_0006) /* gb18030 */,
                    .utf16, .isoLatin1] {
            if enc == .init(rawValue: 0x8000_0006) {
                let cf = CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
                if let s = String(data: data, encoding: String.Encoding(rawValue: cf)) { return s }
                continue
            }
            if let s = String(data: data, encoding: enc) { return s }
        }
        throw ParseError.unsupported("文本（编码识别不出来）")
    }

    private enum OfficeKind { case docx, pptx, xlsx }

    private static func office(_ data: Data, kind: OfficeKind) throws -> String {
        let entries: [String: Data]
        do {
            entries = try MiniZip.read(data)
        } catch {
            throw ParseError.unsupported("Office 文件（\\(error.localizedDescription)）")
        }

        switch kind {
        case .docx:
            guard let xml = entries["word/document.xml"] else {
                throw ParseError.unsupported("docx（缺少 document.xml）")
            }
            return xmlText(xml, textTags: ["w:t"], paragraphTags: ["w:p"])

        case .pptx:
            let slideKeys = entries.keys
                .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted { a, b in
                    let na = Int(a.filter(\.isNumber)) ?? 0
                    let nb = Int(b.filter(\.isNumber)) ?? 0
                    return na < nb
                }
            guard !slideKeys.isEmpty else { throw ParseError.unsupported("pptx（没找到幻灯片）") }
            var parts: [String] = []
            for (i, k) in slideKeys.enumerated() {
                let t = xmlText(entries[k]!, textTags: ["a:t"], paragraphTags: ["a:p"])
                if !t.isEmpty { parts.append("【第 \(i + 1) 页】\n\(t)") }
            }
            return parts.joined(separator: "\n\n")

        case .xlsx:
            return try xlsx(entries)
        }
    }

    // MARK: - XLSX（单元格级解析，兼容内联字符串与共享字符串表）

    private static func xlsx(_ entries: [String: Data]) throws -> String {
        // 共享字符串表（有的写入器不生成，用内联字符串代替）
        var shared: [String] = []
        if let sst = entries["xl/sharedStrings.xml"] {
            let p = SharedStringsExtractor()
            let parser = XMLParser(data: sst)
            parser.delegate = p
            parser.parse()
            shared = p.items
        }

        let sheetKeys = entries.keys
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted { a, b in
                (Int(a.filter(\.isNumber)) ?? 0) < (Int(b.filter(\.isNumber)) ?? 0)
            }
        guard !sheetKeys.isEmpty else { throw ParseError.unsupported("xlsx（没找到工作表）") }

        var parts: [String] = []
        for (i, key) in sheetKeys.enumerated() {
            let p = SheetExtractor(shared: shared)
            let parser = XMLParser(data: entries[key]!)
            parser.delegate = p
            parser.parse()
            let rows = p.rows.filter { !$0.isEmpty }
            if !rows.isEmpty {
                parts.append("【工作表 \(i + 1)】\n" + rows.map { $0.joined(separator: " | ") }
                    .joined(separator: "\n"))
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 按标签抓文本；paragraphTags 命中时插入换行
    private static func xmlText(_ data: Data, textTags: Set<String>,
                                paragraphTags: Set<String>) -> String {
        let p = SimpleXMLTextExtractor(textTags: textTags, paragraphTags: paragraphTags)
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.output
    }

    private static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        t = t.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - XML 文本抽取

private final class SimpleXMLTextExtractor: NSObject, XMLParserDelegate {
    let textTags: Set<String>
    let paragraphTags: Set<String>
    private(set) var output = ""
    private(set) var values: [String] = []
    private var inText = false
    private var buf = ""

    init(textTags: Set<String>, paragraphTags: Set<String>) {
        self.textTags = textTags
        self.paragraphTags = paragraphTags
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes: [String: String] = [:]) {
        let name = qName ?? elementName
        if textTags.contains(name) { inText = true; buf = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { buf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = qName ?? elementName
        if textTags.contains(name) {
            values.append(buf)
            output += buf
            inText = false
            buf = ""
        } else if paragraphTags.contains(name) {
            output += "\n"
        }
    }
}


// MARK: - XLSX 解析器

/// 共享字符串表：<si> 里的多个 <t> 要拼在一起
private final class SharedStringsExtractor: NSObject, XMLParserDelegate {
    private(set) var items: [String] = []
    private var inSI = false
    private var inT = false
    private var buf = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let n = qName ?? elementName
        if n == "si" { inSI = true; buf = "" }
        else if n == "t", inSI { inT = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { buf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let n = qName ?? elementName
        if n == "t" { inT = false }
        else if n == "si" {
            items.append(buf)
            inSI = false; buf = ""
        }
    }
}

/// 工作表：按行、按单元格取值
private final class SheetExtractor: NSObject, XMLParserDelegate {
    private(set) var rows: [[String]] = []
    let shared: [String]

    private var currentRow: [String] = []
    private var cellType = ""
    private var inValue = false
    private var inText = false
    private var buf = ""

    init(shared: [String]) { self.shared = shared }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let n = qName ?? elementName
        switch n {
        case "row":     currentRow = []
        case "c":       cellType = attributes["t"] ?? ""; buf = ""
        case "v":       inValue = true
        case "t":       inText = true
        default:        break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inText { buf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let n = qName ?? elementName
        switch n {
        case "v":
            inValue = false
            if cellType == "s", let idx = Int(buf), idx >= 0, idx < shared.count {
                currentRow.append(shared[idx])
            } else if !buf.isEmpty {
                currentRow.append(buf)
            }
            buf = ""
        case "t":
            inText = false
            // 内联字符串（inlineStr）走这里
            if cellType == "inlineStr", !buf.isEmpty {
                currentRow.append(buf)
                buf = ""
            }
        case "row":
            if !currentRow.isEmpty { rows.append(currentRow) }
        default:
            break
        }
    }
}
