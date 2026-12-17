import SwiftUI

/// 内置的几套简历样式。
///
/// 只调**排版和配色**，不改内容 —— 同一份数据换样式不用重新生成。
enum ResumeStyle: String, CaseIterable, Identifiable {
    case classic   = "经典"
    case sidebar   = "侧栏"
    case timeline  = "时间轴"
    case headline  = "大字"
    case compact   = "紧凑"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .classic:  return "doc.text"
        case .sidebar:  return "sidebar.left"
        case .timeline: return "list.bullet.indent"
        case .headline: return "textformat.size.larger"
        case .compact:  return "rectangle.compress.vertical"
        }
    }

    var blurb: String {
        switch self {
        case .classic:  return "传统单栏，稳"
        case .sidebar:  return "姓名区深色块，有设计感"
        case .timeline: return "经历左侧带时间轴"
        case .headline: return "姓名超大，标题带底色块"
        case .compact:  return "行距紧凑，一页装得下更多"
        }
    }

    // MARK: 排版参数

    var accent: Color {
        switch self {
        case .classic:  return Theme.accent
        case .sidebar:  return Color(red: 0.13, green: 0.17, blue: 0.28)
        case .timeline: return Color(red: 0.16, green: 0.45, blue: 0.42)
        case .headline: return Color(red: 0.78, green: 0.24, blue: 0.20)
        case .compact:  return Theme.accent
        }
    }

    var nameSize: CGFloat {
        switch self {
        case .classic:  return 27
        case .sidebar:  return 25
        case .timeline: return 25
        case .headline: return 42
        case .compact:  return 22
        }
    }

    var sectionSize: CGFloat {
        switch self {
        case .classic, .compact: return 13
        case .sidebar:           return 12
        case .timeline:          return 12.5
        case .headline:          return 14
        }
    }

    /// 分区标题下面那条细线
    var showsRule: Bool { section == .rule }

    /// 分区标题是否全大写 + 加字距
    var uppercaseSection: Bool { self == .classic || self == .headline }

    var bodySize: CGFloat {
        switch self {
        case .compact: return 12.5
        default:       return 13.5
        }
    }

    var itemTitleSize: CGFloat {
        switch self {
        case .compact:  return 13.5
        case .headline: return 16
        default:        return 14.5
        }
    }

    /// 姓名区：普通 / 深色填充块 / 超大
    enum Header { case plain, filled, huge }
    var header: Header {
        switch self {
        case .sidebar:  return .filled
        case .headline: return .huge
        default:        return .plain
        }
    }

    /// 分区标题：横线 / 纯文字 / 底色块
    enum Section { case rule, plain, chip }
    var section: Section {
        switch self {
        case .classic, .compact: return .rule
        case .sidebar:           return .plain
        case .timeline:          return .plain
        case .headline:          return .chip
        }
    }

    /// 经历列表左侧画一条时间轴
    var timeline: Bool { self == .timeline }

    /// **真两栏版式**：左栏（头像 / 姓名 / 联系方式 / 求职意向）贯穿每一页，正文走右栏。
    ///
    /// ⚠️ 已知代价：两栏 PDF 的文字抽取顺序会变成「左栏 → 右栏」或左右交错，
    /// 部分 ATS 解析会错乱。所以只有这一套样式用它，其余保持单栏。
    var usesSidebar: Bool { self == .sidebar }

    /// 这套样式在 ATS 解析上的已知风险（展示给用户看，不藏着）
    var atsNote: String? {
        usesSidebar ? "两栏排版在部分招聘系统里解析顺序会乱，投递前建议先确认；拿不准时换「经典」样式。" : nil
    }

    /// 各块之间的垂直间距
    var sectionGap: CGFloat {
        switch self {
        case .compact:  return 10
        case .sidebar:  return 13
        case .timeline: return 15
        default:        return 14
        }
    }

    var sectionTopPadding: CGFloat {
        switch self {
        case .compact: return 12
        default:       return 20
        }
    }

    var bodyLineSpacing: CGFloat {
        switch self {
        case .compact: return 2
        case .headline: return 4.5
        default:       return 3.5
        }
    }

    var pagePadding: CGFloat {
        switch self {
        case .compact: return 18
        default:       return 22
        }
    }

    var usesBulletDot: Bool { self != .sidebar }

    static let storageKey = "resumeStyle"

    static var saved: ResumeStyle {
        get { ResumeStyle(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .classic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storageKey) }
    }
}
