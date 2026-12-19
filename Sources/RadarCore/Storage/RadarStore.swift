import Foundation

public struct ArticleQuery: Sendable {
    public enum Sort: String, Sendable { case score, time }
    public var category: Category?
    public var sourceGroup: SourceGroup?
    public var bookmarkedOnly = false
    public var search: String = ""
    public var since: Date?
    public var includeFiltered = false
    public var sort: Sort = .score
    public var limit = 300
    public var ids: [Int64]?
    public init() {}
}

/// Local persistence (SQLite). Thread-safe through SQLiteDB's lock.
public final class RadarStore: @unchecked Sendable {
    public let db: SQLiteDB
    public let path: String

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("GlobalAIRadar", isDirectory: true)
    }

    public init(path: String) throws {
        self.path = path
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        db = try SQLiteDB(path: path)
        try migrate()
    }

    public static func inMemory() throws -> RadarStore { try RadarStore(memory: ()) }
    private init(memory: Void) throws {
        path = ":memory:"
        db = try SQLiteDB(path: ":memory:")
        try migrate()
    }

    private func migrate() throws {
        let version = try db.query("PRAGMA user_version").first?.int("user_version") ?? 0
        if version < 1 {
            try db.transaction {
                for sql in [
                    "CREATE TABLE IF NOT EXISTS sources (id TEXT PRIMARY KEY, json TEXT NOT NULL, sort INTEGER NOT NULL DEFAULT 0)",
                    """
                    CREATE TABLE IF NOT EXISTS articles (
                      id INTEGER PRIMARY KEY AUTOINCREMENT,
                      source_id TEXT NOT NULL, source_name TEXT NOT NULL,
                      url TEXT NOT NULL, canonical_url TEXT NOT NULL UNIQUE,
                      title TEXT NOT NULL, author TEXT, published_at REAL, fetched_at REAL NOT NULL,
                      summary TEXT NOT NULL DEFAULT '', content TEXT NOT NULL DEFAULT '', content_origin TEXT NOT NULL,
                      content_hash TEXT NOT NULL, cluster_id INTEGER, local_score REAL NOT NULL DEFAULT 0,
                      status TEXT NOT NULL, category TEXT, ai_score INTEGER, zh_title TEXT, zh_summary TEXT,
                      key_points TEXT, tags TEXT, analysis_model TEXT, analysis_error TEXT,
                      injection_flag INTEGER NOT NULL DEFAULT 0, bookmarked INTEGER NOT NULL DEFAULT 0,
                      is_read INTEGER NOT NULL DEFAULT 0, notified INTEGER NOT NULL DEFAULT 0, extra TEXT)
                    """,
                    "CREATE INDEX IF NOT EXISTS idx_articles_hash ON articles(content_hash)",
                    "CREATE INDEX IF NOT EXISTS idx_articles_time ON articles(fetched_at)",
                    "CREATE INDEX IF NOT EXISTS idx_articles_status ON articles(status)",
                    "CREATE INDEX IF NOT EXISTS idx_articles_cluster ON articles(cluster_id)",
                    "CREATE TABLE IF NOT EXISTS translations (article_id INTEGER PRIMARY KEY REFERENCES articles(id) ON DELETE CASCADE, json TEXT NOT NULL)",
                    "CREATE TABLE IF NOT EXISTS llm_cache (key TEXT PRIMARY KEY, value TEXT NOT NULL, created_at REAL NOT NULL)",
                    """
                    CREATE TABLE IF NOT EXISTS usage (id INTEGER PRIMARY KEY AUTOINCREMENT, day TEXT NOT NULL, at REAL NOT NULL,
                      provider TEXT NOT NULL, model TEXT NOT NULL, task TEXT NOT NULL,
                      input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, cost REAL NOT NULL)
                    """,
                    "CREATE INDEX IF NOT EXISTS idx_usage_day ON usage(day)",
                    """
                    CREATE TABLE IF NOT EXISTS job_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, job TEXT NOT NULL, period_key TEXT NOT NULL,
                      started_at REAL NOT NULL, finished_at REAL, status TEXT NOT NULL, message TEXT)
                    """,
                    "CREATE INDEX IF NOT EXISTS idx_jobs ON job_runs(job, period_key)",
                    "CREATE TABLE IF NOT EXISTS briefings (id TEXT PRIMARY KEY, kind TEXT NOT NULL, period_key TEXT NOT NULL, json TEXT NOT NULL, created_at REAL NOT NULL)",
                    "CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
                    "PRAGMA user_version = 1",
                ] { try db.execute(sql) }
            }
        }
    }

    // MARK: Settings

    public func setting<T: Decodable>(_ key: String, as: T.Type) -> T? {
        guard let s = try? db.query("SELECT value FROM settings WHERE key = ?", [key]).first?.string("value") else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(s.utf8))
    }

    public func setSetting<T: Encodable>(_ key: String, _ value: T) throws {
        let s = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try db.execute("INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, s])
    }

    // MARK: Sources

    public func seedSourcesIfNeeded(_ defaults: [SourceConfig] = DefaultSources.all) throws {
        let seeded: Bool = setting("sources.seeded", as: Bool.self) ?? false
        guard !seeded else { return }
        for (i, s) in defaults.enumerated() where try db.query("SELECT 1 FROM sources WHERE id = ?", [s.id]).isEmpty {
            try saveSource(s, sort: i)
        }
        try setSetting("sources.seeded", true)
    }

    public func sources() throws -> [SourceConfig] {
        try db.query("SELECT json FROM sources ORDER BY sort, id").compactMap {
            try? JSONDecoder().decode(SourceConfig.self, from: Data(($0.string("json") ?? "").utf8))
        }
    }

    public func source(_ id: String) throws -> SourceConfig? {
        try db.query("SELECT json FROM sources WHERE id = ?", [id]).first.flatMap {
            try? JSONDecoder().decode(SourceConfig.self, from: Data(($0.string("json") ?? "").utf8))
        }
    }

    public func saveSource(_ s: SourceConfig, sort: Int? = nil) throws {
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        let order = try sort ?? (db.query("SELECT sort FROM sources WHERE id = ?", [s.id]).first?.int("sort")
                                  ?? (db.query("SELECT COALESCE(MAX(sort), 0) + 1 AS n FROM sources").first?.int("n") ?? 0))
        try db.execute("INSERT INTO sources(id, json, sort) VALUES(?, ?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json, sort = excluded.sort",
                       [s.id, json, order])
    }

    public func deleteSource(_ id: String) throws {
        try db.execute("DELETE FROM sources WHERE id = ?", [id])
    }

    // MARK: Articles

    public func isKnownURL(_ canonical: String) -> Bool {
        ((try? db.query("SELECT 1 FROM articles WHERE canonical_url = ? LIMIT 1", [canonical])) ?? []).isEmpty == false
    }

    public func articleID(forHash hash: String) -> Int64? {
        (try? db.query("SELECT id FROM articles WHERE content_hash = ? ORDER BY id LIMIT 1", [hash]))?.first?.int64("id")
    }

    /// Recent titles for cross-source clustering.
    public func recentTitles(since: Date) throws -> [Dedup.Candidate] {
        try db.query("SELECT id, cluster_id, title, source_id FROM articles WHERE fetched_at >= ? OR published_at >= ?", [since, since]).map {
            Dedup.Candidate(id: $0.int64("id")!, cluster: $0.int64("cluster_id"), title: $0.string("title") ?? "", sourceID: $0.string("source_id") ?? "")
        }
    }

    public struct NewArticle {
        public var sourceID: String, sourceName: String, item: RawItem, canonical: String, hash: String
        public var clusterID: Int64?, localScore: Double, status: AnalysisStatus
    }

    @discardableResult
    public func insertArticle(_ a: NewArticle, fetchedAt: Date = Date()) throws -> Int64 {
        let extra = String(decoding: try JSONEncoder().encode(a.item.extra), as: UTF8.self)
        return try db.transaction {
            let id = try db.insert("""
                INSERT INTO articles(source_id, source_name, url, canonical_url, title, author, published_at, fetched_at, summary,
                  content, content_origin, content_hash, cluster_id, local_score, status, extra)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [a.sourceID, a.sourceName, a.item.url, a.canonical, a.item.title, a.item.author, a.item.publishedAt, fetchedAt,
                      a.item.summary, a.item.content, a.item.origin.rawValue, a.hash, a.clusterID, a.localScore, a.status.rawValue, extra])
            if let c = a.clusterID { try db.execute("UPDATE articles SET cluster_id = ? WHERE id = ? AND cluster_id IS NULL", [c, c]) }
            return id
        }
    }

    static let selectColumns = """
        a.*, (SELECT COUNT(*) FROM articles b WHERE a.cluster_id IS NOT NULL AND b.cluster_id = a.cluster_id) AS cluster_size
        """

    public func articles(_ q: ArticleQuery) throws -> [Article] {
        var whereClauses = ["(a.cluster_id IS NULL OR a.cluster_id = a.id)"]
        var params: [SQLConvertible] = []
        if let ids = q.ids {
            guard !ids.isEmpty else { return [] }
            whereClauses = ["a.id IN (\(ids.map { _ in "?" }.joined(separator: ",")))"]
            params += ids.map { $0 as SQLConvertible }
        }
        if !q.includeFiltered && q.ids == nil { whereClauses.append("a.status NOT IN ('filtered','duplicate')") }
        if let c = q.category { whereClauses.append("a.category = ?"); params.append(c.rawValue) }
        if let g = q.sourceGroup {
            let ids = try sources().filter { $0.group == g }.map(\.id)
            whereClauses.append("a.source_id IN (\(ids.isEmpty ? "''" : ids.map { _ in "?" }.joined(separator: ",")))")
            params += ids.map { $0 as SQLConvertible }
        }
        if q.bookmarkedOnly { whereClauses.append("a.bookmarked = 1") }
        if let s = q.since { whereClauses.append("COALESCE(a.published_at, a.fetched_at) >= ?"); params.append(s) }
        let term = q.search.trimmingCharacters(in: .whitespaces)
        if !term.isEmpty {
            // LIKE instead of FTS5: unicode61 does not segment Chinese, and the corpus is small.
            let like = "%" + term.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            whereClauses.append("(a.title LIKE ? ESCAPE '\\' OR a.zh_title LIKE ? ESCAPE '\\' OR a.summary LIKE ? ESCAPE '\\' OR a.zh_summary LIKE ? ESCAPE '\\' OR a.tags LIKE ? ESCAPE '\\' OR a.source_name LIKE ? ESCAPE '\\' OR a.content LIKE ? ESCAPE '\\')")
            params += Array(repeating: like as SQLConvertible, count: 7)
        }
        let order = q.sort == .score
            ? "COALESCE(a.ai_score, a.local_score) DESC, COALESCE(a.published_at, a.fetched_at) DESC"
            : "COALESCE(a.published_at, a.fetched_at) DESC"
        let sql = "SELECT \(Self.selectColumns) FROM articles a WHERE \(whereClauses.joined(separator: " AND ")) ORDER BY \(order) LIMIT \(q.limit)"
        return try db.query(sql, params).map(Self.article)
    }

    public func article(_ id: Int64) throws -> Article? {
        try db.query("SELECT \(Self.selectColumns) FROM articles a WHERE a.id = ?", [id]).first.map(Self.article)
    }

    /// Other members of the same cross-source cluster.
    public func clusterMembers(of a: Article) throws -> [Article] {
        guard let c = a.clusterID else { return [] }
        return try db.query("SELECT \(Self.selectColumns) FROM articles a WHERE a.cluster_id = ? AND a.id != ? ORDER BY a.id", [c, a.id]).map(Self.article)
    }

    public func pendingForAnalysis(limit: Int) throws -> [Article] {
        try db.query("""
            SELECT \(Self.selectColumns) FROM articles a WHERE a.status = 'pending' AND (a.cluster_id IS NULL OR a.cluster_id = a.id)
            ORDER BY a.local_score DESC, a.fetched_at DESC LIMIT ?
            """, [limit]).map(Self.article)
    }

    public func pendingCount() -> Int {
        (try? db.query("SELECT COUNT(*) AS n FROM articles WHERE status = 'pending'").first?.int("n")) ?? 0
    }

    public struct AnalysisResult: Sendable {
        public var category: Category, score: Int, zhTitle: String, zhSummary: String
        public var keyPoints: [String], tags: [String], model: String, injectionFlag: Bool
        public init(category: Category, score: Int, zhTitle: String, zhSummary: String, keyPoints: [String], tags: [String], model: String, injectionFlag: Bool) {
            self.category = category; self.score = score; self.zhTitle = zhTitle; self.zhSummary = zhSummary
            self.keyPoints = keyPoints; self.tags = tags; self.model = model; self.injectionFlag = injectionFlag
        }
    }

    public func saveAnalysis(_ id: Int64, _ r: AnalysisResult) throws {
        let kp = String(decoding: try JSONEncoder().encode(r.keyPoints), as: UTF8.self)
        let tg = String(decoding: try JSONEncoder().encode(r.tags), as: UTF8.self)
        try db.execute("""
            UPDATE articles SET status='done', category=?, ai_score=?, zh_title=?, zh_summary=?, key_points=?, tags=?,
              analysis_model=?, injection_flag = MAX(injection_flag, ?), analysis_error=NULL WHERE id=?
            """, [r.category.rawValue, r.score, r.zhTitle, r.zhSummary, kp, tg, r.model, r.injectionFlag, id])
    }

    public func setStatus(_ id: Int64, _ s: AnalysisStatus, error: String? = nil) throws {
        try db.execute("UPDATE articles SET status = ?, analysis_error = ? WHERE id = ?", [s.rawValue, error, id])
    }

    public func setCategory(_ id: Int64, _ c: Category) throws {
        try db.execute("UPDATE articles SET category = ? WHERE id = ? AND category IS NULL", [c.rawValue, id])
    }

    public func updateContent(_ id: Int64, content: String, origin: ContentOrigin) throws {
        try db.execute("UPDATE articles SET content = ?, content_origin = ? WHERE id = ?", [content, origin.rawValue, id])
    }

    public func setBookmarked(_ id: Int64, _ v: Bool) throws { try db.execute("UPDATE articles SET bookmarked = ? WHERE id = ?", [v, id]) }
    public func setRead(_ id: Int64, _ v: Bool = true) throws { try db.execute("UPDATE articles SET is_read = ? WHERE id = ?", [v, id]) }

    public func unnotifiedMajor(minScore: Int, since: Date) throws -> [Article] {
        try db.query("SELECT \(Self.selectColumns) FROM articles a WHERE a.notified = 0 AND a.ai_score >= ? AND a.fetched_at >= ? AND a.status = 'done' ORDER BY a.ai_score DESC LIMIT 5",
                     [minScore, since]).map(Self.article)
    }
    public func markNotified(_ ids: [Int64]) throws {
        for id in ids { try db.execute("UPDATE articles SET notified = 1 WHERE id = ?", [id]) }
    }

    public func articleCount() -> Int { (try? db.query("SELECT COUNT(*) AS n FROM articles").first?.int("n")) ?? 0 }

    static func article(_ r: SQLRow) -> Article {
        func arr(_ k: String) -> [String] {
            guard let s = r.string(k) else { return [] }
            return (try? JSONDecoder().decode([String].self, from: Data(s.utf8))) ?? []
        }
        let extra = r.string("extra").flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
        return Article(
            id: r.int64("id")!, sourceID: r.string("source_id") ?? "", sourceName: r.string("source_name") ?? "",
            url: r.string("url") ?? "", title: r.string("title") ?? "", author: r.string("author"),
            publishedAt: r.date("published_at"), fetchedAt: r.date("fetched_at") ?? Date(),
            summary: r.string("summary") ?? "", content: r.string("content") ?? "",
            contentOrigin: ContentOrigin(rawValue: r.string("content_origin") ?? "") ?? .metadata,
            contentHash: r.string("content_hash") ?? "", clusterID: r.int64("cluster_id"),
            clusterSize: r.int("cluster_size") ?? 0, localScore: r.double("local_score") ?? 0,
            status: AnalysisStatus(rawValue: r.string("status") ?? "") ?? .pending,
            category: r.string("category").flatMap(Category.init(rawValue:)), aiScore: r.int("ai_score"),
            zhTitle: r.string("zh_title"), zhSummary: r.string("zh_summary"), keyPoints: arr("key_points"), tags: arr("tags"),
            analysisModel: r.string("analysis_model"), injectionFlag: r.bool("injection_flag"),
            isBookmarked: r.bool("bookmarked"), isRead: r.bool("is_read"), extra: extra)
    }

    // MARK: Translations

    public func translation(_ articleID: Int64) -> Translation? {
        guard let s = try? db.query("SELECT json FROM translations WHERE article_id = ?", [articleID]).first?.string("json") else { return nil }
        return try? JSONDecoder().decode(Translation.self, from: Data(s.utf8))
    }

    public func saveTranslation(_ t: Translation) throws {
        let s = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
        try db.execute("INSERT INTO translations(article_id, json) VALUES(?, ?) ON CONFLICT(article_id) DO UPDATE SET json = excluded.json",
                       [t.articleID, s])
    }

    // MARK: LLM cache

    public func cached(_ key: String) -> String? {
        try? db.query("SELECT value FROM llm_cache WHERE key = ?", [key]).first?.string("value")
    }
    public func cache(_ key: String, _ value: String) {
        _ = try? db.execute("INSERT OR REPLACE INTO llm_cache(key, value, created_at) VALUES(?, ?, ?)", [key, value, Date()])
    }

    // MARK: Usage

    public func recordUsage(_ u: UsageRecord, at: Date = Date()) throws {
        try db.execute("INSERT INTO usage(day, at, provider, model, task, input_tokens, output_tokens, cost) VALUES(?,?,?,?,?,?,?,?)",
                       [u.day, at, u.providerName, u.model, u.task, u.inputTokens, u.outputTokens, u.costUSD])
    }

    public func usage(day: String) -> UsageSummary {
        usageWhere("day = ?", [day])
    }
    public func usage(since: Date) -> UsageSummary { usageWhere("at >= ?", [since]) }

    private func usageWhere(_ w: String, _ p: [SQLConvertible]) -> UsageSummary {
        let r = try? db.query("SELECT COALESCE(SUM(input_tokens),0) AS i, COALESCE(SUM(output_tokens),0) AS o, COALESCE(SUM(cost),0) AS c, COUNT(*) AS n FROM usage WHERE \(w)", p).first
        return UsageSummary(inputTokens: r?.int("i") ?? 0, outputTokens: r?.int("o") ?? 0, costUSD: r?.double("c") ?? 0, calls: r?.int("n") ?? 0)
    }

    public func usageByTask(since: Date) -> [(String, UsageSummary)] {
        ((try? db.query("SELECT task, SUM(input_tokens) AS i, SUM(output_tokens) AS o, SUM(cost) AS c, COUNT(*) AS n FROM usage WHERE at >= ? GROUP BY task ORDER BY c DESC", [since])) ?? []).map {
            ($0.string("task") ?? "", UsageSummary(inputTokens: $0.int("i") ?? 0, outputTokens: $0.int("o") ?? 0, costUSD: $0.double("c") ?? 0, calls: $0.int("n") ?? 0))
        }
    }

    // MARK: Jobs

    public struct JobRun: Sendable {
        public var id: Int64, job: String, periodKey: String, startedAt: Date, finishedAt: Date?, status: String, message: String?
    }

    public func beginJob(_ job: String, period: String, at: Date = Date()) throws -> Int64 {
        try db.insert("INSERT INTO job_runs(job, period_key, started_at, status) VALUES(?, ?, ?, 'running')", [job, period, at])
    }
    public func finishJob(_ id: Int64, status: String, message: String?, at: Date = Date()) throws {
        try db.execute("UPDATE job_runs SET status = ?, message = ?, finished_at = ? WHERE id = ?", [status, message, at, id])
    }
    public func runs(job: String, period: String) throws -> [JobRun] {
        try db.query("SELECT * FROM job_runs WHERE job = ? AND period_key = ? ORDER BY id", [job, period]).map(Self.jobRun)
    }
    public func lastRun(job: String) -> JobRun? {
        (try? db.query("SELECT * FROM job_runs WHERE job = ? ORDER BY id DESC LIMIT 1", [job]))?.first.map(Self.jobRun)
    }
    public func lastSuccess(job: String) -> JobRun? {
        (try? db.query("SELECT * FROM job_runs WHERE job = ? AND status = 'success' ORDER BY id DESC LIMIT 1", [job]))?.first.map(Self.jobRun)
    }
    public func recentRuns(limit: Int = 30) -> [JobRun] {
        ((try? db.query("SELECT * FROM job_runs ORDER BY id DESC LIMIT ?", [limit])) ?? []).map(Self.jobRun)
    }
    /// Marks runs left in 'running' (crash / quit mid-run) as interrupted.
    public func recoverInterruptedRuns(olderThan: Date) throws {
        try db.execute("UPDATE job_runs SET status = 'interrupted', finished_at = ? WHERE status = 'running' AND started_at < ?", [Date(), olderThan])
    }
    static func jobRun(_ r: SQLRow) -> JobRun {
        JobRun(id: r.int64("id")!, job: r.string("job") ?? "", periodKey: r.string("period_key") ?? "", startedAt: r.date("started_at") ?? Date(),
               finishedAt: r.date("finished_at"), status: r.string("status") ?? "", message: r.string("message"))
    }

    // MARK: Briefings

    public func saveBriefing(_ b: Briefing) throws {
        let s = String(decoding: try JSONEncoder().encode(b), as: UTF8.self)
        try db.execute("INSERT INTO briefings(id, kind, period_key, json, created_at) VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET json = excluded.json, created_at = excluded.created_at",
                       [b.id, b.kind.rawValue, b.periodKey, s, b.createdAt])
    }
    public func briefings(kind: BriefingKind, limit: Int = 60) -> [Briefing] {
        ((try? db.query("SELECT json FROM briefings WHERE kind = ? ORDER BY period_key DESC LIMIT ?", [kind.rawValue, limit])) ?? []).compactMap {
            try? JSONDecoder().decode(Briefing.self, from: Data(($0.string("json") ?? "").utf8))
        }
    }
}
