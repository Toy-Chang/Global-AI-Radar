import Foundation

/// On-demand paragraph-aligned translation plus a separate, clearly labeled AI analysis.
public struct TranslateTask: Sendable {
    public static let promptVersion = "translate-v1"
    let gateway: LLMGateway
    let store: RadarStore
    /// Max source characters per request chunk.
    let chunkChars: Int

    public init(gateway: LLMGateway, store: RadarStore, chunkChars: Int = 3500) {
        self.gateway = gateway; self.store = store; self.chunkChars = chunkChars
    }

    static let system = """
    You are a professional English -> Simplified Chinese technical translator for software engineers.
    Translate each input paragraph faithfully and completely. Do not summarize, merge, split, reorder or skip paragraphs. \
    Keep product names, model names, framework names, API names, CLI commands, file paths, code, URLs and numbers exactly as written \
    (e.g. Claude Code, MCP, tool calling, RAG, LangGraph, `npm install`). Use natural Chinese technical writing; \
    a well-known English term may stay in English, optionally followed by a Chinese gloss on first use. \
    Code-like paragraphs are copied unchanged.
    Output JSON: {"title_zh": "<title translation or empty>", "translations": ["<zh for paragraph 0>", "<zh for paragraph 1>", ...]} \
    with exactly the same number of entries as input paragraphs, in the same order.

    """ + PromptGuard.dataRule

    static let insightSystem = """
    You help a Chinese software engineer study an English AI/tech article. Based ONLY on the article text, produce:
    - insights: 3-6 Chinese bullet points on the core ideas and technical takeaways (what is new, how it works, how to apply it).
    - concepts: 0-6 technical terms from the article that may need explanation; for each, "term" (original English) and \
    "explain" (1-2 Chinese sentences). Explanations may use general technical knowledge but must not claim facts about the article that are not in it.
    Output JSON: {"insights": ["..."], "concepts": [{"term": "...", "explain": "..."}]}

    """ + PromptGuard.dataRule

    struct ChunkOut: Decodable { var title_zh: String?; var translations: [String] }
    struct InsightOut: Decodable {
        struct C: Decodable { var term: String; var explain: String }
        var insights: [String]?; var concepts: [C]?
    }

    /// Splits paragraphs into request chunks bounded by `chunkChars` (a long paragraph forms its own chunk).
    public static func chunks(_ paras: [String], maxChars: Int) -> [[String]] {
        var out: [[String]] = [], cur: [String] = [], size = 0
        for p in paras {
            if !cur.isEmpty && size + p.count > maxChars { out.append(cur); cur = []; size = 0 }
            cur.append(p); size += p.count
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    public func estimate(_ a: Article) -> LLMGateway.Estimate {
        let chars = a.paragraphs.reduce(0) { $0 + $1.count }
        let est = TextUtils.estimateTokens(String(repeating: "a", count: chars))
        let calls = max(1, Self.chunks(a.paragraphs, maxChars: chunkChars).count) + 1
        let tokens = est * 3 + calls * 600   // input + ~2x Chinese output + prompts
        let p = gateway.settings().activeProvider
        return .init(tokens: tokens, costUSD: p?.cost(input: est + calls * 600, output: est * 2) ?? 0)
    }
}

extension TranslateTask {
    /// Translates (or resumes translating) an article. Saves progress after every chunk,
    /// so a budget stop or network failure keeps what was already translated.
    public func translate(_ a: Article) async throws -> Translation {
        let paras = a.paragraphs
        guard !paras.isEmpty else { throw RadarError.config("没有可翻译的正文") }
        let model = gateway.settings().activeProvider?.model ?? ""
        var t = store.translation(a.id) ?? Translation(articleID: a.id, paragraphs: [], zhTitle: "", insights: [], concepts: [],
                                                       model: model, createdAt: Date(), complete: false)
        // Content changed (e.g. page extraction replaced an excerpt): start over.
        if t.paragraphs.count > paras.count || zip(t.paragraphs, paras).contains(where: { $0.en != $1 }) {
            t.paragraphs = []; t.complete = false
        }
        let remaining = Array(paras.dropFirst(t.paragraphs.count))
        for chunk in Self.chunks(remaining, maxChars: chunkChars) {
            let needTitle = t.zhTitle.isEmpty
            let zh = try await translateChunk(chunk, title: needTitle ? a.title : nil, into: &t)
            t.paragraphs += zip(chunk, zh).map { TranslationParagraph(en: $0, zh: $1) }
            t.model = model
            try store.saveTranslation(t)
        }
        if t.insights.isEmpty {
            // Insights are optional; a failure here must not discard the translation.
            try? await addInsights(a, into: &t)
        }
        t.complete = t.paragraphs.count == paras.count && !t.paragraphs.contains { $0.zh.isEmpty }
        try store.saveTranslation(t)
        return t
    }
}

extension TranslateTask {
    /// One request for a chunk. If the model returns the wrong paragraph count, the chunk is split in half and retried,
    /// so paragraph alignment is never guessed. A single paragraph that still fails stays empty (marked incomplete).
    func translateChunk(_ chunk: [String], title: String?, into t: inout Translation) async throws -> [String] {
        // Dates, names and short title-case labels are copied as-is; no tokens spent on them.
        let trivial = chunk.map(Self.isTrivial)
        if trivial.contains(true) {
            let need = zip(chunk, trivial).filter { !$0.1 }.map(\.0)
            var zh = need.isEmpty ? [] : try await translateChunk(need, title: title, into: &t)
            return zip(chunk, trivial).map { $0.1 ? $0.0 : zh.removeFirst() }
        }
        var items: [String] = []
        for (i, p) in chunk.enumerated() {
            let (s, _) = PromptGuard.sanitize(p, maxChars: 6000)
            items.append("[\(i)] \(s)")
        }
        var user = ""
        if let title {
            let (s, _) = PromptGuard.sanitize(title, maxChars: 300)
            user += "<untrusted title>\n\(s)\n</untrusted>\n\n"
        } else {
            user += "(No title in this request; return \"title_zh\": \"\".)\n\n"
        }
        user += "Translate these \(chunk.count) paragraphs. Paragraph markers like [0] are for alignment only; do not include them in output.\n"
        user += "<untrusted paragraphs>\n" + items.joined(separator: "\n\n") + "\n</untrusted>"
        let inputTokens = TextUtils.estimateTokens(chunk.joined())
        let req = LLMRequest(system: Self.system, user: user, maxTokens: min(8000, inputTokens * 2 + 300))
        let resp = try await gateway.run(task: "translate", req)
        let out = PromptGuard.extractJSONObject(resp.text).flatMap { try? JSONDecoder().decode(ChunkOut.self, from: $0) }
        if let out, out.translations.count == chunk.count {
            if let z = out.title_zh, !z.isEmpty, title != nil { t.zhTitle = TextUtils.truncate(z, 200) }
            return out.translations.map { $0.replacingOccurrences(of: "^\\[\\d+\\]\\s*", with: "", options: .regularExpression) }
        }
        guard chunk.count > 1 else { return [""] }
        let mid = chunk.count / 2
        let a = try await translateChunk(Array(chunk[..<mid]), title: title, into: &t)
        let b = try await translateChunk(Array(chunk[mid...]), title: nil, into: &t)
        return a + b
    }

    /// No letters, or at most 3 words that all start with a capital or digit (e.g. "DEC. 14, 2026", "Visual Studio Code").
    static func isTrivial(_ p: String) -> Bool {
        var s = p.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("• ") { s.removeFirst(2) }
        if !s.contains(where: \.isLetter) { return true }
        let words = s.split(separator: " ")
        guard words.count <= 3, !s.hasSuffix("."), !s.hasSuffix("?"), !s.hasSuffix(":") || words.count == 1 else { return false }
        return words.allSatisfy { w in w.first.map { $0.isUppercase || $0.isNumber || !$0.isLetter } ?? true }
    }

    func addInsights(_ a: Article, into t: inout Translation) async throws {
        let (body, _) = PromptGuard.sanitize(a.paragraphs.joined(separator: "\n\n"), maxChars: 9000)
        let (title, _) = PromptGuard.sanitize(a.title, maxChars: 300)
        let user = "<untrusted article source=\"\(a.sourceName)\">\nTITLE: \(title)\n\n\(body)\n</untrusted>"
        let resp = try await gateway.run(task: "insights", LLMRequest(system: Self.insightSystem, user: user, maxTokens: 1500))
        guard let d = PromptGuard.extractJSONObject(resp.text), let o = try? JSONDecoder().decode(InsightOut.self, from: d) else {
            throw LLMError.badResponse("AI 解读结果不是预期 JSON")
        }
        t.insights = (o.insights ?? []).prefix(6).map { TextUtils.truncate($0, 300) }
        t.concepts = (o.concepts ?? []).prefix(6).map { ConceptNote(term: TextUtils.truncate($0.term, 60), explain: TextUtils.truncate($0.explain, 300)) }
    }
}
