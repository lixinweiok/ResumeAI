import SwiftUI

/// 上传结果报告。
///
/// **每个文件都要有一行** —— 成功的说明用的哪种解析方式，失败的说明为什么。
/// 之前的做法是失败时只弹一句「这些文件都没读到内容」，用户完全不知道卡在哪。
struct ImportReportSheet: View {
    let results: [ImportItemResult]
    var summary: String?
    var onClose: () -> Void

    private var okCount: Int { results.filter(\.ok).count }
    private var failCount: Int { results.count - okCount }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let summary {
                        Text(summary)
                            .font(.system(size: 15, weight: .semibold))
                    }

                    HStack(spacing: 14) {
                        if okCount > 0 { badge("\(okCount) 个成功", .green, "checkmark.circle.fill") }
                        if failCount > 0 { badge("\(failCount) 个没读到", .orange, "exclamationmark.triangle.fill") }
                    }

                    VStack(spacing: 8) {
                        ForEach(results) { r in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(r.ok ? .green : .orange)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.filename)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .lineLimit(2)
                                    if r.ok {
                                        Text(r.method)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(r.reason)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.orange)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }

                    if failCount > 0 {
                        Text("提示：扫描件和图片会用手机自带的 OCR 识别；旧版 .doc/.ppt/.xls 请在 Office 或 WPS 里另存为新格式（.docx/.pptx/.xlsx）再上传。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("上传结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { onClose() }
                }
            }
        }
    }

    private func badge(_ text: String, _ color: Color, _ symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 12))
            Text(text).font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}
