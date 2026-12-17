import SwiftUI
import UIKit

struct ConnectImaView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var clientId = ""
    @State private var apiKey = ""
    @State private var showManual = false
    @State private var parsed: CredentialParser.Parsed?
    @State private var clipboardHint = false
    @State private var probing = false
    @State private var connectError: String?

    /// 用户点了「打开 ima 授权页」跳走之后，等他回来就自动读剪贴板
    @State private var waitingForReturn = false
    @State private var showDiag = false
    @State private var kbNameInput = ""

    private let applyURL = URL(string: "https://ima.qq.com/agent-interface")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    promiseCard
                    stepOpenCard
                    stepPasteCard
                    if let e = connectError { errorCard(e) }
                    if let w = state.kbWarning { kbWarningCard(w) }
                    if state.imaConnected && !state.knowledgeBases.isEmpty { pickKBCard }
                    privacyNote
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("连接 ima")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(state.imaConnected ? "完成" : "取消") { dismiss() }
                }
            }
            .onAppear {
                clientId = state.imaClientId
                apiKey = state.imaApiKey
                refreshClipboardHint()
                // 开发验收：用一段固定文本走「识别 → 连接」，验证整条路径
                if ProcessInfo.processInfo.arguments.contains("-pasteTest") {
                    handlePaste("Client ID: ima_fake123abc\nAPI Key: sk-fakekey456def")
                }
            }
            .sheet(isPresented: $showDiag) { DiagnosticsView() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                refreshClipboardHint()
                // 从 ima 切回来：自动读剪贴板并填入
                if waitingForReturn {
                    waitingForReturn = false
                    Task { await pullClipboardAndConnect() }
                }
            }
        }
    }

    // MARK: - 卡片

    private var promiseCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("你的文件不会离开你的 ima", systemImage: "lock.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.success)
                Text("我们只读取 ima 已经处理好的文字，用来帮你写简历。原始文件留在你自己的知识库里，不保存、不外传。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var stepOpenCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    StepBadge(index: 1, done: false)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("去 ima 复制一组凭证")
                            .font(.system(size: 15, weight: .semibold))
                        Text("点下面的按钮跳到 ima，生成并把 Client ID / API Key 复制下来。\n复制完切回这个 App 就行——会自动帮你填上。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button {
                    waitingForReturn = true
                    UIApplication.shared.open(applyURL)
                } label: {
                    Label("打开 ima 授权页", systemImage: "arrow.up.right.square.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .cardShadow()
    }

    private var stepPasteCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    StepBadge(index: 2, done: parsed?.isComplete ?? false)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("粘贴一下")
                            .font(.system(size: 15, weight: .semibold))
                        Text("从 ima 切回来会自动识别；也可以手动点下面的按钮。不用管哪串是哪个。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let p = parsed {
                    parsedResult(p)
                } else {
                    PasteButton(title: "粘贴凭证") { raw in
                        handlePaste(raw)
                    }
                    .frame(height: 46)

                    if clipboardHint {
                        Label("剪贴板里已经有内容了", systemImage: "doc.on.clipboard")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.accent)
                    }
                }

                DisclosureGroup(isExpanded: $showManual) {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Client ID", text: $clientId, hint: "ima_xxxxxxxx")
                        field("API Key", text: $apiKey, hint: "一长串字符", secret: true)
                    }
                    .padding(.top, 10)
                } label: {
                    Text(parsed == nil ? "自动识别不成功？手动填" : "想改一下？手动填")
                        .font(.system(size: 12.5))
                }
            }
        }
        .cardShadow()
    }

    @ViewBuilder
    private func parsedResult(_ p: CredentialParser.Parsed) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: p.isComplete ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                Text(p.isComplete ? "认出来了" : "只认出来一半，另一个还得手动填")
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(p.isComplete ? Theme.success : Theme.warn)

            if !p.clientId.isEmpty { recognizedRow("Client ID", p.clientId) }
            if !p.apiKey.isEmpty { recognizedRow("API Key", String(p.apiKey.prefix(6)) + "••••••") }

            Button {
                Task { await doConnect() }
            } label: {
                Text(probing ? "正在连接…" : "连接")
            }
            .buttonStyle(PrimaryButtonStyle(enabled: !clientId.isEmpty && !apiKey.isEmpty))
            .disabled(clientId.isEmpty || apiKey.isEmpty || probing)

            Button("重新粘贴") {
                parsed = nil
                clientId = ""
                apiKey = ""
                connectError = nil
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
        }
    }

    private func recognizedRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    /// 连上了、但没列出知识库时的提示（不阻断连接）
    private func kbWarningCard(_ message: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("已连接，但没列出知识库", systemImage: "questionmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.warn)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("凭证是有效的（连上了），只是这个 Key 的权限范围里没读到可用的库。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await state.refreshKnowledgeBases() }
                } label: {
                    Label("重新获取知识库列表", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SecondaryButtonStyle())

                VStack(alignment: .leading, spacing: 8) {
                    Text("也可以直接输入知识库名字来找")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("例如：冷酷小李的知识库", text: $kbNameInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 13))
                            .padding(10)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Button("搜索") {
                            Task { await state.searchKnowledgeBases(named: kbNameInput) }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(width: 74)
                        .disabled(kbNameInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.top, 2)

                Button {
                    showDiag = true
                } label: {
                    Label("查看接口诊断（排查用）", systemImage: "stethoscope")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .cardShadow()
    }

    private func errorCard(_ message: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("没连上", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("凭证还在这页上，改完再点一次连接就行，不用重新填。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .cardShadow()
    }

    private var pickKBCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("选一个知识库当作素材来源")
                    .font(.system(size: 15, weight: .semibold))
                ForEach(state.knowledgeBases) { kb in
                    Button { state.selectKB(kb) } label: {
                        HStack {
                            Image(systemName: state.selectedKB?.id == kb.id
                                  ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(Theme.accent)
                            Text(kb.name).font(.system(size: 14)).foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
                if state.selectedKB != nil {
                    Button("完成") { dismiss() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .cardShadow()
    }

    private var privacyNote: some View {
        Text("凭证只存在这台手机的钥匙串（Keychain）里，不上传、不写日志。想解除随时可以在「设置」里一键清除。")
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
    }

    // MARK: - 逻辑

    private func doConnect() async {
        probing = true
        connectError = await state.connectIma(clientId: clientId, apiKey: apiKey)
        probing = false
    }

    /// 从 ima 切回来时自动读剪贴板。
    /// 系统会弹一次「允许粘贴」—— 这是 iOS 的隐私机制，无法绕过（除非用 UIPasteControl 让用户自己点）。
    private func pullClipboardAndConnect() async {
        guard !state.imaConnected else { return }
        let raw = UIPasteboard.general.string ?? ""
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await handlePasteAsync(raw)
    }

    private func handlePaste(_ raw: String) {
        Task { await handlePasteAsync(raw) }
    }

    private func handlePasteAsync(_ raw: String) async {
        let p = CredentialParser.parse(raw)
        guard !(p.clientId.isEmpty && p.apiKey.isEmpty) else {
            showManual = true
            if clientId.isEmpty { clientId = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
            return
        }
        if !p.clientId.isEmpty { clientId = p.clientId }
        if !p.apiKey.isEmpty { apiKey = p.apiKey }
        withAnimation { parsed = p }
        if p.isComplete {
            await doConnect()
        }
    }

    private func refreshClipboardHint() {
        clipboardHint = UIPasteboard.general.hasStrings
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, hint: String, secret: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Group {
                if secret { SecureField(hint, text: text) } else { TextField(hint, text: text) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(size: 14, design: .monospaced))
            .padding(11)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
