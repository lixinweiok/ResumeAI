import SwiftUI

/// 简易流式布局：里面的子视图一行放不下就自动换行。
///
/// 用于关键词胶囊、标签、技能点这类**宽度不定**的横排内容 ——
/// HStack 不会换行，超宽就直接被裁掉。
///
/// 原本和 `ResumePreviewView` 挤在同一个文件里；那个视图后来成了没人引用的死代码被删掉，
/// 而 FlowRow 有 4 处在用，所以单独挪到这里。
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    /// 拿不到父级提案宽度时的兜底 —— 取一个"比大多数手机窄一点、但足够放几个胶囊"的值，
    /// 目的是**逼它折行**，而不是让宽度失控。
    private static let fallbackWidth: CGFloat = 320

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // ⚠️ `proposal.width` 在部分上下文里会是 nil。原实现退化成 `.infinity`，
        // 结果是**整页被撑成无限宽** —— 用户看到的现象就是「页面能被左右拖着走」。
        // 拿不到可用宽度时按一个保守值折行，**绝不能返回无限宽**。
        let maxWidth = proposal.width ?? Self.fallbackWidth
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxWidth, x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
