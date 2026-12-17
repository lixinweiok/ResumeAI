import UIKit
import UniformTypeIdentifiers

/// 「存入知识库」分享扩展。
///
/// 它**不做解析、不联网** —— 只把用户分享过来的东西原样存进 App Group 的收件箱，
/// 然后立刻退出。真正整理成 wiki 页面由主 App 下次打开时做。
///
/// 为什么这么设计：分享扩展有严格的时间/内存限制，在这儿等着调大模型
/// 基本会被系统杀掉；而且解析需要后端，扩展里失败概率更高。
final class ShareViewController: UIViewController {

    private let spinner = UIActivityIndicatorView(style: .large)
    private let label = UILabel()
    private let doneButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildUI()
        Task { await receive() }
    }

    private func buildUI() {
        spinner.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        doneButton.translatesAutoresizingMaskIntoConstraints = false

        label.text = "正在存入知识库…"
        label.font = .systemFont(ofSize: 16, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 0

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        doneButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        doneButton.isHidden = true

        let stack = UIStackView(arrangedSubviews: [spinner, label, doneButton])
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])
        spinner.startAnimating()
    }

    @objc private func close() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    // MARK: - 收集分享内容

    private func receive() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return finish("没有收到内容", ok: false)
        }

        var saved = 0
        for item in items {
            for provider in item.attachments ?? [] {
                if await handle(provider) { saved += 1 }
            }
        }
        finish(saved > 0 ? "已存入 \(saved) 项，打开 App 就能整理" : "这些内容暂时存不了", ok: saved > 0)
    }

    private func handle(_ provider: NSItemProvider) async -> Bool {
        let inbox = SharedInbox()

        // ① 纯文本 / 网址
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let s = await loadText(provider, UTType.plainText.identifier) {
                inbox.queueText(s)
                return true
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let s = await loadText(provider, UTType.url.identifier) {
                inbox.queueText(s)
                return true
            }
        }
        // ② 文件（PDF / Word / 图片…）—— 拷进 App Group，主 App 再端侧解析
        if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
            if await copyFile(provider, inbox: inbox) { return true }
        }
        return false
    }

    private func loadText(_ provider: NSItemProvider, _ type: String) async -> String? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                if let s = item as? String { cont.resume(returning: s); return }
                if let u = item as? URL { cont.resume(returning: u.absoluteString); return }
                if let d = item as? Data { cont.resume(returning: String(data: d, encoding: .utf8)); return }
                cont.resume(returning: nil)
            }
        }
    }

    private func copyFile(_ provider: NSItemProvider, inbox: SharedInbox) async -> Bool {
        guard let dest = inbox.newFileURL(name: provider.suggestedName) else { return false }
        return await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                guard let url else { cont.resume(returning: false); return }
                do {
                    // 扩展一退出这个临时文件就没了，必须立刻拷走
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.copyItem(at: url, to: dest)
                    inbox.queueFile(named: dest.lastPathComponent)
                    cont.resume(returning: true)
                } catch {
                    cont.resume(returning: false)
                }
            }
        }
    }

    private func finish(_ message: String, ok: Bool) {
        Task { @MainActor in
            spinner.stopAnimating()
            spinner.isHidden = true
            label.text = message
            doneButton.isHidden = false
            if ok {
                // 成功就自己关掉，用户不用再点一下
                try? await Task.sleep(nanoseconds: 700_000_000)
                extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }
}
