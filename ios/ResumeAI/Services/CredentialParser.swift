import Foundation

/// 把用户从 ima 授权页复制到剪贴板的内容，智能拆成 Client ID / API Key。
///
/// 网页的"复制"按钮各家实现不一样，可能是两行、可能是 `k=v`、可能是 JSON。
/// 这里尽量都兜住，让用户只需要按一次「粘贴」。
enum CredentialParser {

    struct Parsed {
        var clientId: String = ""
        var apiKey: String = ""

        var isComplete: Bool { !clientId.isEmpty && !apiKey.isEmpty }
    }

    static func parse(_ raw: String) -> Parsed {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Parsed() }

        // 1) JSON 形态
        if text.hasPrefix("{"), let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var p = Parsed()
            for (k, v) in obj {
                let key = k.lowercased().replacingOccurrences(of: "_", with: "")
                let val = String(describing: v)
                if key.contains("clientid") { p.clientId = val }
                else if key.contains("apikey") || key.contains("secret") { p.apiKey = val }
            }
            if p.isComplete { return p }
        }

        // 2) 带标签的行：Client ID: xxx / API Key=yyy / 客户端 ID：xxx / 密钥：yyy
        var p = Parsed()
        for line in text.components(separatedBy: .newlines) {
            guard let (label, value) = splitLabelled(line), !value.isEmpty else { continue }
            if isClientIdLabel(label) { p.clientId = value }
            else if isApiKeyLabel(label) { p.apiKey = value }
        }
        if p.isComplete { return p }

        // 3) 纯两行（顺序不确定，靠长度和前缀猜）
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count >= 2 {
            let (a, b) = (lines[0], lines[1])
            if looksLikeClientId(a) && !looksLikeClientId(b) {
                return Parsed(clientId: a, apiKey: b)
            }
            if looksLikeClientId(b) && !looksLikeClientId(a) {
                return Parsed(clientId: b, apiKey: a)
            }
            // 都像 / 都不像：短的当 id，长的当 key
            return a.count <= b.count ? Parsed(clientId: a, apiKey: b)
                                      : Parsed(clientId: b, apiKey: a)
        }

        // 4) 只有一行，无法拆 —— 交给用户手动补另一个
        if let only = lines.first, !only.isEmpty {
            return looksLikeClientId(only) ? Parsed(clientId: only, apiKey: "")
                                           : Parsed(clientId: "", apiKey: only)
        }
        return Parsed()
    }

    private static func isClientIdLabel(_ label: String) -> Bool {
        if label.contains("client") || label.contains("客户端") || label.contains("应用id") { return true }
        return label == "id" || label == "appid"
    }

    private static func isApiKeyLabel(_ label: String) -> Bool {
        let zh = ["密钥", "秘钥", "令牌", "口令"]
        if zh.contains(where: { label.contains($0) }) { return true }
        return label.contains("api") || label.contains("key")
            || label.contains("secret") || label.contains("token")
    }

    private static func splitLabelled(_ line: String) -> (String, String)? {
        let separators = [":", "：", "=", "＝"]
        for s in separators {
            if let r = line.range(of: s) {
                let label = String(line[line.startIndex..<r.lowerBound])
                    .lowercased()
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "_", with: "")
                let value = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !label.isEmpty && !value.isEmpty {
                    return (label, value.trimmingCharacters(in: CharacterSet(charactersIn: "\"',;")))
                }
            }
        }
        return nil
    }

    private static func looksLikeClientId(_ s: String) -> Bool {
        let low = s.lowercased()
        if low.hasPrefix("ima") { return true }
        if s.count <= 24 && !s.contains("-") { return true }
        return false
    }
}
