import SwiftUI
import UIKit

/// 从**相册**选一张图当头像（`UIImagePickerController`）。
///
/// 为什么不用 `PhotosPicker`：
///   1. 用户要的是「点上传头像 → **申请照片访问权限** → 进相册挑」，
///      `PhotosPicker` 是跨进程选择器，既不弹权限也不进相册界面；
///   2. `PhotosPicker` 会引入 `PhotosUI` + `_PhotosUI_SwiftUI` 两个框架依赖，
///      而 LiveContainer 是 `dlopen` 加载二进制的，少一个框架少一个失败点。
///
/// `UIImagePickerController` 属于 UIKit，正好两头都满足。
///
/// ⚠️ **Info.plist 必须有 `NSPhotoLibraryUsageDescription`** ——
/// 缺了它不是"弹框被拒"，而是系统**直接杀掉 App**（见 project.yml）。
struct PhotoLibraryPicker: UIViewControllerRepresentable {

    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        // 头像是圆的，系统自带的方形裁切正好省一步
        picker.allowsEditing = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
                             UINavigationControllerDelegate {
        private let parent: PhotoLibraryPicker

        init(_ parent: PhotoLibraryPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            // 用户裁过就用裁过的，没裁就用原图
            if let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage {
                parent.onPick(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
