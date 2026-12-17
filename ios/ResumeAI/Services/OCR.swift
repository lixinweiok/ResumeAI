import Foundation
import Vision
import UIKit
import PDFKit

/// 系统原生 OCR（Vision 框架）。
///
/// 零第三方依赖、完全离线、支持简体中文 —— 用来处理扫描件、拍照文档、图片。
/// 这是"本地解析"能补上的最大一块盲区。
enum OCR {

    /// 一次最多识别多少页/张，避免用户等太久
    static let maxPages = 40

    /// 图片最长边超过这个值先降采样（Vision 对超大图会明显变慢）
    private static let maxDimension: CGFloat = 2600

    struct Result {
        var text: String
        var pages: Int
    }

    /// 识别单张图片
    static func recognize(image: UIImage) throws -> String {
        guard let cg = normalizedCGImage(image) else {
            throw LocalDocumentParser.ParseError.unsupported("图片（无法解码）")
        }
        return try recognize(cgImage: cg)
    }

    static func recognize(cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        if #available(iOS 16.0, *) {
            request.revision = VNRecognizeTextRequestRevision3
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        // 按位置排序，尽量还原阅读顺序（先上后下，同一行先左后右）
        let sorted = observations.sorted { a, b in
            let ay = a.boundingBox.midY, by = b.boundingBox.midY
            if abs(ay - by) > 0.01 { return ay > by }      // Vision 的 y 轴朝上
            return a.boundingBox.minX < b.boundingBox.minX
        }
        let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    /// 对整份 PDF 逐页 OCR（用于扫描件 PDF）
    static func recognizePDF(_ data: Data, limit: Int = maxPages) throws -> Result {
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            throw LocalDocumentParser.ParseError.unsupported("pdf（文件损坏或加密）")
        }
        let total = min(doc.pageCount, limit)
        var parts: [String] = []

        for i in 0..<total {
            guard let page = doc.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 1, bounds.height > 1 else { continue }

            // 以 2 倍分辨率渲染，太小的图 OCR 会掉字
            let scale: CGFloat = 2.0
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let image = page.thumbnail(of: size, for: .mediaBox)

            if let text = try? recognize(image: image),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append("【第 \(i + 1) 页】\n\(text)")
            }
        }

        if doc.pageCount > limit {
            parts.append("…（共 \(doc.pageCount) 页，只识别了前 \(limit) 页）")
        }
        return Result(text: parts.joined(separator: "\n\n"), pages: total)
    }

    // MARK: - 工具

    private static func normalizedCGImage(_ image: UIImage) -> CGImage? {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let longest = max(w, h)
        if longest <= maxDimension { return image.cgImage }

        let ratio = maxDimension / longest
        let newSize = CGSize(width: w * ratio, height: h * ratio)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        let resized = UIGraphicsImageRenderer(size: newSize, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.cgImage
    }
}
