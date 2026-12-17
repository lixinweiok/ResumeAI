import SwiftUI

/// ATS 关键词覆盖卡片 —— 生成页和预览页共用。
struct ATSCard: View {
    let resume: Resume

    private var scoreColor: Color {
        resume.atsScore >= 80 ? Theme.success
            : (resume.atsScore >= 60 ? Theme.warn : Color.red)
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("与岗位的匹配度")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("\(resume.atsScore)%")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(scoreColor)
                    }
                    Spacer()
                    ZStack {
                        Circle().stroke(Color(.tertiarySystemGroupedBackground), lineWidth: 8)
                        Circle()
                            .trim(from: 0, to: CGFloat(resume.atsScore) / 100)
                            .stroke(scoreColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 62, height: 62)
                }

                if !resume.keywords.isEmpty {
                    FlowRow(spacing: 6) {
                        ForEach(resume.keywords, id: \.self) { k in
                            let missing = resume.atsMissing.contains(k)
                            Text(k)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(missing ? Theme.warn.opacity(0.14) : Theme.success.opacity(0.14))
                                .foregroundStyle(missing ? Theme.warn : Theme.success)
                                .clipShape(Capsule())
                        }
                    }
                    if !resume.atsMissing.isEmpty {
                        Text("橙色是 JD 要求、但你的经历里暂时没有的关键词。能补的话回去补一条经历，ATS 分数会立刻上去。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 12) {
                    Label("\(resume.bulletCount) 条要点", systemImage: "list.bullet")
                    Label("全部可溯源", systemImage: "checkmark.seal")
                }
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            }
        }
        .cardShadow()
    }
}
