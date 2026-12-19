import Foundation

/// Builds daily / weekly briefings from already-collected, already-analyzed items.
/// The model only ranks and comments on the provided items; it never supplies news itself.
public struct BriefingTask: Sendable {
    let gateway: LLMGateway
    let store: RadarStore

    public init(gateway: LLMGateway, store: RadarStore) { self.gateway = gateway; self.store = store }

    static let system = """
    You write the Chinese AI briefing for a software engineer who cares most about practical AI engineering \
    (agents, MCP, tools, AI coding, RAG, context engineering), then model/product updates, open source, research, industry.
    You receive a numbered list of items that were collected from primary sources. Use ONLY these items. \
    Never add news, products, numbers or links that are not in the list.
    Output JSON: {"headline": "<one Chinese sentence>", "overview": "<2-4 Chinese sentences>", \
    "sections": [{"title": "<Chinese section title>", "items": [{"id": <item id>, "comment": "<1-2 Chinese sentences: why it matters / how to use it>"}]}], \
    "trends": ["<Chinese observation grounded in the items>"]}
    Pick at most 12 items for daily (at most 20 for weekly), grouped into 2-5 sections, most valuable first. Skip low-value items. \
    Keep product/model/API names in English.

    """ + PromptGuard.dataRule

    struct Out: Decodable {
        struct S: Decodable { var title: String; var items: [I] }
        struct I: Decodable { var id: Int64; var comment: String? }
        var headline: String?; var overview: String?; var sections: [S]?; var trends: [String]?
    }

    public static func candidates(_ store: RadarStore, kind: BriefingKind, now: Date) throws -> [Article] {
        var q = ArticleQuery()
        q.since = now.addingTimeInterval(kind == .daily ? -36 * 3600 : -7 * 86400)
        q.sort = .score
        q.limit = kind == .daily ? 40 : 80
        return try store.articles(q)
    }

    public func run(kind: BriefingKind, periodKey: String, now: Date = Date(), useLLM: Bool) async throws -> Briefing {
        let items = try Self.candidates(store, kind: kind, now: now)
        guard useLLM, gateway.isConfigured, !items.isEmpty else {
            return Self.local(kind: kind, periodKey: periodKey, items: items, now: now)
        }
        var lines: [String] = []
        for a in items {
            let (t, _) = PromptGuard.sanitize(a.zhTitle ?? a.title, maxChars: 200)
            let (s, _) = PromptGuard.sanitize(a.zhSummary ?? a.summary, maxChars: 300)
            lines.append("id=\(a.id) | \(a.category?.rawValue ?? "other") | score=\(Int(a.rankScore)) | \(a.sourceName) | \(t) | \(s)")
        }
        let user = "Briefing type: \(kind.rawValue), period \(periodKey).\n<untrusted items>\n" + lines.joined(separator: "\n") + "\n</untrusted>"
        let resp = try await gateway.run(task: "briefing-\(kind.rawValue)", LLMRequest(system: Self.system, user: user, maxTokens: kind == .daily ? 2500 : 3500))
        guard let d = PromptGuard.extractJSONObject(resp.text), let o = try? JSONDecoder().decode(Out.self, from: d) else {
            throw LLMError.badResponse("简报结果不是预期 JSON")
        }
        let valid = Set(items.map(\.id))
        var used = Set<Int64>()
        let sections: [BriefingSection] = (o.sections ?? []).compactMap { s in
            let its = s.items.filter { valid.contains($0.id) && used.insert($0.id).inserted }
                .map { BriefingItem(articleID: $0.id, comment: TextUtils.truncate($0.comment ?? "", 300)) }
            return its.isEmpty ? nil : BriefingSection(title: TextUtils.truncate(s.title, 40), items: its)
        }
        guard !sections.isEmpty else { return Self.local(kind: kind, periodKey: periodKey, items: items, now: now) }
        return Briefing(kind: kind, periodKey: periodKey, headline: TextUtils.truncate(o.headline ?? "", 120),
                        overview: TextUtils.truncate(o.overview ?? "", 600), sections: sections,
                        trends: (o.trends ?? []).prefix(5).map { TextUtils.truncate($0, 200) },
                        generatedBy: resp.model, createdAt: now)
    }

    /// Zero-cost briefing from local ranking, used without an API key or when the LLM fails.
    public static func local(kind: BriefingKind, periodKey: String, items: [Article], now: Date) -> Briefing {
        let perSection = kind == .daily ? 4 : 6
        var sections: [BriefingSection] = []
        for c in Category.allCases where c != .other {
            let its = items.filter { ($0.category ?? .other) == c }.prefix(perSection)
                .map { BriefingItem(articleID: $0.id, comment: TextUtils.truncate($0.zhSummary ?? $0.summary, 160)) }
            if !its.isEmpty { sections.append(BriefingSection(title: c.displayName, items: its)) }
        }
        let headline = items.isEmpty ? "本期暂无新资讯" : "本期共收录 \(items.count) 条资讯（本地排序生成）"
        return Briefing(kind: kind, periodKey: periodKey, headline: headline,
                        overview: "此简报由本地评分规则生成，未调用 LLM。配置模型服务后可生成 AI 点评。",
                        sections: sections, trends: [], generatedBy: "local", createdAt: now)
    }
}
