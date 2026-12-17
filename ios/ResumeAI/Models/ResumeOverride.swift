import Foundation

/// 用户在**某一版简历**上的全部手工改动。
///
/// 为什么独立于生成的 `Resume`：重新生成会整体覆盖 `Resume`。
/// 覆盖层单独存，才能保证「重新生成之后，你删掉的那条不会又冒出来」。
///
/// 存储位置：`JobTarget.overrideJSON` —— **按求职目标隔离**。
/// 所以在投 A 岗位的简历里删掉一条，不会连带 B 岗位也少一条。
struct ResumeOverride: Codable, Equatable {

    /// 改某条经历的几个字段。`nil` 表示这个字段不动。
    struct ItemEdit: Codable, Equatable {
        var title: String?
        var org: String?
        var role: String?
        var period: String?

        var isEmpty: Bool {
            title == nil && org == nil && role == nil && period == nil
        }
    }

    /// 手动从知识库加进来的一条经历。
    /// 必须记住它归**哪个模块** —— `ResumeItem` 自己不带模块信息。
    struct AddedItem: Codable, Equatable, Identifiable {
        var section: String
        var item: ResumeItem
        var id: String { "\(section)#\(item.itemKey)" }
    }

    /// 改简历顶部「个人信息」区块的某几个字段。`nil` = 这个字段不动。
    /// 把某个字段设成空串就等于**删掉那一项**。
    struct ProfileEdit: Codable, Equatable {
        var name: String? = nil
        var headline: String? = nil
        var email: String? = nil
        var phone: String? = nil
        var city: String? = nil

        var isEmpty: Bool {
            name == nil && headline == nil && email == nil && phone == nil && city == nil
        }
    }

    var hiddenModules: Set<String> = []
    var hiddenItems: Set<String> = []
    var hiddenBullets: Set<String> = []
    var editedItems: [String: ItemEdit] = [:]
    var editedBullets: [String: String] = [:]
    var addedItems: [AddedItem] = []
    /// 手动追加到某条经历下的**要点**（key = 那条经历的 itemKey）。
    var addedBullets: [String: [Bullet]] = [:]
    /// 顶部「个人信息」区块的逐字段改动
    var profileEdit: ProfileEdit?
    /// 整个「个人信息」区块被删掉。
    /// ⚠️ 是 `Bool?` 而不是 `Bool` —— 老版本存下来的覆盖层里没有这个键，
    /// 非可选属性会让整个 JSON 解码失败，用户之前的改动会**静默丢失**。
    var headerHidden: Bool?

    var isEmpty: Bool {
        hiddenModules.isEmpty && hiddenItems.isEmpty && hiddenBullets.isEmpty
            && editedItems.isEmpty && editedBullets.isEmpty && addedItems.isEmpty
            && addedBullets.isEmpty
            && (profileEdit?.isEmpty ?? true) && (headerHidden != true)
    }

    // MARK: - 应用

    /// 把覆盖层套到生成的简历上。**纯函数**，所以能完整单测。
    ///
    /// 顺序很关键：**先删 → 再改 → 最后加**。
    /// 反过来的话，「改完标题再删」会因为 `itemKey` 已经变了而删不掉。
    func apply(to resume: Resume) -> Resume {
        // 一点改动都没有 → 原样返回。绝不"顺手规整"用户的数据。
        guard !isEmpty else { return resume }

        var sections: [ResumeSection] = []
        for section in resume.sections {
            guard !hiddenModules.contains(section.name) else { continue }

            var items: [ResumeItem] = []
            for original in section.items {
                guard !hiddenItems.contains(original.itemKey) else { continue }
                if let item = finalize(original, key: original.itemKey) {
                    items.append(item)
                }
            }

            // 手动加进来的经历，归到它记录的那个模块，并放到**最上方**。
            // `addedItems` 已经是"新的在前"（add 时前插），所以直接按顺序排到最顶。
            var addedHere: [ResumeItem] = []
            for added in addedItems where added.section == section.name {
                guard !hiddenItems.contains(added.item.itemKey) else { continue }
                guard !items.contains(where: { $0.itemKey == added.item.itemKey }) else { continue }
                if let item = finalize(added.item, key: added.item.itemKey) {
                    addedHere.append(item)
                }
            }
            items = addedHere + items

            if !items.isEmpty {
                sections.append(ResumeSection(name: section.name, items: items))
            }
        }

        // 手动添加的经历，如果它那个模块在生成的简历里**压根不存在**
        // （比如「毕业院校」本来没内容），也要把模块建出来 ——
        // 否则用户明明加了却看不到。
        //
        // ⚠️ 一个模块可能**一次加了多条**（比如让访谈官加 5 条个人优势），
        // 必须把同一模块的所有新增条目**一起**建进同一个模块 ——
        // 之前只放第一条就 insert 进 `existing`，后面几条全被 `guard continue` 跳过，
        // 表现就是「只加了第一条」（真实踩过的坑）。
        var existing = Set(sections.map(\.name))
        for added in addedItems {
            guard !hiddenModules.contains(added.section) else { continue }
            guard !existing.contains(added.section) else { continue }
            // 这个模块下所有该出现的新增条目，按 addedItems 的顺序（新的在前）一起收集
            let items = addedItems
                .filter { $0.section == added.section }
                .compactMap { ad -> ResumeItem? in
                    guard !hiddenItems.contains(ad.item.itemKey) else { return nil }
                    return finalize(ad.item, key: ad.item.itemKey)
                }
            if !items.isEmpty {
                sections.append(ResumeSection(name: added.section, items: items))
            }
            existing.insert(added.section)
        }

        var out = resume
        out.sections = sections

        // 顶部「个人信息」区块：删掉整块 → 清空；否则按字段套用改动。
        if headerHidden == true {
            out.profile = PersonProfile()
        } else if let e = profileEdit, !e.isEmpty {
            var p = out.profile
            if let v = e.name     { p.name = v }
            if let v = e.headline { p.headline = v }
            if let v = e.email    { p.email = v }
            if let v = e.phone    { p.phone = v }
            if let v = e.city     { p.city = v }
            out.profile = p
        }
        return out
    }

    /// 对**任意**条目（原生成 or 手动新增）套用「改字段 + 改/删/增要点」，返回最终条目。
    ///
    /// 返回 nil 表示这条该被丢掉（要点被删光、只剩空壳标题）。
    ///
    /// ⚠️ 之前只对**原生成条目**套 `editedItems`，导致「手动新增后再改标题」是空操作；
    /// 现在原条目和新增条目走同一条 `finalize`，两者行为一致。
    private func finalize(_ source: ResumeItem, key: String) -> ResumeItem? {
        var item = source
        if let e = editedItems[key] {
            if let v = e.title, !v.isEmpty { item.title = v }
            if let v = e.org { item.org = v.isEmpty ? nil : v }
            if let v = e.role { item.role = v.isEmpty ? nil : v }
            if let v = e.period { item.period = v }
        }

        item.bullets = source.bullets.compactMap { b in
            let bkey = ResumeItem.bulletKey(itemKey: key, text: b.text)
            if hiddenBullets.contains(bkey) { return nil }
            if let new = editedBullets[bkey], !new.isEmpty {
                var nb = b
                nb.text = new
                return nb
            }
            return b
        }

        // 手动追加的要点（同样支持「删掉」—— 加了又删的不能又冒出来）
        if let extra = addedBullets[key] {
            let kept = extra.filter {
                !hiddenBullets.contains(ResumeItem.bulletKey(itemKey: key, text: $0.text))
            }
            item.bullets.append(contentsOf: kept)
        }

        // 要点被删光的条目只剩一个空壳标题，不该留在简历上。
        if !source.bullets.isEmpty && item.bullets.isEmpty { return nil }
        return item
    }

    // MARK: - 改动

    mutating func hide(itemKey: String) {
        hiddenItems.insert(itemKey)
    }

    mutating func hide(bulletKey: String) {
        hiddenBullets.insert(bulletKey)
    }

    mutating func hide(module: String) {
        hiddenModules.insert(module)
    }

    mutating func edit(itemKey: String, _ edit: ItemEdit) {
        guard !edit.isEmpty else { return }
        var merged = editedItems[itemKey] ?? ItemEdit()
        if let v = edit.title { merged.title = v }
        if let v = edit.org { merged.org = v }
        if let v = edit.role { merged.role = v }
        if let v = edit.period { merged.period = v }
        editedItems[itemKey] = merged
    }

    mutating func edit(bulletKey: String, to newText: String) {
        editedBullets[bulletKey] = newText
    }

    /// 给某条经历追加一条要点
    mutating func addBullet(_ b: Bullet, toItem itemKey: String) {
        addedBullets[itemKey, default: []].append(b)
    }

    mutating func add(_ item: ResumeItem, toSection section: String) {
        addedItems.removeAll { $0.item.itemKey == item.itemKey && $0.section == section }
        // 插到**最前**：用户「点增加」期望新记录立刻出现在板块顶部，而不是沉到最底。
        addedItems.insert(AddedItem(section: section, item: item), at: 0)
    }

    /// 改顶部「个人信息」的某几个字段（传 `nil` 表示这个字段不动）
    mutating func editProfile(_ edit: ProfileEdit) {
        guard !edit.isEmpty else { return }
        var merged = profileEdit ?? ProfileEdit()
        if let v = edit.name     { merged.name = v }
        if let v = edit.headline { merged.headline = v }
        if let v = edit.email    { merged.email = v }
        if let v = edit.phone    { merged.phone = v }
        if let v = edit.city     { merged.city = v }
        profileEdit = merged
        headerHidden = false      // 编辑过后就不算「整块删掉」了
    }
}

extension ResumeItem {

    /// 条目的唯一身份 = 来源 + 标题。
    /// 做成静态方法是为了让覆盖层能在**不改动条目**的情况下算出同一把 key。
    static func bulletKey(itemKey: String, text: String) -> String {
        "\(itemKey)||\(text.prefix(40))"
    }

    /// 这条经历在当前简历里属于哪个模块（找不到就按类型猜）
    func sectionName(in resume: Resume) -> String {
        for s in resume.sections where s.items.contains(where: { $0.itemKey == itemKey }) {
            return s.name
        }
        return ResumeModule.experience.rawValue
    }
}
