import Foundation

public enum JobKind: String, Sendable, CaseIterable {
    case daily, weekly, refresh
    public var displayName: String {
        switch self { case .daily: return "每日简报"; case .weekly: return "每周总结"; case .refresh: return "后台刷新" }
    }
}

/// Pure schedule math (no timers), so catch-up and retry rules are unit-testable.
public struct Scheduler: Sendable {
    public var settings: ScheduleSettings
    public var calendar: Calendar

    public init(settings: ScheduleSettings, calendar: Calendar = .radar) { self.settings = settings; self.calendar = calendar }

    /// Most recent slot at or before `now`.
    public func latestSlot(_ job: JobKind, now: Date) -> Date? {
        switch job {
        case .daily:
            guard settings.dailyEnabled else { return nil }
            let today = calendar.date(bySettingHour: settings.dailyHour, minute: settings.dailyMinute, second: 0, of: now)!
            return today <= now ? today : calendar.date(byAdding: .day, value: -1, to: today)
        case .weekly:
            guard settings.weeklyEnabled else { return nil }
            var c = DateComponents(); c.weekday = settings.weeklyWeekday; c.hour = settings.weeklyHour; c.minute = settings.weeklyMinute
            return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime, direction: .backward)
        case .refresh: return nil
        }
    }

    public func nextSlot(_ job: JobKind, after now: Date) -> Date? {
        switch job {
        case .daily:
            guard settings.dailyEnabled else { return nil }
            let c = DateComponents(hour: settings.dailyHour, minute: settings.dailyMinute)
            return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime)
        case .weekly:
            guard settings.weeklyEnabled else { return nil }
            var c = DateComponents(); c.weekday = settings.weeklyWeekday; c.hour = settings.weeklyHour; c.minute = settings.weeklyMinute
            return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime)
        case .refresh: return nil
        }
    }

    public func periodKey(_ job: JobKind, slot: Date) -> String {
        switch job {
        case .daily: return PeriodKey.day(slot, calendar: calendar)
        case .weekly: return PeriodKey.week(slot, calendar: calendar)
        case .refresh: return "refresh"
        }
    }

    public struct RunRecord: Sendable {
        public var startedAt: Date; public var status: String
        public init(startedAt: Date, status: String) { self.startedAt = startedAt; self.status = status }
    }

    public enum Decision: Equatable, Sendable { case run(period: String), wait, done, gaveUp }

    /// Decides whether `job` should run now given the runs already recorded for the current period.
    /// - The latest missed slot runs once after wake / launch (if catch-up is on), older missed slots are skipped.
    /// - A success, or a run still in progress, blocks duplicates.
    /// - Failures retry after `retryDelayMinutes`, up to `maxRetries` attempts.
    public func decide(_ job: JobKind, now: Date, runs: (String) -> [RunRecord]) -> Decision {
        guard !settings.paused, let slot = latestSlot(job, now: now) else { return .wait }
        let period = periodKey(job, slot: slot)
        let rs = runs(period)
        if rs.contains(where: { $0.status == "success" }) { return .done }
        if rs.contains(where: { $0.status == "running" }) { return .wait }
        if rs.isEmpty {
            // Missed slot: without catch-up only run within 15 min of the slot.
            if !settings.catchUpMissed && now.timeIntervalSince(slot) > 15 * 60 { return .wait }
            return .run(period: period)
        }
        let failures = rs.filter { $0.status != "success" && $0.status != "running" }
        if failures.count >= settings.maxRetries { return .gaveUp }
        let last = failures.map(\.startedAt).max() ?? slot
        return now.timeIntervalSince(last) >= Double(settings.retryDelayMinutes) * 60 ? .run(period: period) : .wait
    }

    public func refreshDue(lastRefresh: Date?, now: Date) -> Bool {
        guard !settings.paused, settings.refreshIntervalMinutes > 0 else { return false }
        guard let l = lastRefresh else { return true }
        return now.timeIntervalSince(l) >= Double(settings.refreshIntervalMinutes) * 60
    }
}
