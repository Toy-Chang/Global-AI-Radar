import Foundation
import Testing
@testable import RadarCore

@Suite struct SchedulingTests {
    var cal: Calendar { var c = Calendar(identifier: .iso8601); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return c }
    func at(_ s: String) -> Date {
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)!
    }
    func sched(_ f: (inout ScheduleSettings) -> Void = { _ in }) -> Scheduler {
        var s = ScheduleSettings(); s.dailyHour = 8; s.dailyMinute = 30; s.weeklyWeekday = 1; s.weeklyHour = 20; s.weeklyMinute = 0
        f(&s); return Scheduler(settings: s, calendar: cal)
    }

    @Test func slotsAndNextRun() {
        let s = sched()
        #expect(s.latestSlot(.daily, now: at("2026-12-19 08:29")) == at("2026-12-18 08:30"))
        #expect(s.latestSlot(.daily, now: at("2026-12-19 08:31")) == at("2026-12-19 08:30"))
        #expect(s.nextSlot(.daily, after: at("2026-12-19 08:31")) == at("2026-12-20 08:30"))
        // 2026-12-20 is a Sunday.
        #expect(s.nextSlot(.weekly, after: at("2026-12-19 12:00")) == at("2026-12-20 20:00"))
        #expect(s.latestSlot(.weekly, now: at("2026-12-19 12:00")) == at("2026-12-13 20:00"))
    }

    @Test func missedJobAfterSleepRunsOnceThenStops() {
        let s = sched()
        // Mac slept 07:00 -> 11:00; on wake the 08:30 slot is due.
        let wake = at("2026-12-19 11:00")
        #expect(s.decide(.daily, now: wake) { _ in [] } == .run(period: "2026-12-19"))
        // Once it succeeded, further ticks do nothing (no duplicate).
        #expect(s.decide(.daily, now: wake.addingTimeInterval(600)) { _ in [.init(startedAt: wake, status: "success")] } == .done)
        // A run still in progress blocks a second one.
        #expect(s.decide(.daily, now: wake) { _ in [.init(startedAt: wake, status: "running")] } == .wait)
        // Several days asleep: only the latest slot is run, older ones are skipped.
        #expect(s.decide(.daily, now: at("2026-12-22 09:00")) { _ in [] } == .run(period: "2026-12-22"))
    }

    @Test func catchUpDisabledSkipsLateSlots() {
        let s = sched { $0.catchUpMissed = false }
        #expect(s.decide(.daily, now: at("2026-12-19 08:40")) { _ in [] } == .run(period: "2026-12-19"))
        #expect(s.decide(.daily, now: at("2026-12-19 11:00")) { _ in [] } == .wait)
    }

    @Test func failuresRetryWithDelayThenGiveUp() {
        let s = sched { $0.maxRetries = 2; $0.retryDelayMinutes = 15 }
        let t0 = at("2026-12-19 08:30")
        let f1 = [Scheduler.RunRecord(startedAt: t0, status: "failed")]
        #expect(s.decide(.daily, now: t0.addingTimeInterval(300)) { _ in f1 } == .wait)
        #expect(s.decide(.daily, now: t0.addingTimeInterval(16 * 60)) { _ in f1 } == .run(period: "2026-12-19"))
        let f2 = f1 + [.init(startedAt: t0.addingTimeInterval(16 * 60), status: "interrupted")]
        #expect(s.decide(.daily, now: t0.addingTimeInterval(3600)) { _ in f2 } == .gaveUp)
    }

    @Test func pausedOrDisabledNeverRuns() {
        #expect(sched { $0.paused = true }.decide(.daily, now: at("2026-12-19 09:00")) { _ in [] } == .wait)
        #expect(sched { $0.dailyEnabled = false }.decide(.daily, now: at("2026-12-19 09:00")) { _ in [] } == .wait)
        #expect(!sched { $0.paused = true }.refreshDue(lastRefresh: nil, now: Date()))
        #expect(sched().refreshDue(lastRefresh: Date().addingTimeInterval(-4 * 3600), now: Date()))
        #expect(!sched().refreshDue(lastRefresh: Date().addingTimeInterval(-600), now: Date()))
    }

    @Test func engineTickRunsDueDailyJobOnceAndRecordsIt() async throws {
        let store = try RadarStore.inMemory()
        let http = MockHTTP()
        http.on("feed.test", body: sampleRSS.replacingOccurrences(of: "%DATE%", with: rfc822(Date())))
        try store.saveSource(SourceConfig(id: "f", name: "F", kind: .feed, url: "https://feed.test/rss", group: .official))
        var settings = AppSettings()
        settings.schedule.dailyHour = 0; settings.schedule.dailyMinute = 0
        settings.schedule.weeklyEnabled = false
        let box = SettingsBox(settings)
        let engine = RadarEngine(store: store, secrets: MemorySecretStore(), http: http, settings: { box.get() })
        let now = Date()
        let first = await engine.tick(now: now)
        #expect(first?.job == .daily)
        #expect(first?.status == "success")
        #expect(first?.briefing?.generatedBy == "local")   // no key configured -> local briefing, no LLM call
        #expect(http.requests.allSatisfy { $0.httpMethod != "POST" })
        let second = await engine.tick(now: now.addingTimeInterval(60))
        #expect(second == nil)                               // already done this period, refresh not yet due
        let period = PeriodKey.day(now)
        #expect(try store.runs(job: "daily", period: period).map(\.status) == ["success"])
        #expect(store.briefings(kind: .daily).first?.periodKey == period)
    }

    @Test func interruptedRunIsRecoveredAndRetried() throws {
        let store = try RadarStore.inMemory()
        let t0 = Date().addingTimeInterval(-7200)
        _ = try store.beginJob("daily", period: "2026-12-19", at: t0)   // app quit mid-run
        try store.recoverInterruptedRuns(olderThan: Date().addingTimeInterval(-1800))
        #expect(try store.runs(job: "daily", period: "2026-12-19").map(\.status) == ["interrupted"])
    }
}

extension JobOutcome: Equatable {
    public static func == (a: JobOutcome, b: JobOutcome) -> Bool { a.job == b.job && a.period == b.period && a.status == b.status }
}
