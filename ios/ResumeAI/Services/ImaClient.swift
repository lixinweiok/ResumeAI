import Foundation

/// 腾讯 ima 开放接口客户端。
///
/// 凭证（Client ID / API Key）由用户自己申请、存在本机 Keychain，
/// App 直接用用户身份调用 ima —— 数据不经过任何中间服务器。
///
/// 接口规格对齐官方技能包 `ima-skills`：
///   · 知识库：`openapi/wiki/v1/*`
///   · 笔记：  `openapi/note/v1/*`
actor ImaClient {
    static let shared = ImaClient()

    private let base = URL(string: "https://ima.qq.com/openapi")!
    private let session: URLSession

    private var clientId = ""
    private var apiKey = ""

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.waitsForConnectivity = true
        session = URLSession(configuration: cfg)
    }

    func configure(clientId: String, apiKey: String) {
        self.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isConfigured: Bool { !clientId.isEmpty && !apiKey.isEmpty }

    // MARK: - 通用调用

    private struct Envelope<T: Decodable>: Decodable {
        let code: Int?
        let retcode: Int?
        let msg: String?
        let errmsg: String?
        let data: T?

        var status: Int { code ?? retcode ?? 0 }
        var message: String { msg ?? errmsg ?? "" }
    }

    enum ImaError: LocalizedError {
        case notConfigured
        case http(Int)
        case api(Int, String)
        case decoding(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "还没有配置 ima 凭证"
            case .http(let c):
                switch c {
                case 401: return "凭证无效或已经过期。回授权页重新生成一组再试。"
                case 403: return "这个账号没有权限，确认一下 Key 是不是属于你自己的 ima 账号。"
                case 404: return "接口地址不对，可能是 ima 调整了开放接口。"
                case 429: return "请求太频繁了，等一会儿再试。"
                default:  return "网络请求失败（HTTP \(c)）"
                }
            case .api(let code, let msg):
                switch code {
                case 110021: return "请求太频繁了，稍等一会儿再试"
                case 110030: return "没有权限访问（错误码 110030）"
                case 110001: return "参数不对（错误码 110001）"
                case 110020: return "这条内容被 ima 安全策略拦截了，跳过它"
                default:     return msg.isEmpty ? "ima 返回错误码 \(code)" : "\(msg)（错误码 \(code)）"
                }
            case .decoding(let s):
                return "解析 ima 返回内容失败：\(s)"
            }
        }
    }

    private func call<T: Decodable>(_ path: String, _ body: [String: Any], as type: T.Type) async throws -> T {
        guard isConfigured else { throw ImaError.notConfigured }

        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue(clientId, forHTTPHeaderField: "ima-openapi-clientid")
        req.setValue(apiKey, forHTTPHeaderField: "ima-openapi-apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImaError.http(http.statusCode)
        }

        let env: Envelope<T>
        do {
            // ⚠️ 必须开 snake_case：ima 返回的是 addable_knowledge_base_list /
            // info_list / media_id / url_info 这类字段，不开的话全解析成 nil
            env = try Self.decoder.decode(Envelope<T>.self, from: data)
        } catch {
            throw ImaError.decoding(String(describing: error))
        }
        guard env.status == 0 else { throw ImaError.api(env.status, env.message) }
        guard let payload = env.data else { throw ImaError.decoding("data 为空") }
        return payload
    }

    // MARK: - 知识库列表

    /// `search_knowledge_base` 的返回字段和文档不一致：
    /// 文档说 `id` / `name`，实际返回的是 **`kb_id` / `kb_name`**。
    /// 两个都接住，谁在就用谁。
    private struct SearchKBData: Decodable {
        let infoList: [Hit]?
        let isEnd: Bool?
        let nextCursor: String?
        struct Hit: Decodable {
            let id: String?
            let name: String?
            let kbId: String?
            let kbName: String?
            let description: String?
            let creator: String?
            let baseType: String?

            var resolvedId: String? { id ?? kbId }
            var resolvedName: String? { name ?? kbName }
        }
    }

    private struct AddableList: Decodable {
        let addableKnowledgeBaseList: [KB]?
        struct KB: Decodable { let id: String; let name: String }
    }

    /// 列出用户的知识库。
    ///
    /// 官方文档明确：**「查看自己有哪些知识库」要用 `search_knowledge_base` 且 `query` 传空字符串**，
    /// 而 `get_addable_knowledge_base_list` 只列「有权限往里加内容」的库 —— 用它当主路径是错的
    /// （用户的库不一定都在里面，就会出现"这个账号下没有知识库"的误报）。
    ///
    /// 注意 `search_knowledge_base` 的 `limit` 上限是 **20**（不是 50），传大了会参数非法。
    func listKnowledgeBases() async throws -> [ImaKnowledgeBase] {
        var found: [ImaKnowledgeBase] = []
        var seen = Set<String>()
        var lastError: Error?

        func absorb(_ list: [ImaKnowledgeBase]) {
            for kb in list where !kb.id.isEmpty && !seen.contains(kb.id) {
                seen.insert(kb.id)
                found.append(kb)
            }
        }

        func searchPage(_ query: String) async {
            do {
                let r = try await call(
                    "wiki/v1/search_knowledge_base",
                    ["query": query, "cursor": "", "limit": 20],
                    as: SearchKBData.self
                )
                absorb((r.infoList ?? []).compactMap { h in
                    guard let id = h.resolvedId, !id.isEmpty else { return nil }
                    return ImaKnowledgeBase(id: id, name: h.resolvedName ?? "(未命名)")
                })
            } catch {
                lastError = error
            }
        }

        // 路 1（主）：空 query = 返回用户的所有知识库
        await searchPage("")

        // 路 2：仍然没有才试常见词
        if found.isEmpty {
            for q in ["知识库", "我的", "资料", "工作", "文档", "笔记"] {
                await searchPage(q)
                if !found.isEmpty { break }
            }
        }

        // 路 3：补充「可添加」列表（可能包含搜索漏掉的）
        do {
            let r = try await call(
                "wiki/v1/get_addable_knowledge_base_list",
                ["cursor": "", "limit": 50],
                as: AddableList.self
            )
            absorb((r.addableKnowledgeBaseList ?? []).map {
                ImaKnowledgeBase(id: $0.id, name: $0.name)
            })
        } catch {
            if found.isEmpty { lastError = error }
        }

        if found.isEmpty, let e = lastError { throw e }
        return found
    }

    /// 按关键词搜知识库（供手动兜底用）
    func searchKnowledgeBases(query: String) async throws -> [ImaKnowledgeBase] {
        let r = try await call(
            "wiki/v1/search_knowledge_base",
            ["query": query, "cursor": "", "limit": 20],
            as: SearchKBData.self
        )
        return (r.infoList ?? []).compactMap { h in
            guard let id = h.resolvedId, !id.isEmpty else { return nil }
            return ImaKnowledgeBase(id: id, name: h.resolvedName ?? "(未命名)")
        }
    }

    // MARK: - 浏览知识库内容

    private struct KnowledgeList: Decodable {
        let knowledgeList: [Item]?
        let isEnd: Bool?
        let nextCursor: String?
        struct Item: Decodable {
            let mediaId: String?
            let title: String?
            let name: String?
            let parentFolderId: String?
            let mediaType: Int?
        }
    }

    func browse(knowledgeBaseId: String, maxPages: Int = 5) async throws -> [ImaKnowledgeItem] {
        var out: [ImaKnowledgeItem] = []
        var cursor = ""
        for _ in 0..<maxPages {
            let r = try await call(
                "wiki/v1/get_knowledge_list",
                ["cursor": cursor, "limit": 50, "knowledge_base_id": knowledgeBaseId],
                as: KnowledgeList.self
            )
            for it in r.knowledgeList ?? [] {
                guard let mid = it.mediaId else { continue }
                out.append(
                    ImaKnowledgeItem(
                        mediaId: mid,
                        title: it.title ?? it.name ?? "(无标题)",
                        parentFolderId: it.parentFolderId,
                        mediaType: it.mediaType
                    )
                )
            }
            if r.isEnd == true { break }
            guard let next = r.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return out
    }

    // MARK: - 取原文

    private struct MediaInfoData: Decodable {
        let mediaType: Int?
        let urlInfo: URLInfo?
        let notebookExtInfo: NotebookInfo?
        struct URLInfo: Decodable {
            let url: String?
            let headers: [String: String]?
        }
        struct NotebookInfo: Decodable {
            let notebookId: String?
        }
    }

    private struct NoteContentData: Decodable {
        let content: String?
    }

    struct MediaContent {
        var mediaType: Int?
        /// ima 返回的本来就是文本（笔记等）
        var text: String?
        /// 原始文件字节 —— ima 对普通文档给的是这个，需要交给后端解析
        var data: Data?
        var filename: String = ""
        var mimeType: String = ""
        var failReason: String?
    }

    /// 取一条素材的正文。ima 返回的是解析后的文本，直接用即可。
    func fetchContent(mediaId: String) async throws -> MediaContent {
        let d = try await call("wiki/v1/get_media_info", ["media_id": mediaId], as: MediaInfoData.self)

        // 笔记类型：走笔记接口读正文（media_type = 11）
        if let noteId = d.notebookExtInfo?.notebookId, !noteId.isEmpty {
            do {
                let n = try await call(
                    "note/v1/get_doc_content",
                    ["note_id": noteId, "target_content_format": 0],   // 0 = 纯文本
                    as: NoteContentData.self
                )
                if let text = n.content, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return MediaContent(mediaType: d.mediaType, text: text, failReason: nil)
                }
                return MediaContent(mediaType: d.mediaType, text: nil,
                                    failReason: "这条笔记是空白的")
            } catch {
                return MediaContent(mediaType: d.mediaType, text: nil,
                                    failReason: "笔记读不到（\(error.localizedDescription)）")
            }
        }

        guard let urlStr = d.urlInfo?.url, let url = URL(string: urlStr) else {
            return MediaContent(mediaType: d.mediaType, text: nil,
                                failReason: "ima 没有给出可访问的原文链接")
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        for (k, v) in d.urlInfo?.headers ?? [:] { req.setValue(v, forHTTPHeaderField: k) }

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return MediaContent(mediaType: d.mediaType, text: nil,
                                failReason: "下载原文失败（HTTP \(http.statusCode)）")
        }
        let http = resp as? HTTPURLResponse
        let ctype = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
        let disp = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let fname = Self.filename(from: disp, url: url, ctype: ctype)

        if let s = String(data: data, encoding: .utf8), !looksBinary(data, ctype: ctype) {
            return MediaContent(mediaType: d.mediaType, text: s,
                                filename: fname, mimeType: ctype, failReason: nil)
        }
        // ← 原始文件：交给后端解析
        return MediaContent(mediaType: d.mediaType, text: nil, data: data,
                            filename: fname, mimeType: ctype, failReason: nil)
    }

    /// 文件名推断：Content-Disposition → URL 路径 → 按 MIME 猜
    private static func filename(from disposition: String, url: URL, ctype: String) -> String {
        if let r = disposition.range(of: "filename=", options: .caseInsensitive) {
            var name = String(disposition[r.upperBound...])
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \";'"))
            if let semi = name.firstIndex(of: ";") { name = String(name[..<semi]) }
            if !name.isEmpty { return name }
        }
        let last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if !last.isEmpty, last.contains(".") { return last }

        let ext: String
        if ctype.contains("pdf") { ext = "pdf" }
        else if ctype.contains("word") || ctype.contains("officedocument.word") { ext = "docx" }
        else if ctype.contains("presentation") { ext = "pptx" }
        else if ctype.contains("spreadsheet") || ctype.contains("excel") { ext = "xlsx" }
        else if ctype.contains("html") { ext = "html" }
        else { ext = "txt" }
        return (last.isEmpty ? "ima" : last) + "." + ext
    }

    private func looksBinary(_ data: Data, ctype: String) -> Bool {
        if ctype.contains("pdf") || ctype.contains("octet-stream")
            || ctype.contains("officedocument") || ctype.contains("image/") {
            return true
        }
        let head = data.prefix(8)
        if head.starts(with: [0x25, 0x50, 0x44, 0x46]) { return true }   // %PDF
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return true }   // zip/docx
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }   // png
        return false
    }

    // MARK: - 知识库内搜索（粗筛）

    private struct SearchKnowledgeData: Decodable {
        let infoList: [Hit]?
        struct Hit: Decodable {
            let mediaId: String?
            let title: String?
            let highlightContent: String?
        }
    }

    func search(knowledgeBaseId: String, query: String, limit: Int = 20) async throws -> [ImaKnowledgeItem] {
        let r = try await call(
            "wiki/v1/search_knowledge",
            ["query": query, "cursor": "", "knowledge_base_id": knowledgeBaseId],
            as: SearchKnowledgeData.self
        )
        var out: [ImaKnowledgeItem] = []
        for h in r.infoList ?? [] {
            guard let mid = h.mediaId else { continue }
            if !out.contains(where: { $0.mediaId == mid }) {
                out.append(ImaKnowledgeItem(mediaId: mid, title: h.title ?? "(无标题)",
                                            parentFolderId: nil, mediaType: nil))
            }
        }
        return Array(out.prefix(limit))
    }

    // MARK: - 笔记模块（openapi/note/v1）
    //
    // 官方规格要点：
    //   · get_doc_content 的 target_content_format：0=纯文本（推荐，1=MARKDOWN 不支持）
    //   · import_doc / append_doc 的 content_format 固定为 1（MARKDOWN）
    //   · list_note 的 limit ≤ 20；list_notebook 首页 cursor 必须传 "0"
    //   · search_note 用 start/end 翻页，两者相差不超过 20
    //   · 读取笔记内容要求「用户是笔记作者」

    private struct NoteListData: Decodable {
        let noteBookList: [NoteBookInfo]?
        let noteFolderInfos: [NoteFolderInfo]?
        let searchNoteInfos: [SearchHit]?
        let isEnd: Bool?
        let nextCursor: String?

        struct NoteBookInfo: Decodable {
            let noteId: String?
            let title: String?
            let summary: String?
            let modifyTime: Int64?
            let createTime: Int64?
        }
        struct NoteFolderInfo: Decodable {
            let folderId: String?
            let name: String?
            let noteNumber: Int64?
        }
        struct SearchHit: Decodable {
            let noteBookInfo: NoteBookInfo?
        }
    }

    /// 把一篇已存在的笔记关联进知识库
    /// （add_knowledge + media_type=11 + note_info.content_id）
    func addNoteToKnowledgeBase(noteId: String, knowledgeBaseId: String, title: String) async throws {
        _ = try await call(
            "wiki/v1/add_knowledge",
            [
                "media_type": 11,
                "note_info": ["content_id": noteId],
                "title": title,
                "knowledge_base_id": knowledgeBaseId,
            ],
            as: AddKnowledgeData.self
        )
    }

    private struct AddKnowledgeData: Decodable {
        let mediaId: String?
    }

    private struct NoteIdData: Decodable {
        let noteId: String?
    }

    /// 列出笔记（不指定笔记本就是全部笔记）
    func listNotes(limit: Int = 20) async throws -> [ImaNote] {
        let r = try await call(
            "note/v1/list_note",
            ["cursor": "", "limit": min(limit, 20), "sort_type": 0],
            as: NoteListData.self
        )
        return (r.noteBookList ?? []).compactMap(Self.toNote)
    }

    /// 搜索笔记。searchContent=true 时连正文一起搜，否则只搜标题。
    func searchNotes(query: String, searchContent: Bool = true, limit: Int = 20) async throws -> [ImaNote] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: [String: Any] = [
            "search_type": searchContent ? 1 : 0,
            "sort_type": 0,
            "start": 0,
            "end": min(limit, 20),
        ]
        if !q.isEmpty {
            body["query_info"] = searchContent ? ["content": q] : ["title": q]
        }
        let r = try await call("note/v1/search_note", body, as: NoteListData.self)
        return (r.searchNoteInfos ?? []).compactMap { Self.toNote($0.noteBookInfo) }
    }

    /// 笔记本列表
    func listNotebooks(limit: Int = 20) async throws -> [ImaNotebook] {
        let r = try await call(
            "note/v1/list_notebook",
            ["cursor": "0", "limit": min(limit, 20)],   // 首页 cursor 必须是 "0"
            as: NoteListData.self
        )
        return (r.noteFolderInfos ?? []).compactMap { f in
            guard let id = f.folderId, !id.isEmpty else { return nil }
            return ImaNotebook(id: id, name: f.name ?? "(未命名)", noteCount: f.noteNumber ?? 0)
        }
    }

    /// 读取笔记纯文本
    func getNoteContent(noteId: String) async throws -> String {
        let n = try await call(
            "note/v1/get_doc_content",
            ["note_id": noteId, "target_content_format": 0],
            as: NoteContentData.self
        )
        return n.content ?? ""
    }

    /// 新建笔记（Markdown），返回新笔记 ID
    func createNote(markdown: String, notebookName: String? = nil) async throws -> String {
        var body: [String: Any] = ["content_format": 1, "content": markdown]
        if let n = notebookName, !n.isEmpty { body["folder_name"] = n }
        let r = try await call("note/v1/import_doc", body, as: NoteIdData.self)
        guard let id = r.noteId, !id.isEmpty else { throw ImaError.decoding("新建笔记没有返回 note_id") }
        return id
    }

    /// 追加内容到已有笔记
    func appendToNote(noteId: String, markdown: String) async throws {
        _ = try await call(
            "note/v1/append_doc",
            ["note_id": noteId, "content_format": 1, "content": markdown],
            as: NoteIdData.self
        )
    }

    private static func toNote(_ n: NoteListData.NoteBookInfo?) -> ImaNote? {
        guard let n, let id = n.noteId, !id.isEmpty else { return nil }
        return ImaNote(noteId: id,
                       title: n.title ?? "(无标题)",
                       summary: n.summary ?? "",
                       modifyTime: n.modifyTime ?? n.createTime)
    }

    // MARK: - 诊断（看接口原始返回，用于排查"连不上/列不出"）

    struct DiagLine: Identifiable {
        let id = UUID()
        var title: String
        var ok: Bool
        var body: String
    }

    /// 不解析、直接把原始响应文本返回，方便看看到底返回了什么
    private func rawCall(_ path: String, _ body: [String: Any]) async -> (Int, String) {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue(clientId, forHTTPHeaderField: "ima-openapi-clientid")
        req.setValue(apiKey, forHTTPHeaderField: "ima-openapi-apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return (code, String(data: data, encoding: .utf8) ?? "<二进制>")
        } catch {
            return (-1, "请求异常：\(error.localizedDescription)")
        }
    }

    /// 取一条素材，判断 ima 返回的是解析后的文本还是原始文件
    private func probeMedia(_ item: ImaKnowledgeItem) async -> (String, String) {
        let (code, infoText) = await rawCall("wiki/v1/get_media_info", ["media_id": item.mediaId])
        var log = "media_id = \(item.mediaId)\n媒体类型 = \(item.typeLabel)\n"
            + "get_media_info → HTTP \(code)\n" + String(infoText.prefix(500))

        if let c = try? await fetchContent(mediaId: item.mediaId) {
            if let t = c.text {
                return ("**文本**（ima 已解析，直接可用）\n前 200 字：\(String(t.prefix(200)))", log)
            }
            if let d = c.data {
                return ("**原始文件**（\(c.filename)，\(d.count / 1024)KB，\(c.mimeType)）\n"
                        + "→ 需要交给后端解析", log)
            }
            if let f = c.failReason { return ("拿不到：\(f)", log) }
        }
        return ("获取失败", log)
    }

    /// 依次打一遍关键接口，把原始返回带回来
    func diagnose(knowledgeBaseId: String? = nil) async -> [DiagLine] {
        var out: [DiagLine] = []

        let checks: [(String, String, [String: Any])] = [
            ("① 可添加的知识库 get_addable_knowledge_base_list",
             "wiki/v1/get_addable_knowledge_base_list",
             ["cursor": "", "limit": 20]),
            ("② 搜知识库（空关键词）search_knowledge_base",
             "wiki/v1/search_knowledge_base",
             ["query": "", "cursor": "", "limit": 20]),
            ("③ 搜知识库（关键词=知识库）",
             "wiki/v1/search_knowledge_base",
             ["query": "知识库", "cursor": "", "limit": 20]),
            ("④ 我的笔记 list_note",
             "note/v1/list_note",
             ["cursor": "", "limit": 10, "sort_type": 0]),
        ]

        // ⑤ 取一条真实素材，看 ima 给的是「文本」还是「原始文件」
        if let kb = knowledgeBaseId, !kb.isEmpty {
            if let first = (try? await browse(knowledgeBaseId: kb, maxPages: 1))?.first {
                let (mc, listText) = await probeMedia(first)
                out.append(DiagLine(
                    title: "⑤ 素材内容形态：\(first.title)",
                    ok: mc.contains("文本"),
                    body: listText + "\n>>> 结论：" + mc
                ))
            } else {
                out.append(DiagLine(title: "⑤ 素材内容形态", ok: false,
                                    body: "这个知识库里没读到条目"))
            }
        }

        // ⑥ 探测：到底有没有「对话 / 智能体」类接口
        //    判据：接口不存在会返回 110012（接口无效）或 HTTP 404；
        //          存在但参数不对会返回 110001（参数非法）。
        let probes: [(String, String)] = [
            ("wiki/v1/chat", "对话"),
            ("wiki/v1/ask", "提问"),
            ("wiki/v1/agent", "智能体"),
            ("wiki/v1/chat_completion", "对话补全"),
            ("agent/v1/chat", "智能体对话"),
            ("agent/v1/conversation", "会话"),
            ("openapi/list_docs", "技能包示例里出现过的"),
        ]
        var found: [String] = []
        for (path, label) in probes {
            let (code, text) = await rawCall(path, ["query": "测试", "message": "测试", "limit": 10])
            let invalid = code == 404 || text.contains("\"code\":110012")
            let existed = !invalid
            if existed { found.append("\(label)(\(path)) → HTTP \(code)") }
            out.append(DiagLine(
                title: "⑥ 接口探测 · \(label)  \(path)",
                ok: false,
                body: existed
                    ? "⚠️ 这个路径**存在**（不是 404/110012）：HTTP \(code)\n\(String(text.prefix(300)))"
                    : "不存在（HTTP \(code) / 接口无效）"
            ))
        }
        out.append(DiagLine(
            title: "⑥ 探测总结",
            ok: false,
            body: found.isEmpty
                ? "所有对话类路径都不存在 → ima OpenAPI 没有对话/智能体接口"
                : "发现可能存在对话能力的路径：\n" + found.joined(separator: "\n")
        ))

        for (title, path, body) in checks {
            let (code, text) = await rawCall(path, body)
            let ok = code == 200 && text.contains("\"code\":0")
            var summary = ""
            // 顺手把「解析出几条」也报出来，一眼就能看出是接口问题还是解析问题
            if path.contains("knowledge_base") {
                let n = text.components(separatedBy: "\"name\":").count - 1
                    + text.components(separatedBy: "\"kb_name\":").count - 1
                summary = "\n>>> 本次解析到 \(n) 个知识库"
            }
            out.append(DiagLine(title: title, ok: ok,
                                body: "HTTP \(code)" + summary + "\n" + String(text.prefix(1100))))
        }
        return out
    }
}
