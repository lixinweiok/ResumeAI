import SwiftUI
import UIKit

/// 用系统提供的 UIPasteControl：用户点一下就能读到剪贴板，
/// 不会弹那个吓人的「是否允许粘贴」系统弹窗。
struct PasteButton: UIViewRepresentable {
    var title: String = "粘贴凭证"
    var onPaste: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPaste: onPaste) }

    func makeUIView(context: Context) -> UIPasteControl {
        var cfg = UIPasteControl.Configuration()
        cfg.displayMode = .iconAndLabel
        cfg.cornerStyle = .large
        // 用系统默认配色，避免被当成"禁用态"渲染成灰的
        let control = UIPasteControl(configuration: cfg)
        control.addTarget(context.coordinator,
                          action: #selector(Coordinator.didTap),
                          for: .primaryActionTriggered)
        return control
    }

    func updateUIView(_ uiView: UIPasteControl, context: Context) {
        context.coordinator.onPaste = onPaste
    }

    final class Coordinator: NSObject {
        var onPaste: (String) -> Void
        init(onPaste: @escaping (String) -> Void) { self.onPaste = onPaste }

        @objc func didTap() {
            // 由 UIPasteControl 触发的读取是系统授权的，不会弹窗
            let s = UIPasteboard.general.string ?? ""
            onPaste(s)
        }
    }
}
