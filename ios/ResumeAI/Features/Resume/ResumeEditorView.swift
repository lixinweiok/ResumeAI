import SwiftUI
import SwiftData

/// 「哪条经历里的哪条要点」—— 编辑/删除要点时要同时带上这两者。
/// 放文件级，因为**浏览页和编辑器都要用**。
struct BulletRef: Identifiable {
    var item: ResumeItem
    var bullet: Bullet
    var id: String { item.itemKey + "||" + bullet.text }
}

/// 简历编辑器：**逐条删除 + 逐条编辑**（列表形态，改动多的时候比在页面上点更快）。
///
/// 浏览页（`ResumeBrowseView`）也能点开单条来改；这里适合「系统性地过一遍」。
/// 两条路径写的是**同一份覆盖层**，所以随便用哪个都一样。
///
/// 所有改动都写进 `JobTarget.override`（**按求职目标隔离**），
/// 不动知识库 —— 所以在投 A 岗位的简历里删掉一条，不会影响 B 岗位。
struct ResumeEditorView: View {

    let target: JobTarget
    /// 已套用覆盖层的简历（就是界面上显示的那份）
    let resume: Resume
    /// 任何改动之后通知外面重排 A4
    var onChange: () -> Void

    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var editingItem: ResumeItem?
    @State private var editingBullet: BulletRef?
    @State private var showAddPicker = false
    @State private var pendingModuleDelete: String?

    private var store: KnowledgeStore { KnowledgeStore(context: context) }


    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let notice = state.undoNotice {
                        undoBar(notice)
                    }
                    if resume.sections.isEmpty {
                        emptyHint
                    } else {
                        ForEach(resume.sections) { section in
                            sectionCard(section)
                        }
                    }
                    addHint
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("编辑简历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAddPicker = true } label: {
                        Label("从知识库添加", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editingItem) { item in
                ItemEditSheet(item: item) { title, org, role, period in
                    mutate("改好了「\(title)」") { o in
                        o.edit(itemKey: item.itemKey,
                               .init(title: title, org: org, role: role, period: period))
                    }
                }
            }
            .sheet(item: $editingBullet) { ref in
                BulletEditSheet(text: ref.bullet.text) { newText in
                    // 走 state 的统一入口：既改这一版简历，也**回写它的引用页**
                    // （改标题不回写 —— 用户明确要求）
                    state.editBullet(ref.bullet, of: ref.item, to: newText,
                                     in: target, store: store)
                    onChange()
                }
            }
            .sheet(isPresented: $showAddPicker) {
                PagePickerSheet { page in
                    addFromKnowledge(page)
                }
            }
            .alert("删除整个模块？", isPresented: Binding(
                get: { pendingModuleDelete != nil },
                set: { if !$0 { pendingModuleDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let m = pendingModuleDelete { deleteModule(m) }
                    pendingModuleDelete = nil
                }
                Button("取消", role: .cancel) { pendingModuleDelete = nil }
            } message: {
                Text("只是从**这一版简历**里去掉，知识库里的内容不受影响。")
            }
        }
    }

    // MARK: - 撤销条



    /// 用户选了「访谈官不确认直接改」，撤销是唯一的兜底，所以它得显眼、随手可点。
    private func undoBar(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(Theme.accent)
            Text(notice)
                .font(.system(size: 12.5))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("撤销") { undo() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
        }
        .padding(12)
        .background(Theme.accent.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyHint: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("这份简历现在是空的", systemImage: "tray")
                    .font(.system(size: 14, weight: .semibold))
                Text("上面所有内容都被你删掉了。可以从知识库手动添加，或者回到「简历」页重新生成一版。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardShadow()
    }

    private var addHint: some View {
        Text("每条经历和每条要点右侧的 ⋯ 都能编辑或删除；改动只影响「\(target.displayName)」这一版，知识库不动。")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 模块

    private func sectionCard(_ section: ResumeSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(section.name)
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Menu {
                    Button(role: .destructive) {
                        pendingModuleDelete = section.name
                    } label: {
                        Label("删除整个模块", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Hairline(inset: 14)

            ForEach(Array(section.items.enumerated()), id: \.element.itemKey) { idx, item in
                itemRow(item)
                if idx < section.items.count - 1 { Hairline(inset: 14) }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .cardShadow()
    }

    private func itemRow(_ item: ResumeItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.heading)
                        .font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.subheading.isEmpty {
                        Text(item.subheading)
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    if !item.period.isEmpty {
                        Text(item.period)
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    Button { editingItem = item } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button(role: .destructive) { deleteItem(item) } label: {
                        Label("删除这条经历", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            ForEach(item.bullets) { b in
                bulletRow(item: item, bullet: b)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func bulletRow(item: ResumeItem, bullet: Bullet) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•").font(.system(size: 13)).foregroundStyle(.tertiary)
            Text(bullet.text)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Menu {
                Button { editingBullet = BulletRef(item: item, bullet: bullet) } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button(role: .destructive) { deleteBullet(item: item, bullet: bullet) } label: {
                    Label("删除这条要点", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
    }

    // MARK: - 改动

    /// 所有改动的唯一出口：**先压撤销点，再改，再落库**（顺序反了撤销会丢最后一次改动）。
    /// 具体实现在 `AppState.applyOverrideChange` —— 浏览页走的也是那一个，
    /// 三条路径共用一份逻辑，不会出现「这条路径忘了记撤销点」。
    private func mutate(_ note: String, _ change: (inout ResumeOverride) -> Void) {
        state.applyOverrideChange(to: target, store: store, note: note, change)
        onChange()
    }

    private func deleteItem(_ item: ResumeItem) {
        mutate("已删除「\(item.title)」") { $0.hide(itemKey: item.itemKey) }
    }

    private func deleteBullet(item: ResumeItem, bullet: Bullet) {
        mutate("已删除「\(item.title)」里的一条要点") {
            $0.hide(bulletKey: item.bulletKey(bullet))
        }
    }

    private func deleteModule(_ name: String) {
        mutate("已移除「\(name)」整个模块") { $0.hide(module: name) }
    }

    private func addFromKnowledge(_ page: WikiPage) {
        let runner = ResumeAgentRunner(store: store, state: state)
        let item = runner.resumeItem(from: page)
        let section = runner.sectionName(for: page)
        mutate("把「\(page.title)」加进了\(section)") {
            $0.add(item, toSection: section)
        }
    }

    private func undo() {
        guard let last = state.popUndo(), last.targetId == target.id else {
            state.undoNotice = nil
            return
        }
        target.override = last.snapshot
        try? store.save()
        state.undoNotice = nil
        onChange()
    }
}

// MARK: - 编辑表单

struct ItemEditSheet: View {
    let item: ResumeItem
    let onSave: (_ title: String, _ org: String, _ role: String, _ period: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var org: String
    @State private var role: String
    @State private var period: String

    init(item: ResumeItem,
         onSave: @escaping (String, String, String, String) -> Void) {
        self.item = item
        self.onSave = onSave
        _title = State(initialValue: item.title)
        _org = State(initialValue: item.org ?? "")
        _role = State(initialValue: item.role ?? "")
        _period = State(initialValue: item.period)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("经历") {
                    TextField("标题", text: $title)
                    TextField("公司", text: $org)
                    TextField("职位", text: $role)
                    TextField("时间", text: $period)
                }
                Section {
                    Text("改动只影响这一版简历，知识库里的内容不变。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("编辑这条经历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(title.trimmingCharacters(in: .whitespacesAndNewlines),
                               org.trimmingCharacters(in: .whitespacesAndNewlines),
                               role.trimmingCharacters(in: .whitespacesAndNewlines),
                               period.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// 新增一条经历：空表单，标题/公司/职位/时间。
///
/// 和 `ItemEditSheet` 分开，因为「新增」走的是 `override.add`（插到板块**顶部**），
/// 而「编辑」走的是 `override.edit`（改已存在的条目）—— 两条路径不能混。
struct AddItemSheet: View {
    let section: String
    let onSave: (_ title: String, _ org: String, _ role: String, _ period: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var org = ""
    @State private var role = ""
    @State private var period = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("新增到「\(section)」") {
                    TextField("标题", text: $title)
                    TextField("公司", text: $org)
                    TextField("职位", text: $role)
                    TextField("时间", text: $period)
                }
                Section {
                    Text("标题必填。改动只影响这一版简历，知识库里的内容不变。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("新增一条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(title.trimmingCharacters(in: .whitespacesAndNewlines),
                               org.trimmingCharacters(in: .whitespacesAndNewlines),
                               role.trimmingCharacters(in: .whitespacesAndNewlines),
                               period.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// 给某条经历**追加一条要点**：先选加到哪条经历，再写要点文字。
///
/// 和"编辑要点"分开 —— 编辑改的是已有要点，追加是新增一条（没有知识库出处）。
struct AddBulletSheet: View {
    let section: String
    let items: [ResumeItem]
    let onSave: (ResumeItem, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKey = ""
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                if items.isEmpty {
                    Text("这个板块还没有条目，先「增加一条经历」。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                } else {
                    Section("加到哪条经历") {
                        Picker("经历", selection: $selectedKey) {
                            ForEach(items) { item in
                                Text(item.title).tag(item.itemKey)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Section("要点内容") {
                        TextEditor(text: $text)
                            .frame(minHeight: 100)
                            .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle("增加一条要点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if let item = items.first(where: { $0.itemKey == selectedKey }) {
                            onSave(item, text.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || selectedKey.isEmpty)
                }
            }
            .onAppear { selectedKey = items.first?.itemKey ?? "" }
        }
    }
}

struct BulletEditSheet: View {
    let text: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(text: String, onSave: @escaping (String) -> Void) {
        self.text = text
        self.onSave = onSave
        _draft = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("一条要点，尽量带上数字")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                TextEditor(text: $draft)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Spacer()
            }
            .padding(16)
            .navigationTitle("编辑要点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// 从知识库挑一个页面加进简历
private struct PagePickerSheet: View {
    let onPick: (WikiPage) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \WikiPage.updatedAt, order: .reverse) private var pages: [WikiPage]
    @State private var query = ""

    private var filtered: [WikiPage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return pages }
        return pages.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.body.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { page in
                    Button {
                        onPick(page)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: page.type.symbol)
                                    .font(.system(size: 11)).foregroundStyle(Theme.accent)
                                Text(page.title).font(.system(size: 14, weight: .medium))
                                    .lineLimit(1)
                                if let imp = page.importance {
                                    Text("\(Int((imp * 100).rounded()))")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            let ex = page.excerpt
                            if !ex.isEmpty {
                                Text(ex).font(.system(size: 11.5))
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .searchable(text: $query, prompt: "搜知识库页面")
            .navigationTitle("从知识库添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
            }
            .overlay {
                if pages.isEmpty {
                    Text("知识库还是空的").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 编辑简历顶部「个人信息」的 5 个字段：姓名 / 一句话定位 / 邮箱 / 电话 / 求职城市。
///
/// **留空就等于删掉那一项** —— 空的字段在渲染时会被跳过，不会留个空壳。
struct ProfileEditSheet: View {
    let profile: PersonProfile
    let onSave: (_ name: String, _ headline: String, _ email: String,
                 _ phone: String, _ city: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var headline: String
    @State private var email: String
    @State private var phone: String
    @State private var city: String

    init(profile: PersonProfile,
         onSave: @escaping (String, String, String, String, String) -> Void) {
        self.profile = profile
        self.onSave = onSave
        _name = State(initialValue: profile.name)
        _headline = State(initialValue: profile.headline)
        _email = State(initialValue: profile.email)
        _phone = State(initialValue: profile.phone)
        _city = State(initialValue: profile.city)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("个人信息") {
                    TextField("姓名", text: $name)
                    TextField("一句话定位", text: $headline)
                    TextField("邮箱", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    TextField("电话", text: $phone)
                        .keyboardType(.phonePad)
                    TextField("求职城市", text: $city)
                }
                Section {
                    Text("留空就删掉那一项。改动只影响「这一版简历」，知识库不动。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("编辑个人信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        func t(_ s: String) -> String {
                            s.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        onSave(t(name), t(headline), t(email), t(phone), t(city))
                        dismiss()
                    }
                }
            }
        }
    }
}
