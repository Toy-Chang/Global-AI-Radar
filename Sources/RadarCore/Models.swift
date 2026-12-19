import Foundation

// MARK: - Sources

public enum SourceKind: String, Codable, CaseIterable, Sendable {
    case feed            // RSS / Atom (incl. GitHub Releases, arXiv API)
    case sitemap         // sitemap.xml filtered by path prefix, then page metadata
    case htmlLinks       // list page + link regex, then page metadata
    case hackerNews      // HN Algolia API
    case githubSearch    // GitHub Search API (newly created, fast-rising repos)
    case hfDailyPapers   // Hugging Face daily papers API
    case hfTrendingModels // Hugging Face models API sorted by trendingScore
    case openRouterModels // OpenRouter public models API (new models)

    public var displayName: String {
        switch self {
        case .feed: return "RSS / Atom"
        case .sitemap: return "Sitemap"
        case .htmlLinks: return "网页链接列表"
        case .hackerNews: return "Hacker News API"
        case .githubSearch: return "GitHub Search API"
        case .hfDailyPapers: return "HF Daily Papers API"
        case .hfTrendingModels: return "HF Trending Models API"
        case .openRouterModels: return "OpenRouter Models API"
        }
    }
}

public enum SourceGroup: String, Codable, CaseIterable, Sendable {
    case official, release, community, newsletter, evaluation, research
    public var displayName: String {
        switch self {
        case .official: return "官方博客"
        case .release: return "Release / Changelog"
        case .community: return "技术社区"
        case .newsletter: return "Newsletter"
        case .evaluation: return "评测与榜单"
        case .research: return "论文"
        }
    }
}

public struct SourceConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: SourceKind
    public var url: String
    public var group: SourceGroup
    public var enabled: Bool
    /// Extra local-score weight, -1...2.
    public var priority: Int
    /// Adapter options, e.g. pathPrefix, linkPattern, maxItems, keywords, minPoints.
    public var options: [String: String]
    public var note: String

    // Runtime status (persisted)
    public var lastFetchAt: Date?
    public var lastSuccessAt: Date?
    public var lastStatus: String   // "ok" | "error" | "never"
    public var lastError: String?
    public var lastItemCount: Int
    public var consecutiveFailures: Int

    public init(id: String, name: String, kind: SourceKind, url: String, group: SourceGroup,
                enabled: Bool = true, priority: Int = 0, options: [String: String] = [:], note: String = "") {
        self.id = id; self.name = name; self.kind = kind; self.url = url; self.group = group
        self.enabled = enabled; self.priority = priority; self.options = options; self.note = note
        self.lastStatus = "never"; self.lastItemCount = 0; self.consecutiveFailures = 0
    }

    public func option(_ k: String) -> String? {
        guard let v = options[k]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        return v
    }
    public func intOption(_ k: String, _ def: Int) -> Int { option(k).flatMap(Int.init) ?? def }
    public func listOption(_ k: String, separator: Character = ",") -> [String] {
        (option(k) ?? "").split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - Articles

public enum Category: String, Codable, CaseIterable, Sendable {
    case engineering, models, opensource, research, industry, other

    public var displayName: String {
        switch self {
        case .engineering: return "AI 工程实践"
        case .models: return "模型与产品"
        case .opensource: return "开源生态"
        case .research: return "前沿研究"
        case .industry: return "产业动态"
        case .other: return "其他"
        }
    }
}

public enum ContentOrigin: String, Codable, Sendable {
    case feedFull      // full text provided by the publisher's own feed
    case feedExcerpt   // publisher feed only provides an excerpt
    case abstract      // paper abstract / repo description
    case pageExtract   // user-requested reader-mode extraction of the public page
    case metadata      // title / description only

    public var label: String {
        switch self {
        case .feedFull: return "全文（来源订阅源提供）"
        case .feedExcerpt: return "摘录（来源仅提供摘要）"
        case .abstract: return "摘要 / 简介"
        case .pageExtract: return "网页正文（阅读模式提取）"
        case .metadata: return "仅元数据（未获取正文）"
        }
    }
}

public enum AnalysisStatus: String, Codable, Sendable {
    case pending, done, failed, filtered, duplicate
}

public struct Article: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var sourceID: String
    public var sourceName: String
    public var url: String
    public var title: String
    public var author: String?
    public var publishedAt: Date?
    public var fetchedAt: Date
    public var summary: String
    public var content: String          // paragraphs separated by "\n\n"
    public var contentOrigin: ContentOrigin
    public var contentHash: String
    public var clusterID: Int64?
    public var clusterSize: Int
    public var localScore: Double
    public var status: AnalysisStatus
    public var category: Category?
    public var aiScore: Int?
    public var zhTitle: String?
    public var zhSummary: String?
    public var keyPoints: [String]
    public var tags: [String]
    public var analysisModel: String?
    public var injectionFlag: Bool
    public var isBookmarked: Bool
    public var isRead: Bool
    public var extra: [String: String]

    public var paragraphs: [String] {
        content.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    /// Ranking score: AI score when present, else local score.
    public var rankScore: Double { aiScore.map(Double.init) ?? localScore }
}

/// A newly collected item before it is stored.
public struct RawItem: Sendable, Equatable {
    public var url: String
    public var title: String
    public var author: String?
    public var publishedAt: Date?
    public var summary: String
    public var content: String
    public var origin: ContentOrigin
    public var extra: [String: String]

    public init(url: String, title: String, author: String? = nil, publishedAt: Date? = nil,
                summary: String = "", content: String = "", origin: ContentOrigin = .metadata,
                extra: [String: String] = [:]) {
        self.url = url; self.title = title; self.author = author; self.publishedAt = publishedAt
        self.summary = summary; self.content = content; self.origin = origin; self.extra = extra
    }
}

public struct TranslationParagraph: Codable, Hashable, Sendable {
    public var en: String
    public var zh: String
}

public struct ConceptNote: Codable, Hashable, Sendable {
    public var term: String
    public var explain: String
}

public struct Translation: Codable, Hashable, Sendable {
    public var articleID: Int64
    public var paragraphs: [TranslationParagraph]
    public var zhTitle: String
    public var insights: [String]       // AI analysis, NOT translation
    public var concepts: [ConceptNote]  // AI analysis, NOT translation
    public var model: String
    public var createdAt: Date
    public var complete: Bool           // false when stopped by budget / partial
}

// MARK: - Briefings

public enum BriefingKind: String, Codable, Sendable { case daily, weekly }

public struct BriefingItem: Codable, Hashable, Sendable {
    public var articleID: Int64
    public var comment: String
}

public struct BriefingSection: Codable, Hashable, Sendable {
    public var title: String
    public var items: [BriefingItem]
}

public struct Briefing: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)-\(periodKey)" }
    public var kind: BriefingKind
    public var periodKey: String
    public var headline: String
    public var overview: String
    public var sections: [BriefingSection]
    public var trends: [String]
    public var generatedBy: String     // model id or "local"
    public var createdAt: Date
}

// MARK: - Usage

public struct UsageRecord: Sendable {
    public var day: String
    public var providerName: String
    public var model: String
    public var task: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var costUSD: Double
}

public struct UsageSummary: Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var costUSD: Double
    public var calls: Int
    public var totalTokens: Int { inputTokens + outputTokens }
}
