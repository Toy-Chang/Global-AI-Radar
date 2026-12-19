import Foundation

/// Classify, score and summarize collected items in batches.
public struct AnalyzeTask: Sendable {
    public static let promptVersion = "analyze-v1"
    let gateway: LLMGateway
    let store: RadarStore

    public init(gateway: LLMGateway, store: RadarStore) { self.gateway = gateway; self.store = store }

    static let system = """
    You are the analyst of "Global AI Radar", a personal AI-intelligence reader. The reader is a Chinese software engineer \
    (Java backend, AWS, RAG, AI agents) who values content that can be learned, reproduced, deployed or applied.

    For each item decide:
    - category: one of engineering (AI applications, AI coding, agents, MCP, tools, RAG, context engineering, engineering practice), \
    models (model releases, product updates, feature changes, API changes, pricing), opensource (open-source projects, frameworks, SDKs, ecosystem tools), \
    research (papers, architectures, academic results), industry (strategy, funding, policy, business), other.
    - score 0-100 = value to this reader. Guidance weights: engineering 40%, models 25%, opensource 20%, research 10%, industry 5%. \
    85+ = must read (major release, breakthrough, highly practical guide). 60-84 = worth reading. 40-59 = optional. <40 = low value \
    (marketing, rumors, duplicate news, leaderboard squabbles, minor patch releases, event promotion). A true research breakthrough may score highest.
    - zh_title: natural Simplified Chinese title. Keep product, model, framework, API and code names in English.
    - zh_summary: 1-3 Chinese sentences, only facts from the item.
    - key_points: 0-4 short Chinese bullet points with concrete technical takeaways (empty if the item has too little content).
    - tags: 1-5 short English tags (e.g. "MCP", "Claude Code", "RAG", "inference cost").

    Output JSON: {"items":[{"id":<number>,"category":"...","score":<int>,"zh_title":"...","zh_summary":"...","key_points":["..."],"tags":["..."]}]}
    Return one entry per input id.

    """ + PromptGuard.dataRule

    struct Out: Decodable {
        struct Item: Decodable {
            var id: Int64
            var category: String?
            var score: Double?
            var zh_title: String?
            var zh_summary: String?
            var key_points: [String]?
            var tags: [String]?
        }
        var items: [Item]
    }

    func cacheKey(_ a: Article, model: String) -> String {
        TextUtils.sha256("\(Self.promptVersion)|\(model)|\(a.contentHash)")
    }

    /// Returns ids analyzed successfully. Stops at the first budget / auth / balance error and rethrows it.
    @discardableResult
    public func run(_ articles: [Article], batchSize: Int = 8) async throws -> [Int64] {
        let model = (try? gateway.client().config.model) ?? ""
        var done: [Int64] = []
        var toSend: [Article] = []
        for a in articles {
            if let c = store.cached(cacheKey(a, model: model)), let r = decodeCached(c, a) {
                try store.saveAnalysis(a.id, r); done.append(a.id)
            } else { toSend.append(a) }
        }
        for start in stride(from: 0, to: toSend.count, by: batchSize) {
            let batch = Array(toSend[start..<min(start + batchSize, toSend.count)])
            do {
                done += try await analyzeBatch(batch)
            } catch let e as LLMError {
                switch e {
                case .badResponse, .badRequest:
                    for a in batch { try? store.setStatus(a.id, .failed, error: e.localizedDescription) }
                default: throw e
                }
            }
        }
        return done
    }

    func buildPrompt(_ batch: [Article]) -> (String, [Int64: Bool]) {
        var flags: [Int64: Bool] = [:]
        var parts: [String] = []
        for a in batch {
            let body = a.content.isEmpty ? a.summary : a.content
            let (t, f1) = PromptGuard.sanitize(a.title, maxChars: 300)
            let (b, f2) = PromptGuard.sanitize(body, maxChars: 900)
            flags[a.id] = f1 || f2
            let date = a.publishedAt.map { PeriodKey.day($0) } ?? "unknown"
            parts.append("<untrusted item id=\"\(a.id)\" source=\"\(a.sourceName)\" date=\"\(date)\">\nTITLE: \(t)\nTEXT: \(b)\n</untrusted>")
        }
        return ("Analyze these \(batch.count) items.\n\n" + parts.joined(separator: "\n\n"), flags)
    }

    func analyzeBatch(_ batch: [Article]) async throws -> [Int64] {
        let (user, flags) = buildPrompt(batch)
        let req = LLMRequest(system: Self.system, user: user, maxTokens: 350 * batch.count + 200)
        let resp = try await gateway.run(task: "analyze", req)
        guard let data = PromptGuard.extractJSONObject(resp.text), let out = try? JSONDecoder().decode(Out.self, from: data) else {
            throw LLMError.badResponse("分析结果不是预期 JSON")
        }
        let byID = Dictionary(batch.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ok: [Int64] = []
        for item in out.items {
            guard let a = byID[item.id] else { continue }   // ignore ids we did not send
            let r = Self.validate(item, model: resp.model, flag: flags[a.id] ?? false)
            try store.saveAnalysis(a.id, r)
            if let enc = try? JSONEncoder().encode(CachedResult(r)) { store.cache(cacheKey(a, model: gateway.settings().activeProvider?.model ?? ""), String(decoding: enc, as: UTF8.self)) }
            ok.append(a.id)
        }
        for a in batch where !ok.contains(a.id) { try? store.setStatus(a.id, .failed, error: "模型未返回该条结果") }
        return ok
    }

    static func validate(_ i: Out.Item, model: String, flag: Bool) -> RadarStore.AnalysisResult {
        func clean(_ s: String?, _ n: Int) -> String { TextUtils.truncate(TextUtils.collapseWhitespace(s ?? ""), n) }
        return RadarStore.AnalysisResult(
            category: Category(rawValue: (i.category ?? "").lowercased()) ?? .other,
            score: Int(max(0, min(100, i.score ?? 0)).rounded()),
            zhTitle: clean(i.zh_title, 140), zhSummary: clean(i.zh_summary, 420),
            keyPoints: (i.key_points ?? []).prefix(4).map { clean($0, 180) }.filter { !$0.isEmpty },
            tags: (i.tags ?? []).prefix(5).map { clean($0, 32) }.filter { !$0.isEmpty },
            model: model, injectionFlag: flag)
    }

    struct CachedResult: Codable {
        var category: String, score: Int, zhTitle: String, zhSummary: String, keyPoints: [String], tags: [String], model: String
        init(_ r: RadarStore.AnalysisResult) {
            category = r.category.rawValue; score = r.score; zhTitle = r.zhTitle; zhSummary = r.zhSummary
            keyPoints = r.keyPoints; tags = r.tags; model = r.model
        }
    }

    func decodeCached(_ s: String, _ a: Article) -> RadarStore.AnalysisResult? {
        guard let c = try? JSONDecoder().decode(CachedResult.self, from: Data(s.utf8)) else { return nil }
        return RadarStore.AnalysisResult(category: Category(rawValue: c.category) ?? .other, score: c.score, zhTitle: c.zhTitle,
                                         zhSummary: c.zhSummary, keyPoints: c.keyPoints, tags: c.tags, model: c.model + " (cache)",
                                         injectionFlag: a.injectionFlag)
    }
}
