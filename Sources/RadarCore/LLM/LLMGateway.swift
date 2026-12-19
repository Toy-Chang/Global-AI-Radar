import Foundation

/// Single entry point for every LLM call: resolves the active provider + key, enforces budgets, records usage.
public final class LLMGateway: @unchecked Sendable {
    let store: RadarStore
    let secrets: SecretStore
    let http: HTTPClient
    let settings: @Sendable () -> AppSettings
    let retryDelays: [Double]

    public init(store: RadarStore, secrets: SecretStore, http: HTTPClient, retryDelays: [Double] = [2, 6],
                settings: @escaping @Sendable () -> AppSettings) {
        self.store = store; self.secrets = secrets; self.http = http; self.settings = settings; self.retryDelays = retryDelays
    }

    public func client(for p: ProviderConfig? = nil) throws -> LLMClient {
        guard let provider = p ?? settings().activeProvider else { throw LLMError.notConfigured("未选择 Provider") }
        let key = secrets.get(provider.id) ?? ""
        let c = LLMClient(config: provider, apiKey: key, http: http, retryDelays: retryDelays)
        try c.validate()
        return c
    }

    /// True when an active provider is configured with model + key (does not call the network).
    public var isConfigured: Bool { (try? client()) != nil }

    public struct Estimate: Sendable { public var tokens: Int; public var costUSD: Double }

    public func estimate(_ req: LLMRequest) -> Estimate {
        let p = settings().activeProvider
        let input = TextUtils.estimateTokens(req.system + req.user)
        let output = min(req.maxTokens, p?.maxTokens ?? req.maxTokens)
        return Estimate(tokens: input + output, costUSD: p?.cost(input: input, output: output) ?? 0)
    }

    /// Checks budget without calling. Throws `.budgetExceeded` with a readable reason.
    public func checkBudget(_ req: LLMRequest, now: Date = Date()) throws {
        let b = settings().budget
        let est = estimate(req)
        if b.maxTokensPerTask > 0, est.tokens > b.maxTokensPerTask {
            throw LLMError.budgetExceeded("单次任务预估 \(est.tokens) tokens，超过任务上限 \(b.maxTokensPerTask)")
        }
        let used = store.usage(day: PeriodKey.day(now))
        if b.dailyTokenLimit > 0, used.totalTokens + est.tokens > b.dailyTokenLimit {
            throw LLMError.budgetExceeded("今日已用 \(used.totalTokens) tokens，本次预估 \(est.tokens)，超过每日上限 \(b.dailyTokenLimit)")
        }
        if b.dailyCostLimitUSD > 0, used.costUSD + est.costUSD > b.dailyCostLimitUSD {
            throw LLMError.budgetExceeded(String(format: "今日估算费用 $%.4f + 本次 $%.4f，超过每日上限 $%.2f", used.costUSD, est.costUSD, b.dailyCostLimitUSD))
        }
    }

    public func run(task: String, _ req: LLMRequest, now: Date = Date()) async throws -> LLMResponse {
        let c = try client()
        try checkBudget(req, now: now)
        let resp = try await c.complete(req)
        // Fall back to estimates when the provider omits usage, so budgets still apply.
        let input = resp.inputTokens > 0 ? resp.inputTokens : TextUtils.estimateTokens(req.system + req.user)
        let output = resp.outputTokens > 0 ? resp.outputTokens : TextUtils.estimateTokens(resp.text)
        try? store.recordUsage(UsageRecord(day: PeriodKey.day(now), providerName: c.config.name, model: c.config.model, task: task,
                                           inputTokens: input, outputTokens: output, costUSD: c.config.cost(input: input, output: output)), at: now)
        return resp
    }

    public var activeModelLabel: String {
        guard let p = settings().activeProvider else { return "—" }
        return "\(p.name) · \(p.model)"
    }
}
