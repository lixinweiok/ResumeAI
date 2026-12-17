import SwiftUI
import PDFKit

/// 把 A4 的 PDF 一页一页显示成「白纸」。
///
/// 为什么预览要渲染 PDF 而不是直接用 SwiftUI 画一遍：
/// 用户要的是「真的能打印出来」的简历 —— 那 **PDF 才是真相**。
/// 屏幕上看的就是导出/打印的那一份，才叫所见即所得；
/// 用 SwiftUI 再画一遍的话，两边高度算法不可能完全一致，
/// 屏幕上刚好放下的内容打印时可能就溢出了。
struct ResumePageStack: View {

    /// A4 @72dpi —— 和 `PDFExporter.pageSize` 保持一致
    private static let aspect = CGSize(width: 595.2, height: 841.8)

    let data: Data
    /// 渲染完告诉调用方一共几页（用于显示「共 2 页」这类信息）
    var onPageCount: ((Int) -> Void)?

    @State private var images: [UIImage] = []

    var body: some View {
        VStack(spacing: 18) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(Self.aspect, contentMode: .fit)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 9, y: 4)
            }
        }
        .task(id: data) { await render() }
    }

    @MainActor
    private func render() async {
        guard let doc = PDFDocument(data: data) else {
            images = []
            onPageCount?(0)
            return
        }
        var out: [UIImage] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            // 渲染到 2 倍宽，保证在手机上放大看也清晰
            let target = CGSize(width: box.width * 2, height: box.height * 2)
            out.append(page.thumbnail(of: target, for: .mediaBox))
        }
        images = out
        onPageCount?(doc.pageCount)
    }
}

/// 导出成图片（发微信/贴简历平台用）。
/// 2 页时导出**两张**图，而不是拼成一张很长的图 —— 长图会被平台压缩得看不清。
enum ResumeImageExporter {
    static func makeImages(data: Data) -> [UIImage] {
        guard let doc = PDFDocument(data: data) else { return [] }
        return (0..<doc.pageCount).compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            let box = page.bounds(for: .mediaBox)
            return page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2),
                                  for: .mediaBox)
        }
    }
}
