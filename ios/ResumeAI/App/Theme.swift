import SwiftUI

/// 设计刻度。
///
/// 之前的问题：**间距和字号都是随手写的任意值** ——
/// 字号有 10.5 / 11 / 11.5 / 12 / 12.5 / 13 / 14 / 15 / 16 / 17 / 19 / 20 / 22 十三个，
/// 间距有 11 / 12 / 13 / 14 / 15 / 16 / 18 / 20 混用。
/// 相邻字号只差 1pt（14/15/16）时层次是糊的，间距不成体系时页面就"没节奏"。
///
/// 这里把它们收敛成两套刻度，所有新代码必须从刻度里取值，不再写魔法数字。
enum Theme {

    // MARK: - 颜色

    static let accent = Color(red: 0.29, green: 0.36, blue: 0.96)      // 靛蓝
    static let accentSoft = Color(red: 0.29, green: 0.36, blue: 0.96).opacity(0.12)
    static let success = Color(red: 0.13, green: 0.66, blue: 0.42)
    static let warn = Color(red: 0.94, green: 0.60, blue: 0.13)
    static let danger = Color(red: 0.88, green: 0.28, blue: 0.28)

    // MARK: - 间距刻度（8pt 基准，保留 4pt 细分）

    /// 用法约定：
    /// - 同一组内的相邻元素 → `sm` / `md`
    /// - 不同区块之间 → `xl` / `xxl`
    /// - 页面左右留白 → `margin`
    ///
    /// **不要**所有地方都用同一个值 —— 相等的间距等于没有层次。
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 22
        static let xxl: CGFloat = 30
        static let xxxl: CGFloat = 40

        /// 页面统一的左右留白。20pt 是 iOS 的标准边距 ——
        /// 之前正文被 16(页) + 18(卡片) 双层padding夹到只剩约 275pt，是"小气"的主因。
        static let margin: CGFloat = 20
    }

    // MARK: - 字号刻度（1.25 比例，正文 17）

    /// 中文在手机上低于 16pt 就偏吃力，所以正文定 17。
    /// 相邻两级至少差 2pt，保证眯眼看也能分清主次。
    enum Text {
        static let hero: CGFloat = 30       // 正文 H1
        static let title: CGFloat = 24      // 正文 H2
        static let subtitle: CGFloat = 20   // 正文 H3
        static let headline: CGFloat = 17   // 分组标题 / 强调行
        static let body: CGFloat = 17       // 正文
        static let callout: CGFloat = 15    // 次要正文
        static let footnote: CGFloat = 13   // 说明文字
        static let caption: CGFloat = 12    // 标签、计数
    }

    // MARK: - 行距

    enum Line {
        /// 17pt 正文配 8pt 行距 ≈ 1.65 行高。中文方块字比拉丁字母更需要行距。
        static let body: CGFloat = 8
        static let list: CGFloat = 5
    }

    // MARK: - 圆角

    static let cardRadius: CGFloat = 16
    /// 卡片内部的嵌入块（属性区、代码块、表格）
    static let insetRadius: CGFloat = 12
    /// 按钮、搜索框
    static let controlRadius: CGFloat = 12
}

// MARK: - 通用组件

struct Card<Content: View>: View {
    var padding: CGFloat = Theme.Space.lg
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// 分区小标题 —— 全 App 统一用它，别再用 `##` 大标题去抢正文的重心。
///
/// 中文不适用全大写，用「细字重 + 字距 + 次要色」来表达"这是标签而不是内容"。
struct SectionLabel: View {
    let text: String
    let symbol: String?

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: Theme.Space.xs + 2) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(text)
                .font(.system(size: Theme.Text.caption, weight: .semibold))
                .tracking(0.6)
        }
        .foregroundStyle(.secondary)
    }
}

/// 细线分隔 —— 比系统 Divider 更轻，适合在宽松留白里做"软分隔"。
struct Hairline: View {
    var inset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.5))
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}

/// 页面类型胶囊（阅读页、列表页共用，避免两处各写一遍导致样式漂移）
struct TypeChip: View {
    let label: String
    let symbol: String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
            Text(label)
                .font(.system(size: compact ? 11 : Theme.Text.caption, weight: .medium))
        }
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(Theme.accentSoft)
        .clipShape(Capsule())
    }
}

struct StepBadge: View {
    let index: Int
    let done: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(done ? Theme.success : Theme.accent.opacity(0.15))
                .frame(width: 28, height: 28)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Text("\(index)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var enabled: Bool = true
    /// 允许换个强调色 —— 例如「检测到新数据，请重新生成」用橙色提醒
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.Text.headline, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(enabled ? (tint ?? Theme.accent) : Color.gray.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.Text.callout, weight: .medium))
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Theme.accentSoft)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// 顶部状态胶囊
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: Theme.Text.caption, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}

/// 遮罩加载
struct BusyOverlay: View {
    let text: String
    /// 有取消回调时才显示按钮 —— 避免用户被一个卡住的请求锁死在 App 里
    var onCancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.opacity(0.12).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(text)
                    .font(.system(size: Theme.Text.callout, weight: .medium))
                    .multilineTextAlignment(.center)
                if let onCancel {
                    Button("取消", action: onCancel)
                        .font(.system(size: Theme.Text.footnote, weight: .medium))
                        .padding(.top, 2)
                }
            }
            .padding(24)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(40)
        }
    }
}

extension View {
    func cardShadow() -> some View {
        shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }
}
