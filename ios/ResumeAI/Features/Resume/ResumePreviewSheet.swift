import SwiftUI

/// 简历预览页：选样式 + 导出 PDF / JPG。
///
/// ⚠️ 这里展示的是**真正的 A4 PDF**（通过 `ResumePageStack` 逐页渲染），
/// 不是另画一遍 SwiftUI —— 屏幕上看到的、导出拿走的就是同一份东西。
///
/// 历史上这里曾经把 SwiftUI 渲成一条长图、再按 842pt **硬切**成页，
/// 那会把文字行直接切断，而且没有页码。现在统一走 `PDFExporter`，那条路已经删掉。
struct ResumePreviewSheet: View {
    let resume: Resume

    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var style: ResumeStyle = .saved
    @State private var pdf: PDFExporter.Output?
    @State private var pageCount = 0
    @State private var exporting = false
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    stylePicker

                    if let pdf {
                        ResumePageStack(data: pdf.data) { n in pageCount = n }
                            .padding(.horizontal, 16)

                        summaryLine(pdf)
                            .padding(.horizontal, 16)

                        if !pdf.dropped.isEmpty {
                            droppedNote(pdf)
                                .padding(.horizontal, 16)
                        }
                    } else {
                        ProgressView("正在排版…").padding(.vertical, 60)
                    }
                }
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("预览简历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // 「分享到微信」：走系统分享面板（微信在里面）。
                        // iOS **不允许** App 直接指定分享目标 —— 想真正一键直达微信，
                        // 得接微信开放平台 SDK（要 AppID + 审核），那是另一件事。
                        Button { export(kind: .pdf, shareTitle: "分享到微信") } label: {
                            Label("分享到微信", systemImage: "message")
                        }
                        Button { export(kind: .pdf, shareTitle: nil) } label: {
                            Label("导出 PDF", systemImage: "doc.richtext")
                        }
                        Button { export(kind: .jpg, shareTitle: nil) } label: {
                            Label("导出图片", systemImage: "photo")
                        }
                    } label: {
                        if exporting { ProgressView() } else { Image(systemName: "ellipsis.circle") }
                    }
                    .disabled(exporting || pdf == nil)
                }
            }
            .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .padding(.bottom, 24)
                        .task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            withAnimation { self.toast = nil }
                        }
                }
            }
            // 换样式只是重排 —— 不重新调模型、不重新取数据
            .task(id: style) { rebuild() }
        }
    }

    /// 样式选择器 —— 换样式不用重新生成，只是排版变了
    private var stylePicker: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("简历样式")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(ResumeStyle.allCases) { s in
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { style = s }
                            ResumeStyle.saved = s
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Image(systemName: s.symbol).font(.system(size: 11))
                                    Text(s.rawValue).font(.system(size: 13, weight: .semibold))
                                }
                                Text(s.blurb)
                                    .font(.system(size: 10))
                                    .foregroundStyle(style == s ? .white.opacity(0.8) : .secondary)
                            }
                            .foregroundStyle(style == s ? .white : .primary)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(style == s ? s.accent : Color(.secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // 两栏版式的已知代价：ATS 解析可能错乱。**不藏着**，选到就直说。
            if let note = style.atsNote {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                    Text(note)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Theme.warn)
                .padding(.horizontal, 16)
                .padding(.top, 2)
            }
        }
        .padding(.top, 10)
    }

    /// 「共 2 页 · A4 · 可直接打印」—— 让用户确信这版长度是收敛的
    private func summaryLine(_ pdf: PDFExporter.Output) -> some View {
        HStack(spacing: 8) {
            Image(systemName: pdf.pageCount > 1
                  ? "doc.on.doc" : "doc")
                .font(.system(size: 12))
                .foregroundStyle(Theme.accent)
            Text("共 \(pdf.pageCount) 页 · A4 · 可直接打印")
                .font(.system(size: 12, weight: .medium))
            Spacer()
        }
        .foregroundStyle(.secondary)
    }

    /// 因篇幅没放进简历的内容 —— **必须让用户看到**，不能静默丢弃
    private func droppedNote(_ pdf: PDFExporter.Output) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("因篇幅限制未放入（\(pdf.dropped.filter { $0.kind == .bullet }.count) 条）",
                  systemImage: "scissors")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.warn)
            ForEach(pdf.dropped.filter { $0.kind == .bullet }.prefix(6), id: \.id) { b in
                Text("· " + b.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if pdf.dropped.filter({ $0.kind == .bullet }).count > 6 {
                Text("…还有更多").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            Text("想都放进去：换「紧凑」样式，或减少这个求职目标下的素材。")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warn.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rebuild() {
        pdf = PDFExporter.makePDF(resume: resume, style: style, avatar: state.avatar)
    }

    // MARK: - 导出

    enum ExportKind { case pdf, jpg }

    /// - Parameter shareTitle: 非 nil 时在弹面板前先提示一句怎么走（如「选微信」）
    private func export(kind: ExportKind, shareTitle: String? = nil) {
        guard let pdf else { return }
        exporting = true
        defer { exporting = false }

        let name = "\(resume.profile.name.isEmpty ? "简历" : resume.profile.name)-\(resume.targetTitle)"
        let dir = FileManager.default.temporaryDirectory

        if shareTitle != nil {
            // iOS 不允许 App 指定分享目标，只能把面板弹出来让用户选微信 —— 直说，别让人以为坏了
            toast = "已生成 PDF，在面板里选「微信」即可"
        }

        switch kind {
        case .pdf:
            let url = dir.appendingPathComponent("\(name).pdf")
            do { try pdf.data.write(to: url) } catch { toast = "导出失败"; return }
            shareItems = [url]

        case .jpg:
            let images = ResumeImageExporter.makeImages(data: pdf.data)
            guard !images.isEmpty else { toast = "导出失败"; return }
            var urls: [URL] = []
            for (i, img) in images.enumerated() {
                guard let d = img.jpegData(compressionQuality: 0.92) else { continue }
                let suffix = images.count > 1 ? "-第\(i + 1)页" : ""
                let u = dir.appendingPathComponent("\(name)\(suffix).jpg")
                if (try? d.write(to: u)) != nil { urls.append(u) }
            }
            guard !urls.isEmpty else { toast = "导出失败"; return }
            shareItems = urls
        }
        showShare = true
    }
}
