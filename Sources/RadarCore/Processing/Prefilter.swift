import Foundation

/// Local, zero-cost scoring used to decide what is worth sending to the LLM.
public enum Prefilter {
    public static let filterThreshold = 25.0

    static let highValue: [(String, Double)] = [
        ("agent", 6), ("agentic", 6), ("multi-agent", 6), ("mcp", 7), ("model context protocol", 7), ("tool call", 6),
        ("tool use", 6), ("function calling", 6), ("skills", 4), ("context engineering", 8), ("memory", 4), ("rag", 6),
        ("retrieval", 4), ("claude code", 8), ("codex", 7), ("gemini cli", 7), ("cursor", 5), ("copilot", 5),
        ("coding", 5), ("prompt", 4), ("harness", 5), ("computer use", 7), ("browser use", 7), ("automation", 3),
        ("best practice", 5), ("how we", 4), ("lessons", 3), ("evals", 5), ("evaluation", 4), ("benchmark", 3),
        ("sdk", 5), ("api", 4), ("open source", 4), ("open-source", 4), ("open weights", 5), ("release", 3),
        ("launch", 3), ("introducing", 3), ("inference", 3), ("pricing", 4), ("cost", 2), ("latency", 3),
        ("fine-tun", 3), ("enterprise", 2), ("fintech", 4), ("bank", 3), ("software engineering", 5), ("workflow", 3),
        ("tutorial", 4), ("guide", 3), ("cookbook", 5),
    ]
    static let lowValue: [String] = [
        "webinar", "sponsored", "giveaway", "register now", "join us at", "partner spotlight", "we're hiring",
        "customer story", "case study:", "podcast episode", "save the date", "% off", "black friday", "summit recap",
    ]

    public static func score(_ item: RawItem, source: SourceConfig, now: Date = Date()) -> Double {
        var s = 30.0 + Double(source.priority) * 8
        switch source.group {
        case .official: s += 10
        case .release, .newsletter: s += 5
        case .evaluation: s += 3
        case .community, .research: break
        }
        let hay = (item.title + " " + item.summary.prefix(500)).lowercased()
        var kw = 0.0
        for (k, w) in highValue where hay.contains(k) { kw += w }
        s += min(kw, 30)
        for k in lowValue where hay.contains(k) { s -= 20 }
        let engagement = Double(item.extra["points"] ?? item.extra["stars"] ?? item.extra["upvotes"] ?? item.extra["likes"] ?? "0") ?? 0
        if engagement > 0 { s += min(15, log10(engagement + 1) * 5) }
        if item.title.count < 12 { s -= 5 }
        if let p = item.publishedAt, now.timeIntervalSince(p) > 3 * 86400 { s -= 10 }
        // Patch releases (x.y.z where z>0) of tools are usually low signal unless they mention features.
        if source.group == .release, item.title.range(of: "\\d+\\.\\d+\\.[1-9]\\d*", options: .regularExpression) != nil { s -= 12 }
        return max(0, min(100, s))
    }

    public static func guessCategory(_ item: RawItem, source: SourceConfig) -> Category {
        switch source.kind {
        case .githubSearch, .hfTrendingModels: return .opensource
        case .openRouterModels: return .models
        case .hfDailyPapers: return .research
        default: break
        }
        if source.group == .research { return .research }
        if source.group == .release { return .engineering }
        let t = (item.title + " " + item.summary.prefix(300)).lowercased()
        if ["agent", "mcp", "coding", "prompt", "rag", "workflow", "tool", "sdk", "how to", "guide", "build"].contains(where: t.contains) { return .engineering }
        if ["model", "gpt", "claude", "gemini", "launch", "introducing", "release", "available"].contains(where: t.contains) { return .models }
        if ["open source", "open-source", "github", "library", "framework"].contains(where: t.contains) { return .opensource }
        if ["paper", "research", "arxiv", "we propose", "study"].contains(where: t.contains) { return .research }
        if ["funding", "acquire", "partnership", "policy", "regulation", "revenue", "billion"].contains(where: t.contains) { return .industry }
        return .other
    }
}

public enum Dedup {
    /// Content hash on normalized title + start of body. Catches the same article under different URLs.
    public static func contentHash(_ item: RawItem) -> String {
        let title = TextUtils.collapseWhitespace(item.title.lowercased())
        let body = TextUtils.collapseWhitespace(String((item.content.isEmpty ? item.summary : item.content).prefix(400)).lowercased())
        return TextUtils.sha256(title + "|" + body)
    }

    /// Finds an existing cluster for cross-source aggregation (same event reported by several sources).
    public struct Candidate: Sendable {
        public var id: Int64, cluster: Int64?, title: String, sourceID: String
        public init(id: Int64, cluster: Int64?, title: String, sourceID: String) {
            self.id = id; self.cluster = cluster; self.title = title; self.sourceID = sourceID
        }
    }

    /// Only items from a DIFFERENT source join a cluster: two posts from one source are two articles
    /// (e.g. "Part 1" / "Part 2", or the same announcement for two SDKs).
    public static func findCluster(title: String, sourceID: String, candidates: [Candidate], threshold: Double = 0.6) -> Int64? {
        let t = TextUtils.tokens(title)
        guard t.count >= 4 else { return nil }
        var best: (Double, Int64)?
        let blocked = Set(candidates.filter { $0.sourceID == sourceID }.map { $0.cluster ?? $0.id })
        for c in candidates where c.sourceID != sourceID && !blocked.contains(c.cluster ?? c.id) {
            let o = TextUtils.tokens(c.title)
            guard o.count >= 4 else { continue }
            let j = TextUtils.jaccard(t, o)
            if j >= threshold, j > (best?.0 ?? 0) { best = (j, c.cluster ?? c.id) }
        }
        return best?.1
    }
}
