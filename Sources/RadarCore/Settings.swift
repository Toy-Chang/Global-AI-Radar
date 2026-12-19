import Foundation

public struct BudgetSettings: Codable, Hashable, Sendable {
    /// Cap on tokens (input+output) per local calendar day. 0 = no limit.
    public var dailyTokenLimit: Int = 0
    /// Hard cap on estimated cost (USD) per day. 0 = cost cap disabled (token cap still applies).
    public var dailyCostLimitUSD: Double = 0
    /// Upper bound for a single task (one request, input + output). 0 = no limit.
    public var maxTokensPerTask: Int = 0
    /// Automatically analyze (classify / score / summarize) new items after collection.
    public var autoAnalyze: Bool = true
    /// Max articles auto-analyzed per run (the rest stays pending, can be triggered manually).
    public var autoAnalyzeLimit: Int = 40
    /// Use LLM to write the daily / weekly briefing (otherwise a local ranking-based briefing).
    public var llmBriefing: Bool = true
    public init() {}
}

public struct ScheduleSettings: Codable, Hashable, Sendable {
    public var paused: Bool = false
    public var dailyEnabled: Bool = true
    public var dailyHour: Int = 8
    public var dailyMinute: Int = 30
    public var weeklyEnabled: Bool = true
    /// Calendar weekday, 1 = Sunday ... 7 = Saturday.
    public var weeklyWeekday: Int = 1
    public var weeklyHour: Int = 20
    public var weeklyMinute: Int = 0
    /// Background refresh (collect + analyze) interval in minutes. 0 = off.
    public var refreshIntervalMinutes: Int = 180
    /// Run a missed daily / weekly job after wake or launch.
    public var catchUpMissed: Bool = true
    public var maxRetries: Int = 3
    public var retryDelayMinutes: Int = 15
    public init() {}
}

public struct NotificationSettings: Codable, Hashable, Sendable {
    public var briefingNotification: Bool = true
    public var majorEventAlerts: Bool = false
    public var majorEventMinScore: Int = 90
    public var failureNotification: Bool = true
    public init() {}
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var providers: [ProviderConfig] = ProviderConfig.defaults
    public var activeProviderID: String = "deepseek"
    public var budget = BudgetSettings()
    public var schedule = ScheduleSettings()
    public var notifications = NotificationSettings()
    public init() {}

    public var activeProvider: ProviderConfig? { providers.first { $0.id == activeProviderID } }

    public static let storageKey = "app.settings.v1"
}
