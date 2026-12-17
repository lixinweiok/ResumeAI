import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState

    @State private var backendDraft = ""
    @State private var showConnect = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {

                    // 构建标识放最上面 —— 排查「装的是哪一版」时一眼就能看到，不用滚动
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(BuildInfo.display)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 4)

                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("ima 知识库")
                                .font(.system(size: 15, weight: .semibold))

                            if state.imaConnected {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(state.selectedKB?.name ?? "已连接")
                                            .font(.system(size: 14, weight: .medium))
                                        Text("\(state.knowledgeBases.count) 个知识库可用")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    StatusPill(text: "已连接", color: Theme.success)
                                }
                                Button("换一个知识库 / 重新连接") { showConnect = true }
                                    .buttonStyle(SecondaryButtonStyle())
                                Button("断开连接（同时清除本机凭证）", role: .destructive) {
                                    state.disconnectIma()
                                }
                                .font(.system(size: 13))
                            } else {
                                Text("还没有连接。连接后可以从你自己的 ima 知识库里读素材。")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Button("连接 ima") { showConnect = true }
                                    .buttonStyle(PrimaryButtonStyle())
                            }
                        }
                    }
                    .cardShadow()

                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("后端服务")
                                .font(.system(size: 15, weight: .semibold))
                            Text("大模型调用由后端代理，客户端不接触模型 Key。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)

                            TextField("http://127.0.0.1:8756", text: $backendDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.system(size: 13, design: .monospaced))
                                .padding(11)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            HStack(spacing: 10) {
                                Button("保存并测试") {
                                    Task { await state.saveBackendURL(backendDraft) }
                                }
                                .buttonStyle(SecondaryButtonStyle())
                            }

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.backendMock ? Theme.warn : Theme.success)
                                    .frame(width: 7, height: 7)
                                Text(state.backendMock
                                     ? "后端在「样例模式」：没配大模型 Key，数据是样例，不通真模型"
                                     : "后端已连上大模型")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .cardShadow()

                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("隐私")
                                .font(.system(size: 15, weight: .semibold))

                            Toggle(isOn: $state.allowServerParsing) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("本机读不了时，自动发给后端处理")
                                        .font(.system(size: 14))
                                    Text(state.allowServerParsing
                                         ? "文件优先在手机上解析（含扫描件 OCR）；只有本机确实读不了的格式才发给后端。"
                                         : "已关闭：所有文件只在手机本地解析，绝不外传（读不了的会跳过）。")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .cardShadow()

                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("知识库存储")
                                .font(.system(size: 15, weight: .semibold))
                            HStack(spacing: 6) {
                                Image(systemName: KnowledgeStoreConfig.useCloudKit
                                      ? "icloud.fill" : "iphone")
                                    .foregroundStyle(KnowledgeStoreConfig.useCloudKit
                                                     ? Theme.success : Theme.warn)
                                Text(KnowledgeStoreConfig.modeLabel)
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                            }
                            Text(KnowledgeStoreConfig.useCloudKit
                                 ? "知识库通过你自己的 iCloud 跨设备同步，我们看不到。"
                                 : "知识库存在这台手机上。开启 iCloud 后可跨设备同步。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .cardShadow()

                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("关于隐私")
                                .font(.system(size: 15, weight: .semibold))
                            bullet("文件优先在本机解析：PDF、Word、PPT、Excel、文本、图片")
                            bullet("扫描件和图片用系统自带的 OCR 识别（离线，不上传）")
                            bullet("ima 的 Client ID / API Key 只存在本机钥匙串（Keychain）")
                            bullet("只有本机读不了的格式才会发给后端，且解析完立即从内存丢弃")
                            bullet("知识库里每条内容都标注了出处，可逐条核对")
                            bullet("卸载 App 会一并清除本机凭证")
                        }
                    }
                    .cardShadow()

                    
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("设置")
            .sheet(isPresented: $showConnect) { ConnectImaView() }
            .onAppear { backendDraft = state.backendURL }
        }
    }

    @ViewBuilder
    private func bullet(_ s: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Theme.success)
                .padding(.top, 2)
            Text(s)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
