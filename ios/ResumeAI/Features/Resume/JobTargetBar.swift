import SwiftUI

/// 求职目标横条：切换目标 + 添加 / 编辑 / 删除。
///
/// 一个目标对应一份简历。点 chip 是**纯本地切换** —— 直接读该目标缓存的简历，
/// 不联网、不调模型，所以切换是瞬时的。
struct JobTargetBar: View {

    let targets: [JobTarget]
    @Binding var selectedId: String
    var onAdd: (_ title: String, _ company: String, _ jd: String) -> Void
    var onEdit: (_ target: JobTarget, _ title: String, _ company: String, _ jd: String) -> Void
    var onDelete: (JobTarget) -> Void

    @State private var showAdd = false
    @State private var editing: JobTarget?
    @State private var pendingDelete: JobTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "target").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("求职目标")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(targets) { t in
                        chip(t)
                    }
                    addButton
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $showAdd) {
            JobTargetForm(mode: .create, title: "", company: "", jd: "") { t, c, j in
                onAdd(t, c, j)
            }
        }
        .sheet(item: $editing) { t in
            JobTargetForm(mode: .edit, title: t.title, company: t.company, jd: t.jd) { nt, nc, nj in
                onEdit(t, nt, nc, nj)
            }
        }
        .alert("删除这个求职目标？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let t = pendingDelete { onDelete(t) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("会连同它这一版的简历一起删掉，**不影响**知识库里的素材。")
        }
    }

    // MARK: - 单个 chip

    /// 单个目标标签：左边点一下切换，右边三个小点编辑/删除。
    ///
    /// ⚠️ 不能把「整块做成 Button、里面再放 Menu」—— 手势会打架，
    /// 点小点可能触发切换。所以拆成两个独立的可点区域。
    private func chip(_ t: JobTarget) -> some View {
        let selected = t.id == selectedId
        return HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { selectedId = t.id }
            } label: {
                HStack(spacing: 6) {
                    Text(t.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    // 有缓存简历的目标标一个小圆点，一眼看出哪些已经生成过
                    if t.resume != nil {
                        Circle()
                            .fill(selected ? Color.white.opacity(0.9) : Theme.success)
                            .frame(width: 5, height: 5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 右侧三个小点 —— 用户明确要求放一个**看得见**的编辑/删除入口
            // （以前挂在长按上，几乎没人会发现）
            Menu {
                Button { editing = t } label: { Label("编辑", systemImage: "pencil") }
                Button(role: .destructive) { pendingDelete = t } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(selected ? Theme.accent : Color(.secondarySystemGroupedBackground))
        .clipShape(Capsule())
    }

    private var addButton: some View {
        Button { showAdd = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("添加目标").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.accent.opacity(0.10))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 新建 / 编辑求职目标的表单
struct JobTargetForm: View {

    enum Mode { case create, edit }
    let mode: Mode
    let onSave: (_ title: String, _ company: String, _ jd: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var jd: String
    /// 公司不再让用户填（需求：标签上只要岗位名）。
    /// 但编辑时要把原值**原样带回去** —— 否则会把「推荐岗位」带进来的公司名悄悄抹掉。
    private let company: String

    init(mode: Mode, title: String, company: String, jd: String,
         onSave: @escaping (String, String, String) -> Void) {
        self.mode = mode
        self.onSave = onSave
        self.company = company
        _title = State(initialValue: title)
        _jd = State(initialValue: jd)
    }

    /// 岗位和 JD 至少填一个 —— 两个都空的话模型无从判断该突出什么
    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !jd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("要投的岗位")
                                .font(.system(size: 15, weight: .semibold))
                            field("岗位名称", text: $title, hint: "例：增长产品经理")
                            JDEditor(text: $jd)
                        }
                    }
                    .cardShadow()

                    Text("每个目标保存一份各自的简历；切换目标不会重新调模型。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(mode == .create ? "添加求职目标" : "编辑求职目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(title, company, jd)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField(hint, text: text)
                .font(.system(size: 14))
                .padding(11)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
