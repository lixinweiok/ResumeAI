import UIKit

/// 头像的本地存储。
///
/// 为什么放在 App 的 Documents 而不是数据库：它是一张图片，
/// 而整个 App 的真相源（知识库）里不该混进二进制；
/// 而且 `UIFileSharingEnabled` 已经打开，用户甚至可以直接从「文件」App 拖一张进去。
///
/// 头像是**用户级的**（一张脸走天下），不按求职目标分 —— 各投一版简历换不同照片的场景不存在。
enum AvatarStore {

    private static let filename = "avatar.jpg"

    static var url: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent(filename)
    }

    static func load() -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// 存头像。会先把图**裁成正方形并压到 512pt**——
    /// 简历上的头像是小圆圈，存一张 4000×3000 的原图纯属浪费，
    /// 而且 PDF 里会变得很大。
    static func save(_ image: UIImage) throws {
        let squared = square(image, side: 512)
        guard let data = squared.jpegData(compressionQuality: 0.9) else {
            throw NSError(domain: "AvatarStore", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "这张图没法编码成 JPEG"])
        }
        try data.write(to: url, options: .atomic)
    }

    static func delete() {
        try? FileManager.default.removeItem(at: url)
    }

    /// 居中裁成正方形 + 缩放到指定边长
    static func square(_ image: UIImage, side: CGFloat) -> UIImage {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return image }
        let edge = min(w, h)
        let crop = CGRect(x: (w - edge) / 2, y: (h - edge) / 2, width: edge, height: edge)

        // 先按目标尺寸渲染，避免中间产生一张巨大的位图
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side),
                                       format: format).image { _ in
            guard let cg = image.cgImage?.cropping(to: CGRect(
                x: crop.origin.x * image.scale, y: crop.origin.y * image.scale,
                width: crop.width * image.scale, height: crop.height * image.scale
            )) else {
                image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
                return
            }
            UIImage(cgImage: cg).draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
    }
}
