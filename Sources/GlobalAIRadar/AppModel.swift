import SwiftUI
import AppKit
import UserNotifications
import ServiceManagement
import RadarCore

enum NavSection: String, Hashable, CaseIterable, Identifiable {
    case today, weekly, feed, engineering, models, opensource, research, industry, bookmarks, sources
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "今日简报"
        case .weekly: return "每周总结"
        case .feed: return "实时资讯"
        case .engineering: return "AI 工程实践"
        case .models: return "模型与产品"
        case .opensource: return "开源生态"
        case .research: return "前沿研究"
        case .industry: return "产业动态"
        case .bookmarks: return "收藏"
        case .sources: return "信息源"
        }
    }
    var icon: String {
        switch self {
        case .today: return "sun.max"
        case .weekly: return "calendar"
        case .feed: return "dot.radiowaves.left.and.right"
        case .engineering: return "hammer"
        case .models: return "cpu"
        case .opensource: return "chevron.left.forwardslash.chevron.right"
        case .research: return "graduationcap"
        case .industry: return "building.2"
        case .bookmarks: return "star"
        case .sources: return "antenna.radiowaves.left.and.right"
        }
    }
    var category: RadarCore.Category? {
        switch self {
        case .engineering: return .engineering
        case .models: return .models
        case .opensource: return .opensource
        case .research: return .research
        case .industry: return .industry
        default: return nil
        }
    }
}

/// Thread-safe holder so the background engine can read the latest settings.
final class SettingsBox: @unchecked Sendable {
    private var value: AppSettings
    private let lock = NSLock()
    init(_ v: AppSettings) { value = v }
    func get() -> AppSettings { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: AppSettings) { lock.lock(); value = v; lock.unlock() }
}

@MainActor
final class AppModel: ObservableObject {
    let store: RadarStore
    let secrets: SecretStore = KeychainStore()
    let engine: RadarEngine
    private let box: SettingsBox
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            box.set(settings)
            try? store.setSetting(AppSettings.storageKey, settings)
        }
    }
    @Published var section: NavSection = .today
    @Published var articles: [Article] = []
    @Published var selectedID: Int64?
    @Published var search = ""
    @Published var showAll = false
    @Published var sources: [SourceConfig] = []
    @Published var dailyBriefings: [Briefing] = []
    @Published var weeklyBriefings: [Briefing] = []
    @Published var running: String?
    @Published var lastMessage: String = ""
    @Published var dataVersion = 0
    @Published var launchAtLogin = false
    /// Model IDs last fetched from each provider's /models, for the quick model menu.
    @Published var providerModels: [String: [String]] = [:] {
        didSet { try? store.setSetting("provider.models", providerModels) }
    }

    var notificationsAvailable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    init() {
        // GAR_DATA_DIR points the app at another data folder (testing / multiple profiles).
        let dir = ProcessInfo.processInfo.environment["GAR_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? RadarStore.defaultDirectory()
        do {
            store = try RadarStore(path: dir.appendingPathComponent("radar.sqlite").path)
        } catch {
            fatalError("无法打开本地数据库：\(error)")
        }
        try? store.seedSourcesIfNeeded()
        var s = store.setting(AppSettings.storageKey, as: AppSettings.self) ?? AppSettings()
        // One-time: the user asked for no budget limits; earlier builds saved 300k tokens / $0.50 / 12k per task.
        if store.setting("migration.budget-unlimited", as: Bool.self) != true {
            s.budget.dailyTokenLimit = 0; s.budget.dailyCostLimitUSD = 0; s.budget.maxTokensPerTask = 0
            try? store.setSetting(AppSettings.storageKey, s)
            try? store.setSetting("migration.budget-unlimited", true)
        }
        settings = s
        box = SettingsBox(s)
        let b = box
        engine = RadarEngine(store: store, secrets: secrets, settings: { b.get() })
        // Any run still marked 'running' was cut off by quit / crash / power loss.
        try? store.recoverInterruptedRuns(olderThan: Date())
        launchAtLogin = SMAppService.mainApp.status == .enabled
        providerModels = store.setting("provider.models", as: [String: [String]].self) ?? [:]
        reloadAll()
    }

    // MARK: Model switching

    func modelChoices(_ p: ProviderConfig) -> [String] {
        var seen = Set<String>()
        return ([p.model] + (providerModels[p.id] ?? [])).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func selectModel(provider id: String, model m: String) {
        guard let i = settings.providers.firstIndex(where: { $0.id == id }) else { return }
        settings.providers[i].model = m
        settings.activeProviderID = id
        lastMessage = "已切换到 \(settings.providers[i].name) · \(m)"
    }

    /// Fetches /models for every provider that has a key. Failures are reported, not fatal.
    func refreshAllModels() async {
        var notes: [String] = []
        for p in settings.providers {
            guard let key = secrets.get(p.id), !key.isEmpty else { continue }
            do {
                let list = try await LLMClient(config: p, apiKey: key, http: URLSessionHTTPClient(timeout: 30), retryDelays: []).listModels()
                providerModels[p.id] = list
                notes.append("\(p.name) \(list.count) 个")
            } catch {
                notes.append("\(p.name) 获取失败")
            }
        }
        lastMessage = notes.isEmpty ? "没有已设置 Key 的 Provider" : "模型列表：" + notes.joined(separator: "，")
    }

    // MARK: Lifecycle

    func start() {
        guard timer == nil else { return }
        if notificationsAvailable {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        // A light timer. It does not keep the Mac awake; missed slots are caught up on wake / launch.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        timer?.tolerance = 20
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give Wi-Fi a moment to reconnect.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await self?.tick()
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await tick()
        }
    }

    func tick() async {
        guard running == nil else { return }
        running = "检查计划任务…"
        let outcome = await engine.tick()
        running = nil
        if let outcome { handle(outcome) }
    }

    func refreshNow() async {
        guard running == nil else { return }
        running = "正在采集与分析…"
        let outcome = await engine.run(.refresh)
        running = nil
        if let outcome { handle(outcome) } else { lastMessage = "已有任务在运行" }
    }

    func generateBriefing(_ kind: BriefingKind) async {
        guard running == nil else { return }
        running = kind == .daily ? "正在生成今日简报…" : "正在生成每周总结…"
        let sched = Scheduler(settings: settings.schedule)
        let job: JobKind = kind == .daily ? .daily : .weekly
        let outcome = await engine.run(job, period: sched.periodKey(job, slot: Date()))
        running = nil
        if let outcome { handle(outcome) }
    }

    func analyzePending() async {
        guard running == nil else { return }
        running = "AI 分析待处理资讯…"
        let (n, stop) = await engine.analyzePending(limit: settings.budget.autoAnalyzeLimit)
        running = nil
        lastMessage = "AI 分析 \(n) 条" + (stop.map { "；\($0)" } ?? "")
        reloadAll()
    }

    private func handle(_ o: JobOutcome) {
        lastMessage = "\(o.job.displayName)：\(o.message)"
        reloadAll()
        let n = settings.notifications
        if o.status == "failed", n.failureNotification {
            notify(title: "Global AI Radar 任务失败", body: o.message)
        } else if let b = o.briefing, n.briefingNotification {
            notify(title: o.job == .weekly ? "每周 AI 技术总结已生成" : "今日 AI 简报已生成", body: b.headline)
        }
        if n.majorEventAlerts, let major = try? store.unnotifiedMajor(minScore: n.majorEventMinScore, since: Date().addingTimeInterval(-86400)) {
            for a in major { notify(title: "重大 AI 动态 · \(a.sourceName)", body: a.zhTitle ?? a.title) }
            try? store.markNotified(major.map(\.id))
        }
    }

    func notify(title: String, body: String) {
        guard notificationsAvailable else { return }
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func setPaused(_ p: Bool) { settings.schedule.paused = p }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastMessage = on ? "已设置开机自启动" : "已关闭开机自启动"
        } catch {
            lastMessage = "开机自启动设置失败：\(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Data

    func reloadAll() {
        sources = (try? store.sources()) ?? []
        dailyBriefings = store.briefings(kind: .daily)
        weeklyBriefings = store.briefings(kind: .weekly)
        reloadArticles()
        dataVersion += 1
    }

    func reloadArticles() {
        var q = ArticleQuery()
        q.search = search
        q.includeFiltered = showAll
        switch section {
        case .bookmarks: q.bookmarkedOnly = true; q.sort = .time
        case .feed: q.sort = .time; q.since = search.isEmpty ? Date().addingTimeInterval(-14 * 86400) : nil
        case .engineering, .models, .opensource, .research, .industry:
            q.category = section.category
            q.since = search.isEmpty ? Date().addingTimeInterval(-30 * 86400) : nil
        default: break
        }
        articles = (try? store.articles(q)) ?? []
    }

    func articles(ids: [Int64]) -> [Int64: Article] {
        var q = ArticleQuery(); q.ids = ids; q.limit = 500
        return Dictionary(((try? store.articles(q)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func toggleBookmark(_ id: Int64) {
        guard let a = try? store.article(id) else { return }
        try? store.setBookmarked(id, !a.isBookmarked)
        reloadArticles(); dataVersion += 1
    }

    func markRead(_ id: Int64) { try? store.setRead(id) }

    // MARK: Sources

    func save(source: SourceConfig) { try? store.saveSource(source); reloadAll() }
    func delete(source id: String) { try? store.deleteSource(id); reloadAll() }

    func collect(sourceID: String) async {
        guard running == nil else { return }
        running = "采集中…"
        let r = await engine.collect(sourceIDs: [sourceID])
        running = nil
        lastMessage = r.first.map { $0.error.map { "采集失败：\($0)" } ?? "采集 \($0.fetched) 条，新增 \($0.inserted) 条" } ?? ""
        reloadAll()
    }

    // MARK: Status

    var nextDaily: Date? { Scheduler(settings: settings.schedule).nextSlot(.daily, after: Date()) }
    var nextWeekly: Date? { Scheduler(settings: settings.schedule).nextSlot(.weekly, after: Date()) }
    var lastRunText: String {
        guard let r = store.recentRuns(limit: 1).first else { return "尚未运行" }
        return "\(JobKind(rawValue: r.job)?.displayName ?? r.job) · \(r.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(statusLabel(r.status))"
    }
    func statusLabel(_ s: String) -> String {
        switch s { case "success": return "成功"; case "failed": return "失败"; case "running": return "运行中"; case "interrupted": return "中断"; default: return s }
    }
}
