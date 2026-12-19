import Foundation

public struct JobOutcome: Sendable {
    public var job: JobKind
    public var period: String
    public var status: String          // success | failed | skipped
    public var message: String
    public var briefing: Briefing?
    public var sourceResults: [SourceRunResult]
}

/// Orchestrates collection, analysis and briefings. An actor, so two jobs never run concurrently in-process;
/// the job_runs table blocks duplicates across restarts.
public actor RadarEngine {
    public nonisolated let store: RadarStore
    public nonisolated let gateway: LLMGateway
    let http: HTTPClient
    let settings: @Sendable () -> AppSettings
    private var busy = false

    public init(store: RadarStore, secrets: SecretStore, http: HTTPClient = URLSessionHTTPClient(),
                llmRetryDelays: [Double] = [2, 6], settings: @escaping @Sendable () -> AppSettings) {
        self.store = store; self.http = http; self.settings = settings
        self.gateway = LLMGateway(store: store, secrets: secrets, http: http, retryDelays: llmRetryDelays, settings: settings)
    }

    // MARK: Building blocks

    public func collect(sourceIDs: [String]? = nil, now: Date = Date()) async -> [SourceRunResult] {
        await Collector(store: store, http: http).collect(sourceIDs: sourceIDs, now: now)
    }

    /// Analyzes pending items within budget. Returns (analyzed count, stop reason if any).
    public func analyzePending(limit: Int) async -> (Int, String?) {
        guard gateway.isConfigured else { return (0, "未配置模型服务，跳过 AI 分析") }
        guard let pending = try? store.pendingForAnalysis(limit: limit), !pending.isEmpty else { return (0, nil) }
        do {
            let ids = try await AnalyzeTask(gateway: gateway, store: store).run(pending)
            return (ids.count, nil)
        } catch {
            return (0, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    public func briefing(kind: BriefingKind, period: String, now: Date = Date()) async -> (Briefing, String?) {
        let task = BriefingTask(gateway: gateway, store: store)
        do {
            let b = try await task.run(kind: kind, periodKey: period, now: now, useLLM: settings().budget.llmBriefing)
            try? store.saveBriefing(b)
            return (b, nil)
        } catch {
            let items = (try? BriefingTask.candidates(store, kind: kind, now: now)) ?? []
            let b = BriefingTask.local(kind: kind, periodKey: period, items: items, now: now)
            try? store.saveBriefing(b)
            return (b, "LLM 简报失败，已生成本地简报：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
    }

    // MARK: Jobs

    /// Runs a job end to end and records it in job_runs. Returns nil if another job is running.
    public func run(_ job: JobKind, period: String? = nil, now: Date = Date()) async -> JobOutcome? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        let sched = Scheduler(settings: settings().schedule)
        let p = period ?? (job == .refresh ? "refresh" : sched.periodKey(job, slot: now))
        let runID = try? store.beginJob(job.rawValue, period: p, at: now)
        var notes: [String] = []
        let results = await collect(now: now)
        let failed = results.filter { $0.error != nil }
        let inserted = results.reduce(0) { $0 + $1.inserted }
        notes.append("采集 \(results.count) 个源，新增 \(inserted) 条，\(failed.count) 个源失败")
        let b = settings().budget
        if b.autoAnalyze {
            let (n, stop) = await analyzePending(limit: b.autoAnalyzeLimit)
            notes.append("AI 分析 \(n) 条")
            if let stop { notes.append(stop) }
        }
        var brief: Briefing?
        if job != .refresh {
            let (bb, warn) = await briefing(kind: job == .daily ? .daily : .weekly, period: p, now: now)
            brief = bb
            if let warn { notes.append(warn) }
        }
        // A job fails only when nothing could be collected at all; single-source failures are isolated.
        let status = (!results.isEmpty && failed.count == results.count) ? "failed" : "success"
        let msg = notes.joined(separator: "；")
        if let runID { try? store.finishJob(runID, status: status, message: msg) }
        return JobOutcome(job: job, period: p, status: status, message: msg, briefing: brief, sourceResults: results)
    }

    /// Called by the app timer and on wake. Runs at most one due job per tick.
    public func tick(now: Date = Date()) async -> JobOutcome? {
        guard !busy else { return nil }
        let s = settings().schedule
        let sched = Scheduler(settings: s)
        for job in [JobKind.daily, .weekly] {
            let d = sched.decide(job, now: now) { period in
                ((try? self.store.runs(job: job.rawValue, period: period)) ?? []).map { .init(startedAt: $0.startedAt, status: $0.status) }
            }
            if case .run(let period) = d { return await run(job, period: period, now: now) }
        }
        let lastRefresh = [store.lastRun(job: JobKind.refresh.rawValue)?.startedAt,
                           store.lastSuccess(job: JobKind.daily.rawValue)?.startedAt].compactMap { $0 }.max()
        if sched.refreshDue(lastRefresh: lastRefresh, now: now) { return await run(.refresh, now: now) }
        return nil
    }

    // MARK: Reader

    /// User-initiated reader-mode extraction of the public article page (like opening it in a browser).
    public func extractFullText(_ id: Int64) async throws -> Article {
        guard let a = try store.article(id), let url = URL(string: a.url) else { throw RadarError.config("文章不存在") }
        let html = try await http.getString(url, maxBytes: 6_000_000)
        let paras = HTMLText.paragraphs(fromHTML: html)
        let text = paras.joined(separator: "\n\n")
        guard text.count > max(400, a.content.count) else {
            throw RadarError.blocked("页面未提供可提取的正文（可能需要登录、由 JavaScript 渲染或限制访问）。请在浏览器中阅读原文。")
        }
        try store.updateContent(id, content: text, origin: .pageExtract)
        return try store.article(id) ?? a
    }

    public func translate(_ id: Int64) async throws -> Translation {
        guard let a = try store.article(id) else { throw RadarError.config("文章不存在") }
        return try await TranslateTask(gateway: gateway, store: store).translate(a)
    }

    public func analyze(_ id: Int64) async throws {
        guard let a = try store.article(id) else { return }
        try await AnalyzeTask(gateway: gateway, store: store).run([a])
    }
}
