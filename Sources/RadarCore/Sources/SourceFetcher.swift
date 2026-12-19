import Foundation

public struct FetchContext: Sendable {
    public var http: HTTPClient
    /// Returns true when a (normalized) URL is already stored, so adapters can skip page fetches.
    public var isKnown: @Sendable (String) -> Bool
    public var now: Date

    public init(http: HTTPClient, isKnown: @escaping @Sendable (String) -> Bool = { _ in false }, now: Date = Date()) {
        self.http = http; self.isKnown = isKnown; self.now = now
    }
}

/// Default topical keywords for broad sources (Hacker News, broad corporate feeds).
public let defaultAIKeywords = [
    "ai", "llm", "gpt", "claude", "gemini", "openai", "anthropic", "deepseek", "qwen", "llama", "mistral",
    "agent", "agents", "agentic", "mcp", "rag", "embedding", "transformer", "inference", "model", "models",
    "copilot", "codex", "cursor", "prompt", "fine-tun", "diffusion", "neural", "machine learning", "ml ",
    "hugging face", "vllm", "ollama", "gpu", "token", "reasoning", "benchmark", "multimodal", "chatbot",
]

public enum SourceFetcher {
    public static func fetch(_ s: SourceConfig, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let url = URL(string: s.url), url.scheme?.hasPrefix("http") == true else {
            throw RadarError.config("无效 URL: \(s.url)")
        }
        var items: [RawItem]
        switch s.kind {
        case .feed: items = try await fetchFeed(s, url, ctx)
        case .sitemap: items = try await fetchSitemap(s, url, ctx)
        case .htmlLinks: items = try await fetchHTMLLinks(s, url, ctx)
        case .hackerNews: items = try await fetchHN(s, ctx)
        case .githubSearch: items = try await fetchGitHub(s, ctx)
        case .hfDailyPapers: items = try await fetchHFPapers(s, url, ctx)
        case .hfTrendingModels: items = try await fetchHFModels(s, url, ctx)
        case .openRouterModels: items = try await fetchOpenRouter(s, url, ctx)
        }
        let kw = s.listOption("keywords").map { $0.lowercased() }
        if !kw.isEmpty { items = items.filter { matches($0, kw) } }
        return items.filter { !$0.url.isEmpty && !$0.title.isEmpty }
    }

    static func matches(_ item: RawItem, _ keywords: [String]) -> Bool {
        let hay = " " + (item.title + " " + item.summary.prefix(400)).lowercased() + " "
        return keywords.contains { k in
            if k.count <= 3 {
                // short keywords need word boundaries ("ai" must not match "said")
                return hay.range(of: "(^|[^a-z0-9])\(NSRegularExpression.escapedPattern(for: k))([^a-z0-9]|$)",
                                 options: .regularExpression) != nil
            }
            return hay.contains(k)
        }
    }

    static func maxAge(_ s: SourceConfig, _ ctx: FetchContext, _ def: Int) -> Date {
        ctx.now.addingTimeInterval(-Double(s.intOption("maxAgeDays", def)) * 86400)
    }

    // MARK: Feed

    static func fetchFeed(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        let data = try await ctx.http.get(url, accept: "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.8")
        let entries = try FeedParser.parse(data)
        let cutoff = maxAge(s, ctx, 30)
        let forcedOrigin = s.option("origin").flatMap(ContentOrigin.init(rawValue:))
        var out: [RawItem] = []
        for e in entries {
            let date = DateParser.parse(e.published ?? e.updated)
            if let d = date, d < cutoff { continue }
            let summaryText = TextUtils.truncate(HTMLText.plainText(fromHTML: e.summaryHTML), 1500)
            let contentParas = e.contentHTML.isEmpty ? [] : HTMLText.paragraphs(fromHTML: e.contentHTML)
            let contentText = contentParas.joined(separator: "\n\n")
            var origin: ContentOrigin
            var content: String
            if contentText.count > 1200 {
                origin = .feedFull; content = contentText
            } else if !summaryText.isEmpty || !contentText.isEmpty {
                let best = contentText.count > summaryText.count ? contentText : HTMLText.paragraphs(fromHTML: e.summaryHTML).joined(separator: "\n\n")
                origin = best.count > 1200 ? .feedFull : .feedExcerpt; content = best
            } else {
                origin = .metadata; content = ""
            }
            if let f = forcedOrigin { origin = f }
            let title = TextUtils.collapseWhitespace(HTMLText.decodeEntities(e.title))
            out.append(RawItem(url: e.link, title: title, author: e.author, publishedAt: date,
                               summary: TextUtils.truncate(summaryText.isEmpty ? contentText : summaryText, 600),
                               content: content, origin: origin))
        }
        out.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        return Array(out.prefix(s.intOption("maxItems", 25)))
    }

    // MARK: Sitemap

    static let locRegex = try! NSRegularExpression(
        pattern: "<loc>\\s*([^<]+?)\\s*</loc>(?:\\s*<lastmod>\\s*([^<]+?)\\s*</lastmod>)?", options: [])

    public static func parseSitemap(_ xml: String) -> [(String, Date?)] {
        let ns = xml as NSString
        return locRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { m in
            let loc = ns.substring(with: m.range(at: 1))
            let lm = m.range(at: 2).location != NSNotFound ? DateParser.parse(ns.substring(with: m.range(at: 2))) : nil
            return (HTMLText.decodeEntities(loc), lm)
        }
    }

    static func fetchSitemap(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let prefix = s.option("pathPrefix") else { throw RadarError.config("Sitemap 源需要 pathPrefix 选项") }
        let xml = try await ctx.http.getString(url)
        let excludes = s.listOption("exclude")
        let cutoff = maxAge(s, ctx, 30)
        var candidates = parseSitemap(xml).filter { loc, _ in
            loc.hasPrefix(prefix) && loc.count > prefix.count + 1 && !excludes.contains { loc.contains($0) }
        }
        candidates.sort { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
        let fresh = candidates.filter { ($0.1 ?? ctx.now) >= cutoff && !ctx.isKnown(URLNormalizer.normalize($0.0)) }
        let urls = Array(fresh.prefix(s.intOption("maxItems", 10))).map { ($0.0, $0.1) }
        return try await fetchPages(urls, cutoff: cutoff, ctx)
    }

    // MARK: HTML link list

    static func fetchHTMLLinks(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let pattern = s.option("linkPattern"), let re = try? NSRegularExpression(pattern: pattern) else {
            throw RadarError.config("网页链接源需要有效的 linkPattern 选项")
        }
        let html = try await ctx.http.getString(url)
        let ns = html as NSString
        var seen = Set<String>(), links: [String] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            var l = ns.substring(with: m.range)
            if l.hasPrefix("/"), let base = URL(string: l, relativeTo: url) { l = base.absoluteString }
            let n = URLNormalizer.normalize(l)
            if n == URLNormalizer.normalize(url.absoluteString) || seen.contains(n) { continue }
            seen.insert(n); links.append(l)
        }
        let fresh = links.filter { !ctx.isKnown(URLNormalizer.normalize($0)) }
        let cutoff = maxAge(s, ctx, 30)
        return try await fetchPages(Array(fresh.prefix(s.intOption("maxItems", 8))).map { ($0, nil) }, cutoff: cutoff, ctx)
    }

    /// Fetches article pages (bounded concurrency) and extracts metadata plus reader-mode text.
    static func fetchPages(_ urls: [(String, Date?)], cutoff: Date, _ ctx: FetchContext) async throws -> [RawItem] {
        var out: [RawItem] = []
        var firstError: Error?
        for chunk in stride(from: 0, to: urls.count, by: 4).map({ Array(urls[$0..<min($0 + 4, urls.count)]) }) {
            await withTaskGroup(of: Result<RawItem?, Error>.self) { g in
                for (u, lastmod) in chunk {
                    g.addTask {
                        do {
                            guard let pu = URL(string: u) else { return .success(nil) }
                            let html = try await ctx.http.getString(pu, maxBytes: 6_000_000)
                            return .success(pageItem(url: u, html: html, lastmod: lastmod, cutoff: cutoff))
                        } catch { return .failure(error) }
                    }
                }
                for await r in g {
                    switch r {
                    case .success(let i): if let i { out.append(i) }
                    case .failure(let e): if firstError == nil { firstError = e }
                    }
                }
            }
        }
        if out.isEmpty, let e = firstError, !urls.isEmpty { throw e }
        return out
    }

    public static func pageItem(url: String, html: String, lastmod: Date?, cutoff: Date) -> RawItem? {
        let meta = HTMLText.meta(fromHTML: html)
        let published = meta.published ?? lastmod
        if let p = meta.published, p < cutoff { return nil }   // old page that was merely edited
        let paras = HTMLText.paragraphs(fromHTML: html)
        let body = paras.joined(separator: "\n\n")
        var title = meta.title ?? ""
        for suffix in [" \\ Anthropic", " - Arena.ai", " | Meta", " - Google DeepMind"] where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count))
        }
        return RawItem(url: url, title: TextUtils.collapseWhitespace(title), author: meta.author, publishedAt: published,
                       summary: TextUtils.truncate(meta.description ?? paras.first ?? "", 600),
                       content: body.count > 400 ? body : (meta.description ?? ""),
                       origin: body.count > 400 ? .pageExtract : .metadata)
    }

    // MARK: JSON APIs

    static func json(_ data: Data) throws -> Any {
        do { return try JSONSerialization.jsonObject(with: data) } catch { throw RadarError.parse("JSON 解析失败") }
    }

    static func fetchHN(_ s: SourceConfig, _ ctx: FetchContext) async throws -> [RawItem] {
        let since = Int(maxAge(s, ctx, 2).timeIntervalSince1970)
        var c = URLComponents(string: "https://hn.algolia.com/api/v1/search_by_date")!
        c.queryItems = [
            .init(name: "tags", value: "story"),
            .init(name: "numericFilters", value: "points>=\(s.intOption("minPoints", 80)),created_at_i>\(since)"),
            .init(name: "hitsPerPage", value: "100"),
        ]
        let obj = try json(try await ctx.http.get(c.url!))
        guard let hits = (obj as? [String: Any])?["hits"] as? [[String: Any]] else { throw RadarError.parse("HN 响应格式变化") }
        let kw = s.listOption("keywords").isEmpty ? defaultAIKeywords : []
        var out: [RawItem] = []
        for h in hits {
            guard let title = h["title"] as? String, let id = h["objectID"] as? String else { continue }
            let hnURL = "https://news.ycombinator.com/item?id=\(id)"
            let points = h["points"] as? Int ?? 0, comments = h["num_comments"] as? Int ?? 0
            let item = RawItem(url: (h["url"] as? String) ?? hnURL, title: title, author: h["author"] as? String,
                               publishedAt: DateParser.parse(h["created_at"] as? String),
                               summary: "Hacker News · \(points) points · \(comments) comments",
                               origin: .metadata,
                               extra: ["points": "\(points)", "comments": "\(comments)", "discussion": hnURL])
            if kw.isEmpty || matches(item, kw) { out.append(item) }
        }
        out.sort { (Int($0.extra["points"] ?? "0") ?? 0) > (Int($1.extra["points"] ?? "0") ?? 0) }
        return Array(out.prefix(s.intOption("maxItems", 20)))
    }

    static func fetchGitHub(_ s: SourceConfig, _ ctx: FetchContext) async throws -> [RawItem] {
        let queries = s.listOption("queries", separator: "|")
        guard !queries.isEmpty else { throw RadarError.config("GitHub 源需要 queries 选项（用 | 分隔）") }
        let since = PeriodKey.day(maxAge(s, ctx, 10))
        let minStars = s.intOption("minStars", 100)
        var out: [String: RawItem] = [:]
        var lastError: Error?
        for q in queries {
            var c = URLComponents(string: "https://api.github.com/search/repositories")!
            c.queryItems = [.init(name: "q", value: "\(q) created:>\(since)"), .init(name: "sort", value: "stars"),
                            .init(name: "order", value: "desc"), .init(name: "per_page", value: "15")]
            do {
                let obj = try json(try await ctx.http.get(c.url!, accept: "application/vnd.github+json",
                                                          headers: ["X-GitHub-Api-Version": "2022-11-28"]))
                for r in ((obj as? [String: Any])?["items"] as? [[String: Any]]) ?? [] {
                    guard let name = r["full_name"] as? String, let html = r["html_url"] as? String else { continue }
                    let stars = r["stargazers_count"] as? Int ?? 0
                    guard stars >= minStars else { continue }
                    let desc = (r["description"] as? String) ?? ""
                    let lang = (r["language"] as? String) ?? "—"
                    out[html] = RawItem(url: html, title: name, author: (r["owner"] as? [String: Any])?["login"] as? String,
                                        publishedAt: DateParser.parse(r["created_at"] as? String),
                                        summary: desc + " (★ \(stars) · \(lang))", content: desc, origin: .abstract,
                                        extra: ["stars": "\(stars)", "language": lang])
                }
            } catch { lastError = error }
        }
        if out.isEmpty, let e = lastError { throw e }
        return out.values.sorted { (Int($0.extra["stars"]!) ?? 0) > (Int($1.extra["stars"]!) ?? 0) }
            .prefix(s.intOption("maxItems", 15)).map { $0 }
    }

    static func fetchHFPapers(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let arr = try json(try await ctx.http.get(url)) as? [[String: Any]] else { throw RadarError.parse("HF Papers 响应格式变化") }
        let minUp = s.intOption("minUpvotes", 3)
        var out: [RawItem] = []
        for e in arr {
            guard let p = e["paper"] as? [String: Any], let id = p["id"] as? String else { continue }
            let up = p["upvotes"] as? Int ?? 0
            guard up >= minUp else { continue }
            let abstract = TextUtils.collapseWhitespace((p["summary"] as? String) ?? "")
            let authors = ((p["authors"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            var extra = ["upvotes": "\(up)"]
            if let g = p["githubRepo"] as? String { extra["github"] = g }
            out.append(RawItem(url: "https://huggingface.co/papers/\(id)",
                               title: TextUtils.collapseWhitespace((p["title"] as? String) ?? (e["title"] as? String) ?? id),
                               author: authors.prefix(3).joined(separator: ", ") + (authors.count > 3 ? " et al." : ""),
                               publishedAt: DateParser.parse(p["publishedAt"] as? String),
                               summary: TextUtils.truncate(abstract, 600), content: abstract, origin: .abstract, extra: extra))
        }
        out.sort { (Int($0.extra["upvotes"]!) ?? 0) > (Int($1.extra["upvotes"]!) ?? 0) }
        return Array(out.prefix(s.intOption("maxItems", 12)))
    }

    static func fetchHFModels(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let arr = try json(try await ctx.http.get(url)) as? [[String: Any]] else { throw RadarError.parse("HF Models 响应格式变化") }
        let cutoff = maxAge(s, ctx, 21)
        var out: [RawItem] = []
        for m in arr {
            guard let id = m["id"] as? String else { continue }
            let created = DateParser.parse(m["createdAt"] as? String)
            if let c = created, c < cutoff { continue }
            let likes = m["likes"] as? Int ?? 0, downloads = m["downloads"] as? Int ?? 0
            let pipe = (m["pipeline_tag"] as? String) ?? "model"
            let tags = ((m["tags"] as? [String]) ?? []).filter { !$0.contains(":") }.prefix(6).joined(separator: ", ")
            let summary = "Trending on Hugging Face · \(pipe) · ♥ \(likes) · ↓ \(downloads)" + (tags.isEmpty ? "" : " · \(tags)")
            out.append(RawItem(url: "https://huggingface.co/\(id)", title: id, author: id.split(separator: "/").first.map(String.init),
                               publishedAt: created, summary: summary, content: summary, origin: .abstract,
                               extra: ["likes": "\(likes)"]))
        }
        return Array(out.prefix(s.intOption("maxItems", 10)))
    }

    static func fetchOpenRouter(_ s: SourceConfig, _ url: URL, _ ctx: FetchContext) async throws -> [RawItem] {
        guard let data = (try json(try await ctx.http.get(url)) as? [String: Any])?["data"] as? [[String: Any]] else {
            throw RadarError.parse("OpenRouter 响应格式变化")
        }
        let cutoff = maxAge(s, ctx, 14)
        var out: [RawItem] = []
        for m in data {
            guard let id = m["id"] as? String, !id.hasPrefix("~"), let created = m["created"] as? Double else { continue }
            let date = Date(timeIntervalSince1970: created)
            guard date >= cutoff else { continue }
            let name = (m["name"] as? String) ?? id
            let desc = TextUtils.collapseWhitespace((m["description"] as? String) ?? "")
            let ctxLen = m["context_length"] as? Int ?? 0
            let pricing = m["pricing"] as? [String: Any] ?? [:]
            func perM(_ k: String) -> String {
                guard let v = Double((pricing[k] as? String) ?? "") else { return "?" }
                return String(format: "$%.2f", v * 1_000_000)
            }
            let summary = "New on OpenRouter · context \(ctxLen) · input \(perM("prompt"))/M · output \(perM("completion"))/M. " + desc
            out.append(RawItem(url: "https://openrouter.ai/\((m["canonical_slug"] as? String) ?? id)",
                               title: "New on OpenRouter: \(name)", author: id.split(separator: "/").first.map(String.init),
                               publishedAt: date, summary: TextUtils.truncate(summary, 600), content: summary,
                               origin: .abstract, extra: ["model": id]))
        }
        out.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        return Array(out.prefix(s.intOption("maxItems", 12)))
    }
}
