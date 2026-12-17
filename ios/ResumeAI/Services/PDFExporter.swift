import UIKit
import SwiftUI

/// 把简历渲染成**真正的 A4 矢量 PDF**：最多 2 页、带页码、文字可被 ATS 抽取。
///
/// ## 为什么要「两遍」
/// 页码要写成 `1 / 2`，就必须**先知道总页数**；而 `UIGraphicsPDFRenderer` 是一页一页
/// 顺序吐出来的，画第一页时根本不知道后面还有没有第二页。
/// 所以：**第一遍**量出每块高度、交给 `ResumePaginator` 定出「每页放什么」；
/// **第二遍**才照计划画，这时总页数已知。
///
/// ## 为什么高度要自己量
/// `ResumePaginator` 是纯逻辑、可单测的，它不认识 UIKit。这里用 `boundingRect`
/// 把每块量好再喂给它 —— 测量和绘制**必须用同一套属性字符串**，
/// 否则量出来的高度和画出来的对不上，分页就会错。
enum PDFExporter {

    // MARK: - 版面常量

    /// A4 @72dpi
    static let pageSize = CGSize(width: 595.2, height: 841.8)
    /// 页边距固定 —— 打印稿的边距不该跟着视觉样式变，
    /// 否则换个样式可打印区域就变了，排版会「看起来一样、装的东西不一样」。
    private static let margin: CGFloat = 46
    /// 页脚页码预留高度，不占正文
    private static let footerReserve: CGFloat = 26

    static var contentWidth: CGFloat { pageSize.width - margin * 2 }
    static var contentHeight: CGFloat { pageSize.height - margin * 2 - footerReserve }

    /// 侧栏（真两栏版式）左栏的宽度，以及两栏之间的间距
    private static let sidebarBandWidth: CGFloat = 152
    private static let sidebarGap: CGFloat = 18

    /// 正文栏的左边 —— 侧栏样式要往右让出左栏
    private static func bodyLeft(_ style: ResumeStyle) -> CGFloat {
        style.usesSidebar ? margin + sidebarBandWidth + sidebarGap : margin
    }

    /// 正文栏宽度。⚠️ 每一页都一样（左栏贯穿），所以**每块高度只需量一次**，
    /// 不用像「只有第 1 页分栏」那样反复迭代。
    private static func bodyWidth(_ style: ResumeStyle) -> CGFloat {
        style.usesSidebar ? contentWidth - sidebarBandWidth - sidebarGap : contentWidth
    }

    /// 目标页数 —— 正常情况下应当排进 2 页。
    /// **不是硬上限**：当「必显模块」本身就超过 2 页时，宁可多出一页也不丢内容
    /// （见 `ResumePaginator` 里没得可丢时的处理）。
    static let maxPages = 2

    /// 只有这个模块**允许按分数删减**。
    ///
    /// 用户明确要求：个人信息、个人优势、工作经历、毕业院校、专业技能
    /// **一律必须出现在简历上**，不受匹配度打分影响；
    /// 只有「项目经历」可以因为篇幅和分数被砍。
    private static let droppableSections: Set<String> = ["项目经历"]

    struct Output {
        var data: Data
        var pageCount: Int
        /// 因篇幅限制没放进简历的内容（要展示给用户，不静默丢弃）
        var dropped: [ResumePaginator.PageBlock]
    }

    // MARK: - 对外入口

    /// - Parameter avatar: 头像（nil = 没传，就不画）
    static func makePDF(resume: Resume, style: ResumeStyle,
                        avatar: UIImage? = nil) -> Output {
        let drawables = build(resume: resume, style: style, avatar: avatar)
        let plan = ResumePaginator.paginate(
            blocks: drawables.map(\.block),
            pageContentHeight: contentHeight,
            maxPages: maxPages
        )
        let byId = Dictionary(drawables.map { ($0.block.id, $0) },
                              uniquingKeysWith: { a, _ in a })

        let left = bodyLeft(style)
        let bw = bodyWidth(style)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        let data = renderer.pdfData { ctx in
            let total = plan.pages.count
            for (pageIndex, pageBlocks) in plan.pages.enumerated() {
                ctx.beginPage()
                // 侧栏样式：左栏**每一页都画**（色带贯穿 + 头像/姓名/联系方式）
                if style.usesSidebar {
                    // 左栏色带每页都画（两栏观感），但**个人信息只在第 1 页写** ——
                    // 第 2 页再写一遍姓名/联系方式是重复，用户明确要求去掉。
                    drawSidebar(resume: resume, style: style, avatar: avatar,
                                withContent: pageIndex == 0)
                }
                var y = margin
                // 时间轴样式要给每条经历画一条竖线，先记下每条经历在本页的纵向范围
                var spans: [String: (top: CGFloat, bottom: CGFloat)] = [:]
                var spanOrder: [String] = []

                for b in pageBlocks {
                    guard let d = byId[b.id] else { continue }
                    let top = y
                    y = draw(d, at: y, style: style, left: left, width: bw)
                    if d.role != .sectionTitle {
                        if spans[d.block.itemKey] == nil { spanOrder.append(d.block.itemKey) }
                        spans[d.block.itemKey] = (spans[d.block.itemKey]?.top ?? top, y)
                    }
                }

                if style.timeline {
                    for key in spanOrder {
                        guard let s = spans[key] else { continue }
                        drawTimelineLine(from: s.top, to: s.bottom, style: style, left: left)
                    }
                }
                drawFooter(page: pageIndex + 1, total: total, left: left, width: bw)
            }
        }
        return Output(data: data, pageCount: plan.pages.count, dropped: plan.dropped)
    }

    // MARK: - 内容块

    private enum Role { case header, sectionTitle, itemTitle, bullet, chipRow }

    private struct Drawable {
        var block: ResumePaginator.PageBlock
        var text: NSAttributedString
        var role: Role
        var spaceBefore: CGFloat
        var spaceAfter: CGFloat
        var indent: CGFloat
        var textHeight: CGFloat
        /// 头像（只用在 header 上）
        var avatar: UIImage? = nil
        /// 非空时这一块按**胶囊行**画（专业技能用）
        var chips: [String] = []

        /// 分页器只看这一个数（含前后间距）
        var totalHeight: CGFloat { spaceBefore + textHeight + spaceAfter }
    }

    private static func measure(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        s.boundingRect(with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
                       options: [.usesLineFragmentOrigin, .usesFontLeading],
                       context: nil).height.rounded(.up)
    }

    /// 固定分（抬头与模块标题）—— 它们永远不该是最先被丢的
    private static let fixedScore = 10.0

    /// 除了「项目经历」，其余模块**一律必显**（`pinned`），完全不受打分影响。
    ///
    /// 用户明确要求：个人信息、个人优势、工作经历、毕业院校、专业技能
    /// 必须都编辑到简历上；只有项目经历按分数删减。
    private static func isPinned(_ sectionName: String) -> Bool {
        !droppableSections.contains(sectionName)
    }

    private static func build(resume: Resume, style: ResumeStyle,
                              avatar: UIImage? = nil) -> [Drawable] {
        var out: [Drawable] = []
        let accent = UIColor(style.accent)
        let filled = style.header == .filled
        let bW = bodyWidth(style)          // 正文栏可用宽度

        // ---------- 抬头 ----------
        // ⚠️ 个人信息为空（知识库里没有，或用户把它删了）→ **整块不画**。
        // 以前会兜底画一个「简历」当名字，那等于凭空造了个名字。
        //
        // 侧栏样式例外：它不走正文流，姓名/联系方式画在**左栏**里（见 drawSidebar）。
        if !resume.profile.isEmpty && !style.usesSidebar {
            let name = resume.profile.name
            let head = NSMutableAttributedString(string: name, attributes: [
                .font: UIFont.systemFont(ofSize: style.nameSize, weight: .bold),
                .foregroundColor: filled ? UIColor.white : UIColor.black,
            ])
            let headline = resume.profile.headline.isEmpty ? resume.targetTitle : resume.profile.headline
            if !headline.isEmpty {
                head.append(NSAttributedString(string: "\n" + headline, attributes: [
                    .font: UIFont.systemFont(ofSize: 13.5, weight: .semibold),
                    .foregroundColor: filled ? UIColor.white.withAlphaComponent(0.88) : accent,
                ]))
            }
            let contact = [resume.profile.phone, resume.profile.email, resume.profile.city]
                .filter { !$0.isEmpty }.joined(separator: "   ·   ")
            if !contact.isEmpty {
                head.append(NSAttributedString(string: "\n" + contact, attributes: [
                    .font: UIFont.systemFont(ofSize: 10.5),
                    .foregroundColor: filled ? UIColor.white.withAlphaComponent(0.78)
                                             : UIColor(white: 0.42, alpha: 1),
                ]))
            }
            // 深色填充块的文字区要内缩，可用宽度先扣掉内边距
            let headerPad: CGFloat = filled ? 14 : 0
            // 头像排版：侧栏样式在左、文字右移；其余样式居中在上、文字居中
            let side = avatarSide(filled: filled)
            let showAvatar = avatar != nil
            let centered = showAvatar && !filled
            if centered {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                head.addAttribute(.paragraphStyle, value: para,
                                  range: NSRange(location: 0, length: head.length))
            }
            var headWidth = bW - headerPad * 2
            if showAvatar && filled { headWidth -= side + 12 }
            let headTextHeight = measure(head, width: headWidth)
            let blockHeight: CGFloat
            if showAvatar && filled {
                blockHeight = max(side, headTextHeight) + 18
            } else if centered {
                blockHeight = side + 8 + headTextHeight
            } else {
                blockHeight = headTextHeight + (filled ? 18 : 0)
            }
            out.append(Drawable(
                block: ResumePaginator.PageBlock(id: "hdr", section: "", kind: .itemTitle,
                                                 height: 0, score: fixedScore,
                                                 itemKey: "__header__", text: name,
                                                 pinned: true),
                text: head, role: .header,
                spaceBefore: 0,
                spaceAfter: style.sectionGap + (filled ? 16 : 8),
                indent: 0,
                textHeight: blockHeight,
                avatar: showAvatar ? avatar : nil
            ))
        }

        // ---------- 各模块 ----------
        for section in resume.sections {
            // 「个人信息」已经在**顶部抬头**里展示了（就是知识库里的那一份），
            // 正文里再来一栏就是同一批内容说两遍 —— 用户明确要求去掉这处重合。
            // 只有连抬头都空着时才退回渲染这一栏，免得内容整个丢掉。
            if section.name == ResumeModule.profile.rawValue && !resume.profile.isEmpty {
                continue
            }
            // 「时间倒序」在这里落地；没有时间的模块（个人信息/毕业院校）会保持原顺序
            let items = section.items.sortedByPeriodDesc()
            guard !items.isEmpty else { continue }

            let secTitle = NSMutableAttributedString(
                string: style.uppercaseSection ? section.name.uppercased() : section.name,
                attributes: [
                    .font: UIFont.systemFont(ofSize: style.sectionSize, weight: .bold),
                    // 参考案例里分区标题都是品牌色
                    .foregroundColor: style.section == .chip ? UIColor.white : accent,
                    .kern: style.uppercaseSection ? 0.8 : 0,
                ])
            let chipPad: CGFloat = style.section == .chip ? 10 : 0
            let sectionPinned = isPinned(section.name)
            out.append(Drawable(
                block: ResumePaginator.PageBlock(id: "sec-\(section.name)", section: section.name,
                                                 kind: .sectionTitle, height: 0,
                                                 score: fixedScore,
                                                 itemKey: "__section__", text: section.name,
                                                 pinned: sectionPinned),
                text: secTitle, role: .sectionTitle,
                spaceBefore: style.sectionTopPadding,
                spaceAfter: style.section == .chip ? 12 : (style.section == .rule ? 12 : 8),
                indent: 0,
                textHeight: measure(secTitle, width: bW - chipPad * 2) + (chipPad > 0 ? 8 : 0)
            ))

            // 参考案例：技能是**关键词胶囊**，不是一条条经历
            if section.name == ResumeModule.skill.rawValue {
                let texts = ResumeSkillChips.texts(from: section)
                if !texts.isEmpty {
                    out.append(contentsOf: chipDrawables(texts, sectionName: section.name,
                                                         maxWidth: bW))
                    continue
                }
                // 挑不出胶囊 → **退回普通条目渲染**，不能把整个模块变成空壳
            }

            for item in items {
                let key = item.itemKey
                let score = (item.relevance ?? 0.5) + (item.importance ?? 0.5)

                // 标题行 = 主标题 +（公司 · 职位 · 时间）
                let titleIndent: CGFloat = style.timeline ? 14 : 0
                let title = NSMutableAttributedString(string: item.heading, attributes: [
                    .font: UIFont.systemFont(ofSize: style.itemTitleSize, weight: .semibold),
                    .foregroundColor: UIColor.black,
                ])
                var meta: [String] = []
                if !item.subheading.isEmpty { meta.append(item.subheading) }
                if !item.period.isEmpty { meta.append(item.period) }
                if !meta.isEmpty {
                    title.append(NSAttributedString(
                        string: "\n" + meta.joined(separator: "  ·  "),
                        attributes: [
                            .font: UIFont.systemFont(ofSize: max(9, style.bodySize - 1.5)),
                            .foregroundColor: UIColor(white: 0.45, alpha: 1),
                        ]))
                }
                out.append(Drawable(
                    block: ResumePaginator.PageBlock(id: "it-\(key)", section: section.name,
                                                     kind: .itemTitle, height: 0, score: score,
                                                     itemKey: key, text: item.heading,
                                                     pinned: sectionPinned),
                    text: title, role: .itemTitle,
                    spaceBefore: style.sectionGap,
                    spaceAfter: 4,
                    indent: titleIndent,
                    textHeight: measure(title, width: bW - titleIndent)
                ))

                for (bi, b) in item.bullets.enumerated() {
                    let ind: CGFloat = style.timeline ? 28 : 14
                    let para = NSMutableParagraphStyle()
                    para.lineSpacing = style.bodyLineSpacing
                    para.firstLineHeadIndent = 0
                    para.headIndent = ind
                    let bs = NSMutableAttributedString(
                        string: (style.usesBulletDot ? "•\t" : "") + b.text,
                        attributes: [
                            .font: UIFont.systemFont(ofSize: style.bodySize),
                            .foregroundColor: UIColor(white: 0.16, alpha: 1),
                            .paragraphStyle: para,
                        ])
                    out.append(Drawable(
                        block: ResumePaginator.PageBlock(id: "bl-\(key)-\(bi)",
                                                         section: section.name, kind: .bullet,
                                                         height: 0, score: score,
                                                         itemKey: key, text: b.text,
                                                         pinned: sectionPinned),
                        text: bs, role: .bullet,
                        spaceBefore: bi == 0 ? 2 : 3,
                        spaceAfter: 0,
                        indent: ind,
                        textHeight: measure(bs, width: bW - ind)
                    ))
                }
            }
        }

        // 把量好的总高度回填给分页器
        return out.map { d in
            var d = d
            d.block.height = d.totalHeight
            return d
        }
    }

    /// 把一串短文本排成**胶囊行**。
    ///
    /// 每行一个 Drawable —— 这样能直接复用现有的分页 / 丢弃机制，
    /// 不用为「流式布局」另写一套排版。
    private static func chipDrawables(_ texts: [String],
                                      sectionName: String,
                                      maxWidth: CGFloat) -> [Drawable] {
        guard !texts.isEmpty else { return [] }
        let font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        let hPad: CGFloat = 8, vPad: CGFloat = 4, gap: CGFloat = 6
        let chipH = (font.lineHeight + vPad * 2).rounded(.up)

        var rows: [[String]] = []
        var cur: [String] = []
        var used: CGFloat = 0
        for t in texts {
            let w = (t as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + hPad * 2
            if !cur.isEmpty && used + gap + w > maxWidth {
                rows.append(cur); cur = []; used = 0
            }
            used += (cur.isEmpty ? 0 : gap) + w
            cur.append(t)
        }
        if !cur.isEmpty { rows.append(cur) }

        return rows.enumerated().map { idx, row in
            Drawable(
                block: ResumePaginator.PageBlock(
                    id: "chips-\(sectionName)-\(idx)", section: sectionName,
                    kind: .bullet, height: 0, score: 5.0,
                    itemKey: "__chips-\(sectionName)__",
                    text: row.joined(separator: " "),
                    pinned: isPinned(sectionName)),
                text: NSAttributedString(string: ""), role: .chipRow,
                spaceBefore: idx == 0 ? 0 : 4, spaceAfter: 0, indent: 0,
                textHeight: chipH, chips: row
            )
        }
    }

    // MARK: - 绘制

    @discardableResult
    private static func draw(_ d: Drawable, at y: CGFloat, style: ResumeStyle,
                             left: CGFloat, width: CGFloat) -> CGFloat {
        let accent = UIColor(style.accent)
        var cursor = y + d.spaceBefore
        let x = left + d.indent
        let w = width - d.indent
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

        switch d.role {
        case .header:
            let side = avatarSide(filled: style.header == .filled)
            switch style.header {
            case .filled:
                accent.setFill()
                UIBezierPath(roundedRect: CGRect(x: left, y: cursor,
                                                 width: width, height: d.textHeight),
                             cornerRadius: 8).fill()
                var textX = left + 14
                var textW = w - 28
                if let img = d.avatar {
                    drawAvatar(img, in: CGRect(x: left + 14,
                                               y: cursor + (d.textHeight - side) / 2,
                                               width: side, height: side))
                    textX += side + 12
                    textW -= side + 12
                }
                d.text.draw(with: CGRect(x: textX, y: cursor + 9,
                                         width: max(textW, 20), height: d.textHeight - 18),
                            options: opts, context: nil)
            case .huge, .plain:
                var textTop = cursor
                if let img = d.avatar {
                    drawAvatar(img, in: CGRect(x: left + (width - side) / 2, y: cursor,
                                               width: side, height: side))
                    textTop += side + 8
                }
                d.text.draw(with: CGRect(x: x, y: textTop, width: w,
                                         height: max(d.textHeight - (textTop - cursor), 10)),
                            options: opts, context: nil)
                if style.header == .huge {
                    // 超大姓名下面压一小条强调色，做视觉锚点
                    accent.setFill()
                    UIBezierPath(rect: CGRect(x: x, y: cursor + d.textHeight - 3,
                                              width: 54, height: 3)).fill()
                }
            }

        case .chipRow:
            var cx = left
            let chipFont = UIFont.systemFont(ofSize: 10.5, weight: .medium)
            for c in d.chips {
                let cw = (c as NSString).size(withAttributes: [.font: chipFont])
                    .width.rounded(.up) + 16
                let rect = CGRect(x: cx, y: cursor, width: cw, height: d.textHeight)
                accent.withAlphaComponent(0.12).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: d.textHeight / 2).fill()
                let s = NSAttributedString(string: c, attributes: [
                    .font: chipFont, .foregroundColor: accent,
                ])
                let sz = s.size()
                s.draw(at: CGPoint(x: cx + (cw - sz.width) / 2,
                                   y: cursor + (d.textHeight - sz.height) / 2))
                cx += cw + 6
            }

        case .sectionTitle:
            switch style.section {
            case .rule:
                d.text.draw(with: CGRect(x: x, y: cursor, width: w, height: d.textHeight),
                            options: opts, context: nil)
                let lineY = cursor + d.textHeight + 5
                let p = UIBezierPath()
                p.move(to: CGPoint(x: left, y: lineY))
                p.addLine(to: CGPoint(x: left + width, y: lineY))
                UIColor(white: 0.85, alpha: 1).setStroke()
                p.lineWidth = 0.7
                p.stroke()
            case .chip:
                accent.setFill()
                UIBezierPath(roundedRect: CGRect(x: left, y: cursor, width: w,
                                                 height: d.textHeight),
                             cornerRadius: 5).fill()
                d.text.draw(with: CGRect(x: left + 10, y: cursor + 4,
                                         width: w - 20, height: d.textHeight - 8),
                            options: opts, context: nil)
            case .plain:
                accent.setFill()
                UIBezierPath(rect: CGRect(x: x, y: cursor + 2, width: 3,
                                          height: max(0, d.textHeight - 4))).fill()
                d.text.draw(with: CGRect(x: x + 9, y: cursor, width: w - 9,
                                         height: d.textHeight),
                            options: opts, context: nil)
            }

        case .itemTitle:
            if style.timeline {
                accent.setFill()
                UIBezierPath(ovalIn: CGRect(x: left + 1, y: cursor + 4,
                                            width: 7, height: 7)).fill()
            }
            d.text.draw(with: CGRect(x: x, y: cursor, width: w, height: d.textHeight),
                        options: opts, context: nil)

        case .bullet:
            d.text.draw(with: CGRect(x: x, y: cursor, width: w, height: d.textHeight),
                        options: opts, context: nil)
        }

        cursor += d.textHeight + d.spaceAfter
        return cursor
    }

    /// 侧栏样式的**左栏**：每一页都画，所以正文栏宽度恒定、每块只需量一次高度。
    /// 内容：头像 / 姓名 / 一句话定位 / 联系方式 / 求职意向。
    private static func drawSidebar(resume: Resume, style: ResumeStyle, avatar: UIImage?,
                                    withContent: Bool) {
        let bandW = margin + sidebarBandWidth
        // 色带从左边缘一直贯到正文栏左边，**整页高**——这就是"左栏贯穿"的观感
        UIColor(style.accent).setFill()
        UIBezierPath(rect: CGRect(x: 0, y: 0, width: bandW, height: pageSize.height)).fill()

        // 第 2 页起只留色带，不再重复写姓名/联系方式
        guard withContent else { return }

        let inset: CGFloat = 15
        let x = inset
        let w = sidebarBandWidth - inset * 2
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var y: CGFloat = margin + 4

        func line(_ text: String, size: CGFloat, weight: UIFont.Weight,
                  alpha: CGFloat, after: CGFloat = 6, centered: Bool = false) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            let para = NSMutableParagraphStyle()
            if centered { para.alignment = .center }
            let a = NSAttributedString(string: t, attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: UIColor.white.withAlphaComponent(alpha),
                .paragraphStyle: para,
            ])
            let h = measure(a, width: w)
            a.draw(with: CGRect(x: x, y: y, width: w, height: h), options: opts, context: nil)
            y += h + after
        }

        if let img = avatar {
            let side: CGFloat = 82
            drawAvatar(img, in: CGRect(x: (bandW - side) / 2, y: y, width: side, height: side))
            y += side + 12
        }

        line(resume.profile.name, size: 17, weight: .bold, alpha: 1, after: 4, centered: true)
        let headline = resume.profile.headline.isEmpty
            ? resume.targetTitle : resume.profile.headline
        line(headline, size: 11.5, weight: .medium, alpha: 0.85, after: 12, centered: true)

        func divider() {
            guard y < pageSize.height - margin - 24 else { return }
            y += 2
            UIColor.white.withAlphaComponent(0.28).setFill()
            UIBezierPath(rect: CGRect(x: x, y: y, width: w, height: 0.8)).fill()
            y += 10
        }

        let contact = [resume.profile.phone, resume.profile.email, resume.profile.city]
            .filter { !$0.isEmpty }
        if !contact.isEmpty {
            divider()
            line("联系方式", size: 10.5, weight: .semibold, alpha: 0.65, after: 6)
            for c in contact {
                line(c, size: 10.5, weight: .regular, alpha: 0.95, after: 5)
            }
        }
        if !resume.targetTitle.isEmpty {
            divider()
            line("求职意向", size: 10.5, weight: .semibold, alpha: 0.65, after: 6)
            line(resume.targetTitle, size: 11, weight: .medium, alpha: 0.95, after: 5)
        }
    }

    /// 头像边长（侧栏样式小一点，因为它和文字并排）
    private static func avatarSide(filled: Bool) -> CGFloat { filled ? 56 : 66 }

    /// 把头像画成圆形。AvatarStore 存的本来就是正方形，所以直接按矩形画不会变形。
    private static func drawAvatar(_ img: UIImage, in rect: CGRect) {
        let path = UIBezierPath(ovalIn: rect)
        UIColor.white.setFill()
        path.fill()
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        path.addClip()
        img.draw(in: rect)
        ctx.restoreGState()
    }

    /// 时间轴样式左侧那条竖线（按每条经历在本页的实际纵向范围画）
    private static func drawTimelineLine(from top: CGFloat, to bottom: CGFloat,
                                         style: ResumeStyle, left: CGFloat) {
        guard bottom > top + 12 else { return }
        let p = UIBezierPath()
        p.move(to: CGPoint(x: left + 4.5, y: top + 12))
        p.addLine(to: CGPoint(x: left + 4.5, y: bottom))
        UIColor(style.accent).withAlphaComponent(0.28).setStroke()
        p.lineWidth = 1
        p.stroke()
    }

    /// 页脚页码：`1 / 2`，浅灰、居中（居中在**正文栏**里，侧栏样式时不会压到左栏）。
    /// **单页时整个不画** —— 一页的简历不需要页码，画了反而显眼。
    private static func drawFooter(page: Int, total: Int, left: CGFloat, width: CGFloat) {
        guard total > 1 else { return }
        let s = NSAttributedString(string: "\(page) / \(total)", attributes: [
            .font: UIFont.systemFont(ofSize: 9.5),
            .foregroundColor: UIColor(white: 0.66, alpha: 1),
        ])
        let size = s.size()
        s.draw(at: CGPoint(x: left + (width - size.width) / 2, y: pageSize.height - 30))
    }
}
