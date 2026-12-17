import SwiftUI

/// 接口诊断：把 ima 各接口的**原始返回**打出来，用于排查"连不上/列不出"
struct DiagnosticsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var lines: [ImaClient.DiagLine] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("这是给排查用的")
                                .font(.system(size: 14, weight: .semibold))
                            Text("下面是把 ima 几个关键接口原样调一遍的结果。如果列不出知识库，把这一页截图发出来就能定位。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在逐个调用…").font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                    }

                    ForEach(lines) { line in
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: line.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(line.ok ? Theme.success : Theme.danger)
                                    Text(line.title)
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(line.body)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .cardShadow()
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("接口诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await run() }
                    } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .task { await run() }
        }
    }

    private func run() async {
        loading = true
        lines = await state.runDiagnostics()
        loading = false
    }
}
