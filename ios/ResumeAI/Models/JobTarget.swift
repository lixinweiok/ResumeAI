import Foundation
import SwiftData

/// 一个「求职目标」—— 岗位 + 公司 + JD，以及针对它生成的那一版简历。
///
/// 为什么要单独建一张表：用户会同时投好几个方向（增长 / 策略 / 运营），
/// 每个方向该出的简历不一样。以前这三个字段只是 `AppState` 里的变量，
/// 切一次就把上一版顶掉了，也没法回头看。
///
/// ⚠️ **CloudKit 约束**（和 `WikiPage` 一致，必须一开始就满足，后改代价很大）：
///   1. 所有属性都要有默认值或为可选
///   2. 不能用 `@Attribute(.unique)`
///   3. 关系必须是可选的 —— 这里干脆**不用关系**：简历以 JSON 存在 `resumeJSON` 里
@Model
final class JobTarget {

    var id: String = UUID().uuidString
    /// 岗位名，如「增长产品经理」
    var title: String = ""
    var company: String = ""
    var jd: String = ""
    /// 这个目标下已生成的简历（JSON）。nil 表示还没生成过。
    /// ⚠️ 这是**模型生成的原始结果**；用户的手工改动另存在 `overrideJSON` 里。
    var resumeJSON: Data?
    /// 用户在**这一版简历**上的手工改动（删除/编辑/手动添加）。
    /// 独立于 resumeJSON，是为了重新生成之后改动仍然生效。
    var overrideJSON: Data?
    /// 生成这份简历时知识库的指纹 —— 用来判断「知识库有新内容，该重新生成」
    var resumeFingerprint: String = ""
    /// 这个目标选用的简历样式
    var styleRaw: String = ResumeStyle.classic.rawValue
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(title: String, company: String = "", jd: String = "") {
        self.id = UUID().uuidString
        self.title = title
        self.company = company
        self.jd = jd
        let now = Date()
        self.createdAt = now
        self.updatedAt = now
    }

    // MARK: - 派生

    /// 缓存的简历。读的时候解 JSON，写的时候编 JSON。
    /// 用计算属性而不是 SwiftData 关系 —— 避开 SwiftData + CloudKit 最容易出问题的部分。
    var resume: Resume? {
        get {
            guard let resumeJSON, !resumeJSON.isEmpty else { return nil }
            return try? JSONDecoder().decode(Resume.self, from: resumeJSON)
        }
        set {
            resumeJSON = newValue.flatMap { try? JSONEncoder().encode($0) }
            updatedAt = Date()
        }
    }

    var style: ResumeStyle {
        get { ResumeStyle(rawValue: styleRaw) ?? .classic }
        set { styleRaw = newValue.rawValue }
    }

    /// 用户在这一版简历上的手工改动。读写都走 JSON。
    var override: ResumeOverride {
        get {
            guard let overrideJSON, !overrideJSON.isEmpty,
                  let o = try? JSONDecoder().decode(ResumeOverride.self, from: overrideJSON)
            else { return ResumeOverride() }
            return o
        }
        set {
            overrideJSON = (try? JSONEncoder().encode(newValue)) ?? Data()
            updatedAt = Date()
        }
    }

    /// **界面上真正显示的那份简历** = 模型生成的原始结果 + 用户的手工改动。
    ///
    /// 所有展示/导出/分页都必须走这个属性，绝不能直接用 `resume` ——
    /// 否则用户删掉的东西会"复活"。
    var displayResume: Resume? {
        guard let raw = resume else { return nil }
        return override.apply(to: raw)
    }

    /// 界面上显示的名字 —— **只显示岗位名**。
    /// 公司不再出现在标签上（用户要求：标签就是岗位名称）。
    /// `company` 字段保留，因为「推荐岗位」时模型可能给出公司名。
    var displayName: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let c = company.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.isEmpty ? "未命名目标" : c
    }

    /// 这个目标填得够不够生成简历
    var isUsable: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !jd.isEmpty
    }
}
