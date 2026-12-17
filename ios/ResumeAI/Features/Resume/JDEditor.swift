import SwiftUI

/// 岗位 JD 的输入区。
///
/// **上传优先、输入为辅**（用户明确要求）：
/// - 一个大号「上传 JD 截图」按钮，**从相册选图**（不是文件选择器），本机 OCR 认字填进来
/// - 文本框退居其次，只想粘贴时才用
///
/// 走的是**端侧 OCR** —— 和上传素材那条链路同一个 `LocalDocumentParser`。
/// 招聘网站的截图不离开手机，也不需要后端有视觉模型。
///
/// ⚠️ 相册选图用 `PhotoLibraryPicker`（`UIImagePickerController`），
/// 不用 `PhotosPicker`：后者会引入 `PhotosUI` 框架依赖，LiveContainer dlopen 加载时多一个失败点。
struct JDEditor: View {

    @Binding var text: String
    var minHeight: CGFloat = 130

    @State private var showAlbum = false
    @State private var recognizing = false
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("岗位 JD（可留空，填了匹配更准）")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            // —— 主操作：大号上传按钮，占一整行 ——
            Button {
                showAlbum = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 22, weight: .semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上传 JD 截图")
                            .font(.system(size: 16, weight: .semibold))
                        Text("从相册选一张，自动识别文字填进来")
                            .font(.system(size: 12))
                            .opacity(0.85)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .opacity(0.7)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(recognizing)

            if recognizing {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("正在识别截图…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }

            // —— 次要：文字输入框 ——
            TextEditor(text: $text)
                .frame(minHeight: minHeight)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let note {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showAlbum) {
            PhotoLibraryPicker { img in
                recognize(img)
            }
            .ignoresSafeArea()
        }
    }

    /// 相册选图 → 转成 JPEG → 本机 OCR → 追加进文本框（不覆盖已粘贴的内容）
    private func recognize(_ img: UIImage) {
        recognizing = true
        note = nil

        guard let data = img.jpegData(compressionQuality: 0.9) else {
            recognizing = false
            note = "这张图读不出来，换一张试试"
            return
        }

        // OCR 放到后台，别把主线程卡住（否则识别转圈都不带动）
        Task.detached(priority: .userInitiated) {
            let result: Result<String, Error>
            do {
                let out = try LocalDocumentParser.extract(filename: "jd.jpg", data: data)
                result = .success(out.text)
            } catch {
                result = .failure(error)
            }

            await MainActor.run {
                recognizing = false
                switch result {
                case .failure(let e):
                    note = "识别失败：\(e.localizedDescription)"
                case .success(let raw):
                    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else {
                        note = "这张图里没认出文字。换一张更清晰、字更大的截图试试。"
                        return
                    }
                    // **追加**而不是覆盖 —— 用户可能已经粘了一段 JD，不能给他冲掉
                    let existing = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    text = existing.isEmpty ? t : existing + "\n" + t
                    note = "已从截图认出 \(t.count) 个字，可以直接改。"
                }
            }
        }
    }
}
