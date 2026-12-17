import Foundation

/// 调我方薄后端。大模型 Key 只在后端，客户端从不接触。
actor APIClient {
    static let shared = APIClient()

    private var base: URL = URL(string: "http://127.0.0.1:8756")!
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    private init() {
        let cfg = URLSessionConfiguration.default
        // 默认给交互式请求用的短超时 —— 连不上时 30 秒内就报错，
        // 而不是让用户对着转圈干等 3 分钟。
        // 真正耗时的调用（生成简历、后端解析大文件）在各自方法里单独放宽。
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        // ⚠️ 关键：连不上时不要「等网络恢复后自动重试」。
        // 默认行为会让请求在后台一直挂着，既不返回也不报错 ——
        // 界面上就是「一直转圈」，用户以为卡死了。
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)

        decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
    }

    func setBaseURL(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: t.isEmpty ? "http://127.0.0.1:8756" : t) { base = u }
    }

    var baseURLString: String { base.absoluteString }

    enum APIError: LocalizedError {
        case badURL
        case server(Int, String)
        case decoding(String)
        case transport(String)

        var errorDescription: String? {
            switch self {
            case .badURL: return "后端地址不对"
            case .server(let c, let m): return m.isEmpty ? "后端返回错误（HTTP \(c)）" : m
            case .decoding(let s): return "数据格式对不上：\(s)"
            case .transport(let s):
                return "连不上后端。请确认后端已启动（\(s)）"
            }
        }
    }

    private struct ServerError: Decodable { let detail: String? }
    private struct ParseResponse: Decodable { let text: String }

    /// - Parameter timeout: 覆盖默认超时。**LLM 调用要显式给长时间**，
    ///   因为默认只有 30 秒（那是为了「连不上时快速报错」而设的）。
    /// 硬超时：不管底层在干什么，到点就抛错。
    ///
    /// `timeoutIntervalForRequest` 只管「两次数据到达之间的间隔」，
    /// 管不了 CFNetwork 在连接失败后的内部重试 —— 那种情况能挂几分钟。
    /// 所以这里自己掐表。
    private func withHardTimeout<T>(_ seconds: Double,
                                    _ op: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw APIError.transport("请求超时（\(Int(seconds)) 秒没有响应）")
            }
            guard let first = try await group.next() else {
                throw APIError.transport("请求未返回")
            }
            group.cancelAll()
            return first
        }
    }

    private func post<Body: Encodable, T: Decodable>(
        _ path: String, _ body: Body, as: T.Type, timeout: TimeInterval? = nil
    ) async throws -> T {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        if let timeout { req.timeoutInterval = timeout }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(body)

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await withHardTimeout(timeout ?? 30) {
                try await self.session.data(for: req)
            }
        } catch {
            throw APIError.transport(error.localizedDescription)
        }

        guard let http = resp as? HTTPURLResponse else { throw APIError.badURL }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? decoder.decode(ServerError.self, from: data))?.detail ?? ""
            throw APIError.server(http.statusCode, msg)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    // MARK: - 接口

    /// - Parameter timeout: 硬超时秒数。上传前探测用 3 秒，平时 8 秒。
    func health(timeout: TimeInterval = 8) async throws -> HealthResponse {
        let url = base.appendingPathComponent("api/health")
        let (data, _) = try await withHardTimeout(timeout) {
            try await self.session.data(from: url)
        }
        return try decoder.decode(HealthResponse.self, from: data)
    }

    /// 把原始文件发给后端解析成文本（ima 只给原始文件，解析在服务端做）
    func parseDocument(filename: String, mimeType: String, data: Data) async throws -> String {
        let boundary = "----ResumeAI" + UUID().uuidString
        var body = Data()

        func append(_ s: String) { body.append(Data(s.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"title\"\r\n\r\n")
        append(filename + "\r\n")

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mimeType.isEmpty ? "application/octet-stream" : mimeType)\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")

        var req = URLRequest(url: base.appendingPathComponent("api/parse"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 30

        let respData: Data
        let resp: URLResponse
        do { (respData, resp) = try await session.data(for: req) }
        catch { throw APIError.transport(error.localizedDescription) }

        guard let http = resp as? HTTPURLResponse else { throw APIError.badURL }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? decoder.decode(ServerError.self, from: respData))?.detail ?? ""
            throw APIError.server(http.statusCode, msg.isEmpty ? "解析失败" : msg)
        }
        return try decoder.decode(ParseResponse.self, from: respData).text
    }

    /// 问知识库 —— 访谈官不只收集资料，也要能回答用户的问题
    func ask(question: String, pages: [(title: String, body: String)]) async throws -> (answer: String, used: [String]) {
        struct Req: Encodable {
            var question: String
            var pages: [P]
            struct P: Encodable { var title: String; var body: String }
        }
        struct Resp: Decodable { var answer: String; var usedTitles: [String] }
        let r = Req(question: question, pages: pages.map { .init(title: $0.title, body: $0.body) })
        let out = try await post("api/ask", r, as: Resp.self, timeout: 120)
        return (out.answer, out.usedTitles)
    }

    /// 把素材整理成 wiki 页面（分类 + 归并 + 生成正文 + 建议双链）
    func toWiki(sources: [SourceDoc], existingPages: [(id: String, title: String, summary: String)]) async throws -> ToWikiResponse {
        struct Req: Encodable {
            var sources: [SourceDoc]
            var existingPages: [Existing]
            struct Existing: Encodable { var id: String; var title: String; var summary: String }
        }
        let req = Req(sources: sources,
                      existingPages: existingPages.map { .init(id: $0.id, title: $0.title, summary: $0.summary) })
        return try await post("api/to-wiki", req, as: ToWikiResponse.self, timeout: 90)
    }

    // MARK: - 访谈官操作简历 / 岗位推荐

    /// 把用户一句话交给访谈官解析成**动作**。真正执行在 App 侧。
    func agent(utterance: String,
               resumeSummary: [AgentResumeItem],
               pages: [ExistingPageBrief]) async throws -> AgentResponse {
        let req = AgentRequest(utterance: utterance, resumeSummary: resumeSummary, pages: pages)
        return try await post("api/agent", req, as: AgentResponse.self, timeout: 120)
    }

    /// 把几页内容**归纳成一页**。
    /// 只产出合并后的正文，**不删原页** —— 删页是不可逆的，交给用户在确认框里决定。
    func summarize(pages: [SummarizeSource], newTitle: String,
                   existingPages: [ExistingPageBrief]) async throws -> SummarizeResult {
        struct Req: Encodable {
            var pages: [SummarizeSource]
            var newTitle: String
            var existingPages: [ExistingPageBrief]
        }
        return try await post("api/summarize",
                              Req(pages: pages, newTitle: newTitle, existingPages: existingPages),
                              as: SummarizeResult.self, timeout: 180)
    }

    /// 按目标岗位润色一条要点。
    /// **数字门在后端跑**：新文字里出现素材中没有的数字会原样退回（`changed == false`）。
    func polish(bullet: String, jd: String, sourceText: String) async throws -> PolishResult {
        struct Req: Encodable { var bullet: String; var jd: String; var sourceText: String }
        return try await post("api/polish",
                              Req(bullet: bullet, jd: jd, sourceText: sourceText),
                              as: PolishResult.self, timeout: 120)
    }

    /// 空白简历时：让模型看知识库推荐值得投的岗位
    func suggestTarget(pages: [ExistingPageBrief]) async throws -> [SuggestedTarget] {
        let req = SuggestTargetRequest(pages: pages)
        return try await post("api/suggest-target", req,
                              as: SuggestTargetResponse.self, timeout: 120).suggestions
    }

    func extract(docs: [SourceDoc]) async throws -> [ExperienceAtom] {
        try await post("api/extract", ExtractRequest(docs: docs), as: ExtractResponse.self, timeout: 180).atoms
    }

    func generate(jd: String, title: String, company: String,
                  atoms: [ExperienceAtom], profile: PersonProfile) async throws -> Resume {
        let req = GenerateRequest(jd: jd, targetTitle: title, targetCompany: company,
                                  atoms: atoms, profile: profile)
        return try await post("api/generate", req, as: Resume.self, timeout: 300)
    }

    func interviewNext(jd: String, known: [ExperienceAtom],
                       history: [InterviewTurn], askedCount: Int) async throws -> InterviewQuestion {
        let req = InterviewNextRequest(jd: jd, knownAtoms: known, history: history, askedCount: askedCount)
        return try await post("api/interview/next", req, as: InterviewQuestion.self, timeout: 90)
    }

    func interviewAnswer(question: String, answer: String, jd: String) async throws -> [ExperienceAtom] {
        let req = InterviewAnswerRequest(question: question, answer: answer, jd: jd)
        return try await post("api/interview/answer", req, as: ExtractResponse.self, timeout: 120).atoms
    }
}
