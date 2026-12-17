import Foundation
import CoreGraphics

/// A4 装填器：决定「第 1 页、第 2 页各放哪些内容块」，装不下的按分数丢掉。
///
/// 为什么需要它：简历必须**最多 2 页**且能直接打印。但只有把内容排出来才知道
/// 占多少高度，所以流程是「先量高度 → 试装 → 装不下就丢最低分的 → 再试」。
///
/// 这一层**不做任何渲染**，高度由调用方量好传进来（`PageBlock.height`），
/// 所以它能被纯单元测试覆盖 —— 不用起模拟器、不用真出 PDF。
enum ResumePaginator {

    enum Kind: String {
        case sectionTitle   // 「工作经历」这种模块标题
        case itemTitle      // 某段经历的标题行
        case bullet         // 一条要点
    }

    /// 一个可测量的内容块
    struct PageBlock: Equatable {
        var id: String
        var section: String
        var kind: Kind
        var height: CGFloat
        /// 越小越先被丢。= relevance + importance（由模型打分给出）
        var score: Double
        /// 属于哪条经历 —— 丢 bullet 时按它聚合，避免留下空条目
        var itemKey: String
        var text: String = ""
        /// **必显**：永远不参与「按分数丢弃」。
        /// 个人信息、毕业院校这类是简历的门面与硬门槛，没了整份简历就不成立，
        /// 所以它们不受匹配度评分影响（用户明确要求）。
        var pinned: Bool = false
    }

    struct Result: Equatable {
        /// 每页的块（保持传入顺序）
        var pages: [[PageBlock]]
        /// 因篇幅被丢掉、没有出现在简历上的块
        var dropped: [PageBlock]
    }

    /// 贪心装填 1…maxPages 页；装不下的按 score 从低到高丢。
    ///
    /// - Parameter pageContentHeight: 单页可用于正文的高度（已扣掉上下页边距与页脚）
    static func paginate(blocks: [PageBlock],
                         pageContentHeight: CGFloat,
                         maxPages: Int = 2) -> Result {
        guard !blocks.isEmpty else { return Result(pages: [], dropped: []) }
        guard pageContentHeight > 0, maxPages > 0 else {
            return Result(pages: [blocks], dropped: [])
        }

        var kept = blocks
        var dropped: [PageBlock] = []

        while true {
            let pages = fill(kept, pageContentHeight: pageContentHeight, maxPages: maxPages)
            if pages.reduce(0, { $0 + $1.count }) == kept.count {
                return Result(pages: pages, dropped: dropped)   // 全装下了
            }

            guard let victim = pickVictim(kept) else {
                // 剩下的全是**必显模块**（个人信息/个人优势/工作经历/毕业院校/专业技能），
                // 没得可丢了。
                //
                // ⚠️ 这里**不能**硬塞进一页 —— 那会把内容画到纸外面直接裁掉。
                // 放开页数上限把它排完：宁可多出一页（页码会写成 1/3、2/3…），
                // 也绝不丢内容、绝不截断。
                return Result(pages: fill(kept, pageContentHeight: pageContentHeight,
                                          maxPages: Int.max),
                              dropped: dropped)
            }

            // 先**试算**一次再真丢。
            // 原因：丢掉某条 bullet 会连带把它的标题也丢掉（避免空条目），
            // 所以「丢这一块」实际可能删掉两块 —— 必须试算才知道会不会把简历丢空。
            var probeKept = kept
            var probeDropped: [PageBlock] = []
            drop(victim, from: &probeKept, into: &probeDropped)

            // —— 硬保护：绝不输出空白简历 ——
            // 再丢下去就一条要点都不剩了 → 停手，放开页数把剩下的排完。
            if !probeKept.contains(where: { $0.kind == .bullet }) {
                return Result(pages: fill(kept, pageContentHeight: pageContentHeight,
                                          maxPages: Int.max),
                              dropped: dropped)
            }

            kept = probeKept
            dropped.append(contentsOf: probeDropped)
        }
    }

    // MARK: - 内部

    /// 顺序贪心装页。装到 maxPages 页满就停，剩下的留给调用方去丢。
    private static func fill(_ blocks: [PageBlock],
                             pageContentHeight: CGFloat,
                             maxPages: Int) -> [[PageBlock]] {
        var pages: [[PageBlock]] = [[]]
        var used: CGFloat = 0

        for b in blocks {
            if used + b.height <= pageContentHeight {
                pages[pages.count - 1].append(b)
                used += b.height
            } else if pages.count < maxPages {
                pages.append([b])          // 开新页；即使它自己就超页也认了
                used = b.height
            } else {
                break                       // 页数已满，后面的都装不下
            }
        }
        return pages
    }

    /// 挑一个最该被丢的块。
    /// **必显的块（pinned）永远不参与**；其余**优先丢 bullet** ——
    /// 粒度细、损失小；实在没有 bullet 了才丢整条经历。
    private static func pickVictim(_ blocks: [PageBlock]) -> PageBlock? {
        let droppable = blocks.filter { !$0.pinned }
        let bullets = droppable.filter { $0.kind == .bullet }
        if let b = bullets.min(by: { $0.score < $1.score }) { return b }
        return droppable.filter { $0.kind == .itemTitle }
            .min(by: { $0.score < $1.score })
    }

    /// 丢掉一块；若因此让某条经历一条要点都不剩，把它的标题也一并丢掉 ——
    /// 否则简历上会出现「有个标题、下面什么都没有」的空条目。
    private static func drop(_ victim: PageBlock,
                             from kept: inout [PageBlock],
                             into dropped: inout [PageBlock]) {
        kept.removeAll { $0.id == victim.id }
        dropped.append(victim)

        guard victim.kind == .bullet else { return }
        let stillHasBullet = kept.contains { $0.kind == .bullet && $0.itemKey == victim.itemKey }
        guard !stillHasBullet else { return }

        // 连带丢标题时也要尊重「必显」—— 万一它的标题是 pinned 就留着
        let orphans = kept.filter { $0.kind == .itemTitle && $0.itemKey == victim.itemKey && !$0.pinned }
        dropped.append(contentsOf: orphans)
        kept.removeAll { $0.kind == .itemTitle && $0.itemKey == victim.itemKey && !$0.pinned }
    }
}
