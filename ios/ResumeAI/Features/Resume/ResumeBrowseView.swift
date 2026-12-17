import SwiftUI

/// 简历**浏览页**用的可交互版式：看起来像一张 A4 文档，但每条内容都能点。
///
/// ## 为什么这里不用 PDF
/// PDF 是画出来的图片，**点不动**。而「点开看这条的出处 / 改它 / 删它」是简历页
/// 最常用的动作 —— 之前把主页面换成 PDF 之后，这套交互整个没了（那是回归）。
/// 所以：**浏览页用可交互视图，PDF 留给预览页和导出**（那才是打印出来的真相）。
///
/// 两边的**内容与样式参数完全一致**（同一份 `Resume`、同一个 `ResumeStyle`），
/// 所以这里改完，预览里的 PDF 立刻就是改后的样子。
struct ResumeBrowseView: View {

    let resume: Resume
    var style: ResumeStyle = .saved

    /// 查一条经历对应的**来源文件名**（如「2024述职报告.pptx」）。
    /// 只给文件名就够 —— 用户要的是"这条是从哪份材料来的"，不是页面摘要。
    var sourceFiles: (ResumeItem) -> [String] = { _ in [] }
    var onEditItem: (ResumeItem) -> Void = { _ in }
    var onDeleteItem: (ResumeItem) -> Void = { _ in }
    /// 在某个板块顶部「增加一条」空白记录（工作经历 / 项目经历）
    var onAddItem: (String) -> Void = { _ in }
    /// 给某个板块里的一条经历「增加一条要点」
    var onAddBullet: (String) -> Void = { _ in }
    var onEditBullet: (ResumeItem, Bullet) -> Void = { _, _ in }
    var onDeleteBullet: (ResumeItem, Bullet) -> Void = { _, _ in }

    /// **固定要有的模块**（个人信息/个人优势/工作经历/项目经历/毕业院校/专业技能）。
    /// 缺了就在简历末尾给一条「去补充」引导。
    ///
    /// ⚠️ 引导**只是界面提示**：不进简历正文、不进 PDF、不影响导出。
    /// 用户就是不填，这一栏也不会出现在简历上 —— 这是明确要求过的行为。
    var requiredModules: [String] = []
    var onSupplement: (String) -> Void = { _ in }

    /// 顶部「个人信息」区块（姓名/定位/联系方式/地址）的**来源文件**
    var headerSourceFiles: () -> [String] = { [] }
    var onEditProfile: () -> Void = { }
    var onDeleteHeader: () -> Void = { }
    /// **主页面专用固定版式**：个人信息在左、头像在右，正文单栏。
    /// 用户明确要求：主页面的样式固定，不随「预览页」里的样式选择变化。
    var fixedMainLayout = false
    /// 头像（nil = 还没传）
    var avatar: UIImage?
    var onPickAvatar: () -> Void = { }          // 从相册选（会申请权限）
    var onRemoveAvatar: () -> Void = { }

    /// 当前展开的要点（bulletKey）/ 经历（itemKey）/ 顶部个人信息。
    /// 同时只开一个，版面不容易乱。
    @State private var openBullet: String?
    @State private var openItem: String?
    @State private var openHeader = false

    private var accent: Color { style.accent }

    var body: some View {
        Group {
            if style.usesSidebar {
                sidebarLayout
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    // 模块内容与「去补充」提示**交替出现、各就各位**
                    orderedBody
                }
                .padding(20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        // 兜底钳制：任何一条内容都不该把纸张撑得比屏幕还宽，
        // 否则整页会变成可以左右拖 —— 简历纸就该是固定宽度。
        .clipped()
    }

    // MARK: - 侧栏版式（真两栏）

    /// 左栏贯穿 + 右栏正文。和导出的 PDF 是**同一套版式**（左栏宽度、间距都对齐）。
    private var sidebarLayout: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebarColumn
            VStack(alignment: .leading, spacing: 0) {
                // 点左栏展开的面板放在这里 —— 放在主色底上会看不清
                if openHeader { headerPanel.padding(.horizontal, 20).padding(.top, 16) }
                orderedBody
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 左栏：主色底，放头像 / 姓名 / 一句话定位 / 联系方式 / 求职意向。
    /// 高度由右栏撑开（HStack 里自然拉满），所以看起来就是"贯穿"。
    private var sidebarColumn: some View {
        VStack(alignment: .center, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    openHeader.toggle()
                    openBullet = nil
                    openItem = nil
                }
            } label: {
                VStack(spacing: 10) {
                    avatarBox(filled: true)
                    if !resume.profile.name.isEmpty {
                        Text(resume.profile.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                    }
                    let headline = resume.profile.headline.isEmpty
                        ? resume.targetTitle : resume.profile.headline
                    if !headline.isEmpty {
                        Text(headline)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            let contact = [resume.profile.phone, resume.profile.email, resume.profile.city]
                .filter { !$0.isEmpty }
            if !contact.isEmpty {
                Rectangle().fill(Color.white.opacity(0.28)).frame(height: 0.8)
                sidebarLabel("联系方式")
                ForEach(contact, id: \.self) { c in
                    Text(c)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !resume.targetTitle.isEmpty {
                Rectangle().fill(Color.white.opacity(0.28)).frame(height: 0.8)
                sidebarLabel("求职意向")
                Text(resume.targetTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(width: 152)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(accent)
    }

    private func sidebarLabel(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.65))
    }

    // MARK: - 抬头

    /// 六个固定模块里，简历上还没有的那几个 —— 已按 `requiredModules` 的顺序返回
    private var missingRequired: [ResumeModule] {
        let have = Set(resume.sections.map(\.name))
        return requiredModules.compactMap { name in
            have.contains(name) ? nil : ResumeModule(rawValue: name)
        }
    }

    /// 不在固定模块列表里的模块（理论上没有，兜底用）
    private var extraSections: [ResumeSection] {
        resume.sections.filter { !requiredModules.contains($0.name) }
    }

    /// 按**固定模块的顺序**把「内容」和「补充提示」交替排出来。
    ///
    /// 为什么不能把提示统一堆到末尾：用户明确要求「个人优势没补充就放在个人信息下面」——
    /// 提示要落在**它本该在的位置**上，才知道自己缺的是哪一块、该往哪补。
    @ViewBuilder
    private var orderedBody: some View {
        ForEach(requiredModules, id: \.self) { name in
            if name == ResumeModule.profile.rawValue, !resume.profile.isEmpty {
                // 「个人信息」已经在**顶部**展示（就是知识库里的那一份），
                // 正文里再来一栏就是同一批内容说两遍 —— 用户明确要求去掉这处重合。
                EmptyView()
            } else if let section = resume.sections.first(where: { $0.name == name }) {
                sectionView(section)
            } else if let m = ResumeModule(rawValue: name) {
                supplementHint(m)
            }
        }
        ForEach(extraSections) { section in
            sectionView(section)
        }
    }

    /// 「这个模块还没有内容」—— **虚线框**，和正式内容明确区分开。
    /// 它不属于简历，导出 PDF 时不会有它。
    private func supplementHint(_ m: ResumeModule) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "plus.circle.dashed")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(m.rawValue)还没有内容")
                    .font(.system(size: 12.5, weight: .medium))
                Text("补充：\(m.fillHint)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("去补充") { onSupplement(m.rawValue) }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.secondary.opacity(0.30),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        // 提示现在**夹在各个模块之间**（不再统一堆到末尾），所以要自己带上下间距
        .padding(.vertical, 6)
    }

    /// 顶部「个人信息」区块 —— **也可以点开**：看来源、编辑、删除。
    /// 这里放的是姓名 / 一句话定位 / 联系方式 / 求职地址。
    @ViewBuilder
    private var header: some View {
        if fixedMainLayout {
            fixedHeaderBlock
        } else {
            flexibleHeader
        }
    }

    /// 主页面的固定抬头：**左边个人信息，右边头像**。
    /// 个人信息这块直接用知识库里的那份（就是 `resume.profile`），
    /// 正文里不再重复一栏。
    @ViewBuilder
    private var fixedHeaderBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    openHeader.toggle()
                    openBullet = nil
                    openItem = nil
                }
            } label: {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !resume.profile.name.isEmpty {
                            HStack(spacing: 6) {
                                Text(resume.profile.name)
                                    .font(.system(size: 22, weight: .bold))
                                Image(systemName: openHeader ? "chevron.up" : "ellipsis.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        let headline = resume.profile.headline.isEmpty
                            ? resume.targetTitle : resume.profile.headline
                        if !headline.isEmpty {
                            Text(headline)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                        let contact = [resume.profile.phone, resume.profile.email,
                                       resume.profile.city].filter { !$0.isEmpty }
                            .joined(separator: "  ·  ")
                        if !contact.isEmpty {
                            Text(contact)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    avatarBox(filled: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if openHeader { headerPanel }

            // 个人信息为空（知识库没有 / 被删）→ 在原位给补充引导
            if resume.profile.isEmpty,
               let m = ResumeModule(rawValue: ResumeModule.profile.rawValue) {
                supplementHint(m)
            }
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var flexibleHeader: some View {
        // 整块被删掉（知识库里也没有）→ 本来什么都不画。
        // 但**没有头像时仍要露一个「加头像」入口**，否则用户在浏览页找不到上传的地方。
        // （头像是界面功能，不会因此把「个人信息」写进简历 —— PDF 那侧依然整块跳过。）
        if !resume.profile.isEmpty || avatar == nil {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        openHeader.toggle()
                        openBullet = nil
                        openItem = nil
                    }
                } label: {
                    headerContent
                }
                .buttonStyle(.plain)

                if openHeader { headerPanel }
            }
            .padding(.bottom, 8)
        }
    }

    private var headerContent: some View {
        let filled = style.header == .filled
        let inner = Group {
            if filled {
                // 侧栏样式：头像在左，文字在右
                HStack(alignment: .center, spacing: 12) {
                    avatarBox(filled: true)
                    headerText(filled: true, centered: false)
                    Spacer(minLength: 0)
                }
            } else {
                // 其余样式：头像居中在上，文字居中在下 —— 和参考案例一致
                VStack(spacing: 8) {
                    avatarBox(filled: false)
                    headerText(filled: false, centered: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: filled ? .leading : .center)
        .padding(filled ? 14 : 0)
        .background(filled ? accent : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

        return inner
            .overlay(alignment: .topTrailing) {
                // 淡淡的提示，让人知道这块也能点（看来源 / 编辑 / 删除）
                Image(systemName: openHeader ? "chevron.up" : "ellipsis.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(filled ? Color.white.opacity(0.7)
                                            : Color.secondary.opacity(0.5))
                    .padding(filled ? 12 : 0)
            }
            .contentShape(Rectangle())
    }

    /// 头部文字：姓名 / 一句话定位 / 联系方式（电话 · 邮箱 · 求职城市）
    @ViewBuilder
    private func headerText(filled: Bool, centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 4) {
            Text(resume.profile.name)
                .font(.system(size: style.nameSize, weight: .bold))
                .foregroundStyle(filled ? .white : .primary)

            let headline = resume.profile.headline.isEmpty
                ? resume.targetTitle : resume.profile.headline
            if !headline.isEmpty {
                Text(headline)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(filled ? Color.white.opacity(0.88) : accent)
            }

            let contact = [resume.profile.phone, resume.profile.email, resume.profile.city]
                .filter { !$0.isEmpty }.joined(separator: "  ·  ")
            if !contact.isEmpty {
                Text(contact)
                    .font(.system(size: 10.5))
                    .foregroundStyle(filled ? Color.white.opacity(0.78) : .secondary)
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
    }

    /// 头像：有图就显示，没图给一个虚线占位（点了能上传）。
    /// 占位**只存在于浏览页**，导出 PDF 时没有头像就不画 —— 不会把提示印到简历上。
    @ViewBuilder
    private func avatarBox(filled: Bool) -> some View {
        let side: CGFloat = filled ? 62 : 72
        if let img = avatar {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(Circle())
                .overlay(Circle().stroke(filled ? Color.white.opacity(0.65)
                                                : accent.opacity(0.30),
                                         lineWidth: 1.5))
        } else {
            Button { onPickAvatar() } label: {
                VStack(spacing: 3) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 19))
                    Text("加头像").font(.system(size: 9.5, weight: .medium))
                }
                .foregroundStyle(filled ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: side, height: side)
                .background((filled ? Color.white : Color.secondary).opacity(0.10))
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle((filled ? Color.white : Color.secondary).opacity(0.5))
                )
            }
            .buttonStyle(.plain)
        }
    }

    /// 「个人信息」展开面板：来源 + 编辑 + 删除
    private var headerPanel: some View {
        let files = headerSourceFiles()
        return VStack(alignment: .leading, spacing: 9) {
            sourceLine(files)

            // ⚠️ 以前这几个按钮挤在一条 HStack 里，最多 5 个 ——
            // 标签一长就被压缩变形（用户反馈「标签被文字撑得不正常」）。
            // 改成 FlowRow：放不下就自动换行。
            FlowRow(spacing: 8) {
                actionButton("编辑", "pencil") { onEditProfile() }
                actionButton(avatar == nil ? "上传头像" : "换头像", "photo") { onPickAvatar() }
                if avatar != nil {
                    actionButton("删头像", "trash", danger: true) { onRemoveAvatar() }
                }
                actionButton("删除个人信息", "trash", danger: true) {
                    onDeleteHeader()
                    openHeader = false
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(accent.opacity(0.20), lineWidth: 0.8)
        )
    }

    // MARK: - 模块

    @ViewBuilder
    private func sectionView(_ section: ResumeSection) -> some View {
        if Self.addableSections.contains(section.name) {
            // 可增板块：标题右边挂「增加一条」菜单（增加经历 / 增加要点）
            addableHeader(section)
        } else {
            sectionHeader(section.name)
        }
        if section.name == ResumeModule.skill.rawValue {
            // 参考案例：技能是**关键词胶囊**，不是一条条经历
            skillChips(section)
        } else {
            ForEach(section.items) { item in
                itemView(item)
            }
        }
    }

    /// 允许「增加一条」的板块。
    /// 除「个人信息」（顶部区块，单独处理）和「专业技能」走胶囊外，
    /// 工作经历 / 项目经历 / 个人优势 / 毕业院校 / 专业技能都支持。
    private static let addableSections: Set<String> = [
        ResumeModule.experience.rawValue, ResumeModule.project.rawValue,
        ResumeModule.strength.rawValue, ResumeModule.education.rawValue,
        ResumeModule.skill.rawValue,
    ]

    /// 「增加一条」菜单第一项的文案，随板块变 —— 别在专业技能上写"增加一条经历"。
    private func addItemLabel(_ section: String) -> String {
        switch section {
        case ResumeModule.experience.rawValue: return "增加一条经历"
        case ResumeModule.project.rawValue:    return "增加一条项目"
        case ResumeModule.strength.rawValue:   return "增加一条优势"
        case ResumeModule.education.rawValue:  return "增加一条院校"
        case ResumeModule.skill.rawValue:      return "增加一条技能"
        default:                               return "增加一条"
        }
    }

    /// 可增板块的标题行：标题在左，「增加一条」菜单在右，下面照常画分隔线（.rule 风格）。
    /// 主页面样式固定为 `.classic`（→ `.rule`），所以这里按 `.rule` 的版式来。
    private func addableHeader(_ section: ResumeSection) -> some View {
        let title = Text(style.uppercaseSection ? section.name.uppercased() : section.name)
            .font(.system(size: style.sectionSize, weight: .bold))
            .kerning(style.uppercaseSection ? 0.8 : 0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                title.foregroundStyle(accent)
                Spacer(minLength: 4)
                Menu {
                    Button { onAddItem(section.name) } label: {
                        Label(addItemLabel(section.name), systemImage: "text.badge.plus")
                    }
                    // 专业技能是关键词胶囊，没有"要点"这一层，只给"增加一条技能"
                    if section.name != ResumeModule.skill.rawValue {
                        Button { onAddBullet(section.name) } label: {
                            Label("增加一条要点", systemImage: "list.bullet")
                        }
                        .disabled(section.items.isEmpty)   // 还没有条目，没处挂要点
                    }
                } label: {
                    Text("增加一条")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Rectangle().fill(accent.opacity(0.25)).frame(height: 0.9)
        }
        .padding(.top, style.sectionTopPadding * 0.6)
        .padding(.bottom, 8)
    }

    /// 技能做成流式胶囊。筛选规则统一在 `ResumeSkillChips`（和 PDF 共用一份）。
    ///
    /// ⚠️ 每个胶囊都是**可删的** —— 之前只画了文字，用户点不动，
    /// 反映「专业技能里的要点删不掉」。现在点胶囊出菜单，能删掉这一个技能。
    @ViewBuilder
    private func skillChips(_ section: ResumeSection) -> some View {
        let chips = ResumeSkillChips.chips(from: section)
        if chips.isEmpty {
            // 一个胶囊都挑不出来（模型把技能写成了句子、或页面标题就是模块名）
            // → **退回普通条目显示**。绝不能让整个模块变成空壳 ——
            // 用户看到的就是「知识库里有专业技能，简历上却没体现」。
            //
            // ⚠️ 这里必须老老实实用 `if/else` 两个分支（`@ViewBuilder` 里
            // 写 `ForEach` 再 `return` 是错的：ForEach 的结果会被丢弃，
            // 什么都不渲染 —— 编译只给一句 "initializer is unused" 的警告）。
            ForEach(section.items) { item in
                itemView(item)
            }
        } else {
            FlowRow(spacing: 6) {
                ForEach(chips) { c in
                    Menu {
                        Button(role: .destructive) { deleteChip(c) } label: {
                            Label(c.isWholeItem ? "删除整条「\(c.text)」" : "删除「\(c.text)」",
                                  systemImage: "trash")
                        }
                    } label: {
                        Text(c.text)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(accent.opacity(0.10))
                            .clipShape(Capsule())
                    }
                }
            }
            .padding(.bottom, style.sectionGap * 0.7)
        }
    }

    /// 删一个技能胶囊：来自标题就删整条，来自要点就只删那条
    private func deleteChip(_ c: SkillChip) {
        guard let item = resume.sections.flatMap(\.items)
            .first(where: { $0.itemKey == c.itemKey }) else { return }
        if let bk = c.bulletKey,
           let b = item.bullets.first(where: { item.bulletKey($0) == bk }) {
            onDeleteBullet(item, b)
        } else {
            onDeleteItem(item)
        }
    }

    @ViewBuilder
    private func sectionHeader(_ name: String) -> some View {
        let title = Text(style.uppercaseSection ? name.uppercased() : name)
            .font(.system(size: style.sectionSize, weight: .bold))
            .kerning(style.uppercaseSection ? 0.8 : 0)

        switch style.section {
        case .rule:
            VStack(alignment: .leading, spacing: 5) {
                title.foregroundStyle(accent)
                Rectangle().fill(accent.opacity(0.25)).frame(height: 0.9)
            }
            .padding(.top, style.sectionTopPadding * 0.6)
            .padding(.bottom, 8)
        case .chip:
            title
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(accent)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.top, style.sectionTopPadding * 0.6)
                .padding(.bottom, 8)
        case .plain:
            // 参考案例：左边一小条主色 + 主色粗体标题
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accent).frame(width: 3, height: 15)
                title.foregroundStyle(accent)
            }
            .padding(.top, style.sectionTopPadding * 0.6)
            .padding(.bottom, 8)
        }
    }

    // MARK: - 一条经历

    @ViewBuilder
    private func itemView(_ item: ResumeItem) -> some View {
        let isOpen = openItem == item.itemKey
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    openItem = isOpen ? nil : item.itemKey
                    openBullet = nil
                }
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    if style.timeline {
                        Circle().fill(accent).frame(width: 7, height: 7).padding(.top, 5)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.heading)
                            .font(.system(size: style.itemTitleSize, weight: .semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        let meta = [item.subheading, item.period]
                            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.system(size: max(9, style.bodySize - 1.5)))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                        .padding(.top, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                HStack(spacing: 8) {
                    actionButton("编辑", "pencil") {
                        onEditItem(item)
                        openItem = nil
                    }
                    actionButton("删除这条经历", "trash", danger: true) {
                        onDeleteItem(item)
                        openItem = nil
                    }
                }
                .padding(.leading, style.timeline ? 13 : 0)
                .padding(.vertical, 2)
            }

            ForEach(item.bullets) { b in
                bulletView(item, b)
            }
        }
        .padding(.bottom, style.sectionGap * 0.7)
    }

    // MARK: - 一条要点（最细颗粒度）

    @ViewBuilder
    private func bulletView(_ item: ResumeItem, _ b: Bullet) -> some View {
        let key = item.bulletKey(b)
        let isOpen = openBullet == key

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    openBullet = isOpen ? nil : key
                    openItem = nil
                }
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    if style.usesBulletDot {
                        Text("•").font(.system(size: style.bodySize))
                            .foregroundStyle(.tertiary)
                    }
                    Text(b.text)
                        .font(.system(size: style.bodySize))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(isOpen ? accent : Color.secondary.opacity(0.55))
                        .padding(.top, 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                sourcePanel(item, b)
            }
        }
        .padding(.leading, style.timeline ? 13 : 8)
        .padding(.bottom, 3)
    }

    /// 展开后的面板：**出处（来源文件名）+ 编辑 + 删除**
    private func sourcePanel(_ item: ResumeItem, _ b: Bullet) -> some View {
        let files = sourceFiles(item)
        let shown = files.isEmpty ? (b.sourceTitles ?? []) : files
        return VStack(alignment: .leading, spacing: 9) {
            sourceLine(shown)
            HStack(spacing: 8) {
                actionButton("编辑", "pencil") { onEditBullet(item, b) }
                actionButton("删除", "trash", danger: true) {
                    onDeleteBullet(item, b)
                    openBullet = nil
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(accent.opacity(0.20), lineWidth: 0.8)
        )
    }

    /// 「出处」这一行的**统一版式**。
    ///
    /// ⚠️ 以前「出处」两个字和文件名挤在同一个 HStack 里：
    /// 文件名一长就把「出处」压没（或被遮挡），短的时候横排、长的时候竖排，
    /// 没有文件名时就只剩「出处」两个字 —— 三种样子都出现过。
    /// 现在固定成两行：**标签永远在自己那一行**，文件名在下面单独一行、可折行。
    // 注意：这里**不加** `@ViewBuilder` —— 函数体里有 `let` + 显式 `return`，
    // 两者同时用会让结果构建器失效（编译只给一句警告，容易看漏）。
    private func sourceLine(_ files: [String]) -> some View {
        // 来源文件**最多列 3 个** —— 出处多的条目（一份材料被拆成很多页时很常见）
        // 列全会把面板撑成一大段文字。
        let shown = Array(files.prefix(3))
        let rest = files.count - shown.count
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.system(size: 10.5))
                Text("出处").font(.system(size: 11.5, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(accent)

            HStack(alignment: .top, spacing: 4) {
                Text(shown.isEmpty ? "未记录来源文件" : shown.joined(separator: "、"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(shown.isEmpty ? Color.secondary.opacity(0.7) : .secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if rest > 0 {
                    // 只提示"还有几个"，不把名字全铺出来
                    Text("等 \(files.count) 份")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .layoutPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actionButton(_ title: String, _ icon: String,
                              danger: Bool = false,
                              _ action: @escaping () -> Void) -> some View {
        let tint: Color = danger ? Theme.warn : accent
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10.5))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.12))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
