import SwiftUI

/// 笔记选择器
/// - `.importMaterials`：多选，读出来抽成经历
/// - `.appendTarget`：单选，把简历追加到这篇笔记
struct NotePickerView: View {
    enum Mode {
        case importMaterials
        case appendTarget
    }

    let mode: Mode

    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var notes: [ImaNote] = []
    @State private var selected: Set<String> = []
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar

                if loading && notes.isEmpty {
                    Spacer()
                    ProgressView("正在读取笔记…")
                    Spacer()
                } else if notes.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "note.text")
                            .font(.system(size: 30))
                            .foregroundStyle(.tertiary)
                        Text(loaded ? "没有找到笔记" : "看看你的 ima 笔记")
                            .font(.system(size: 14, weight: .medium))
                        Text(loaded
                             ? "换个关键词试试"
                             : "这里会列出你 ima 里的笔记，选中的会被读成经历条目")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                    Spacer()
                } else {
                    List(notes) { note in
                        Button {
                            tap(note)
                        } label: {
                            row(note)
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }

                bottomBar
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(mode == .importMaterials ? "从笔记导入" : "选一篇笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await reload() }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索笔记标题或内容", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await reload() } }
            if !search.isEmpty {
                Button {
                    search = ""
                    Task { await reload() }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
            }
        }
        .font(.system(size: 14))
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func row(_ note: ImaNote) -> some View {
        HStack(spacing: 12) {
            Image(systemName: mode == .importMaterials
                  ? (selected.contains(note.noteId) ? "checkmark.circle.fill" : "circle")
                  : "doc.text")
                .font(.system(size: 18))
                .foregroundStyle(Theme.accent)

            VStack(alignment: .leading, spacing: 3) {
                Text(note.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if !note.summary.isEmpty {
                    Text(note.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !note.modifiedText.isEmpty {
                    Text(note.modifiedText)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                if mode == .importMaterials {
                    Text(selected.isEmpty ? "选几篇笔记" : "已选 \(selected.count) 篇")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let picked = notes.filter { selected.contains($0.noteId) }
                        dismiss()
                        Task { await state.syncFromNotes(picked) }
                    } label: {
                        Text("导入并抽取")
                    }
                    .buttonStyle(PrimaryButtonStyle(enabled: !selected.isEmpty))
                    .disabled(selected.isEmpty)
                    .frame(width: 150)
                } else {
                    Text("选中的笔记会追加一版简历")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func tap(_ note: ImaNote) {
        switch mode {
        case .importMaterials:
            if selected.contains(note.noteId) { selected.remove(note.noteId) }
            else { selected.insert(note.noteId) }
        case .appendTarget:
            dismiss()
            Task { await state.appendResumeToIma(noteId: note.noteId) }
        }
    }

    private func reload() async {
        loading = true
        notes = await state.loadNotes(search: search)
        loading = false
        loaded = true
    }
}
