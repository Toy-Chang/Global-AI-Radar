import Foundation

public enum APIProtocol: String, Codable, CaseIterable, Sendable {
    case openAICompatible, anthropicCompatible
    public var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI Compatible (/chat/completions)"
        case .anthropicCompatible: return "Anthropic Compatible (/v1/messages)"
        }
    }
}

/// Provider settings. The API key is NOT part of this struct; it lives in the Keychain under `id`.
public struct ProviderConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var apiProtocol: APIProtocol
    public var baseURL: String
    public var model: String
    public var temperature: Double?
    public var maxTokens: Int
    public var timeout: Double
    /// JSON object merged into the request body, e.g. {"thinking":{"type":"disabled"}} for DeepSeek.
    public var extraBodyJSON: String
    /// Ask for JSON output (OpenAI `response_format: json_object`). Disable if the endpoint rejects it.
    public var jsonMode: Bool
    /// USD per 1M tokens, for cost estimates only.
    public var priceInputPerM: Double
    public var priceOutputPerM: Double

    public init(id: String = UUID().uuidString, name: String, apiProtocol: APIProtocol, baseURL: String, model: String,
                temperature: Double? = 0.2, maxTokens: Int = 4096, timeout: Double = 90, extraBodyJSON: String = "",
                jsonMode: Bool = true, priceInputPerM: Double = 0, priceOutputPerM: Double = 0) {
        self.id = id; self.name = name; self.apiProtocol = apiProtocol; self.baseURL = baseURL; self.model = model
        self.temperature = temperature; self.maxTokens = maxTokens; self.timeout = timeout; self.extraBodyJSON = extraBodyJSON
        self.jsonMode = jsonMode; self.priceInputPerM = priceInputPerM; self.priceOutputPerM = priceOutputPerM
    }

    public func cost(input: Int, output: Int) -> Double {
        (Double(input) * priceInputPerM + Double(output) * priceOutputPerM) / 1_000_000
    }

    var trimmedBase: String {
        var b = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    public var completionURL: URL? {
        switch apiProtocol {
        case .openAICompatible: return URL(string: trimmedBase + "/chat/completions")
        case .anthropicCompatible: return URL(string: trimmedBase + (trimmedBase.hasSuffix("/v1") ? "/messages" : "/v1/messages"))
        }
    }

    public var modelsURL: URL? {
        switch apiProtocol {
        case .openAICompatible: return URL(string: trimmedBase + "/models")
        case .anthropicCompatible: return URL(string: trimmedBase + (trimmedBase.hasSuffix("/v1") ? "/models" : "/v1/models"))
        }
    }

    public static let defaults: [ProviderConfig] = [
        // Prices: DeepSeek official pricing page (peak rate, cache miss) as of 2026-12; editable.
        ProviderConfig(id: "deepseek", name: "DeepSeek 官方", apiProtocol: .openAICompatible, baseURL: "https://api.deepseek.com",
                       model: "deepseek-flash", temperature: 0.2, maxTokens: 4096, timeout: 120,
                       extraBodyJSON: "{\"thinking\":{\"type\":\"disabled\"}}", jsonMode: true,
                       priceInputPerM: 0.30, priceOutputPerM: 1.20),
        ProviderConfig(id: "uuapi-openai", name: "UUAPI (OpenAI 协议)", apiProtocol: .openAICompatible, baseURL: "https://uuapi.io/v1",
                       model: "", temperature: 0.2, maxTokens: 4096, timeout: 120, jsonMode: false),
        ProviderConfig(id: "uuapi-anthropic", name: "UUAPI (Anthropic 协议)", apiProtocol: .anthropicCompatible, baseURL: "https://uuapi.io",
                       model: "", temperature: 0.2, maxTokens: 4096, timeout: 120, jsonMode: false),
    ]
}

public struct LLMRequest: Sendable {
    public var system: String
    public var user: String
    public var maxTokens: Int
    public var json: Bool
    public init(system: String, user: String, maxTokens: Int, json: Bool = true) {
        self.system = system; self.user = user; self.maxTokens = maxTokens; self.json = json
    }
}

public struct LLMResponse: Sendable {
    public var text: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var model: String
    /// True when the endpoint rejected optional params (temperature / extra body / response_format)
    /// and the call succeeded only after they were dropped.
    public var droppedOptionalParams = false
}

public enum LLMError: Error, LocalizedError, Equatable {
    case notConfigured(String)
    case missingKey
    case auth(String)
    case insufficientBalance(String)
    case rateLimited(String)
    case server(Int, String)
    case badRequest(String)
    case timeout
    case network(String)
    case badResponse(String)
    case budgetExceeded(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let m): return "Provider 未配置：\(m)"
        case .missingKey: return "未设置 API Key（设置 → 模型服务）"
        case .auth(let m): return "认证失败（检查 API Key）：\(m)"
        case .insufficientBalance(let m): return "余额不足：\(m)"
        case .rateLimited(let m): return "请求被限流：\(m)"
        case .server(let c, let m): return "服务端错误 \(c)：\(m)"
        case .badRequest(let m): return "请求被拒绝：\(m)"
        case .timeout: return "请求超时"
        case .network(let m): return "网络错误：\(m)"
        case .badResponse(let m): return "响应无法解析：\(m)"
        case .budgetExceeded(let m): return "超出预算：\(m)"
        }
    }

    var retryable: Bool {
        switch self {
        case .rateLimited, .timeout, .network: return true
        case .server(let c, _): return c >= 500
        default: return false
        }
    }
}

/// Talks to an OpenAI-compatible or Anthropic-compatible endpoint. No tools, no browsing: text in, text out.
public struct LLMClient: Sendable {
    public let config: ProviderConfig
    let apiKey: String
    let http: HTTPClient
    let retryDelays: [Double]

    public init(config: ProviderConfig, apiKey: String, http: HTTPClient, retryDelays: [Double] = [2, 6]) {
        self.config = config; self.apiKey = apiKey; self.http = http; self.retryDelays = retryDelays
    }

    public func validate() throws {
        guard config.completionURL != nil, config.baseURL.hasPrefix("https://") || config.baseURL.hasPrefix("http://127.0.0.1") || config.baseURL.hasPrefix("http://localhost")
        else { throw LLMError.notConfigured("Base URL 无效（需 https）") }
        guard !config.model.trimmingCharacters(in: .whitespaces).isEmpty else { throw LLMError.notConfigured("Model ID 为空") }
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
    }

    public func complete(_ req: LLMRequest) async throws -> LLMResponse {
        try validate()
        var attempt = 0
        var minimal = false
        while true {
            do {
                var r = try await once(req, minimal: minimal)
                r.droppedOptionalParams = minimal
                return r
            } catch let e as LLMError {
                // Some models behind a gateway reject optional params with a generic 400.
                // Retry once with only the required fields instead of failing the task.
                if case .badRequest = e, !minimal, hasOptionalParams(req) { minimal = true; continue }
                guard e.retryable, attempt < retryDelays.count else { throw e }
                try await Task.sleep(nanoseconds: UInt64(retryDelays[attempt] * 1_000_000_000))
                attempt += 1
            }
        }
    }

    func hasOptionalParams(_ req: LLMRequest) -> Bool {
        config.temperature != nil || !config.extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (config.apiProtocol == .openAICompatible && req.json && config.jsonMode)
    }

    func buildRequest(_ req: LLMRequest, minimal: Bool = false) throws -> URLRequest {
        var r = URLRequest(url: config.completionURL!)
        r.httpMethod = "POST"
        r.timeoutInterval = config.timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let maxTokens = min(req.maxTokens, config.maxTokens)
        var body: [String: Any]
        switch config.apiProtocol {
        case .openAICompatible:
            r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body = ["model": config.model, "max_tokens": maxTokens, "stream": false,
                    "messages": [["role": "system", "content": req.system], ["role": "user", "content": req.user]]]
            if req.json && config.jsonMode && !minimal { body["response_format"] = ["type": "json_object"] }
        case .anthropicCompatible:
            r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": config.model, "max_tokens": maxTokens, "system": req.system,
                    "messages": [["role": "user", "content": req.user]]]
        }
        if let t = config.temperature, !minimal { body["temperature"] = t }
        let extra = minimal ? "" : config.extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any] else {
                throw LLMError.notConfigured("附加请求参数不是合法 JSON 对象")
            }
            for (k, v) in obj { body[k] = v }
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    func once(_ req: LLMRequest, minimal: Bool) async throws -> LLMResponse {
        let r = try buildRequest(req, minimal: minimal)
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await http.send(r) } catch let e as URLError {
            if e.code == .timedOut { throw LLMError.timeout }
            throw LLMError.network(e.localizedDescription)
        } catch { throw LLMError.network(error.localizedDescription) }
        try Self.checkStatus(resp.statusCode, data)
        return try parse(data)
    }

    static func errorMessage(_ data: Data) -> String {
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = o["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = o["message"] as? String { return m }
            if let e = o["error"] as? String { return e }
        }
        return TextUtils.truncate(String(decoding: data.prefix(300), as: UTF8.self), 200)
    }

    static func checkStatus(_ code: Int, _ data: Data) throws {
        guard !(200..<300).contains(code) else { return }
        let msg = errorMessage(data)
        let lower = msg.lowercased()
        switch code {
        case 401, 403: throw LLMError.auth(msg)
        case 402: throw LLMError.insufficientBalance(msg)
        case 429:
            if lower.contains("quota") || lower.contains("balance") || lower.contains("insufficient") { throw LLMError.insufficientBalance(msg) }
            throw LLMError.rateLimited(msg)
        case 400..<500:
            if lower.contains("balance") || lower.contains("insufficient") || lower.contains("credit") { throw LLMError.insufficientBalance(msg) }
            throw LLMError.badRequest("\(code) \(msg)")
        default: throw LLMError.server(code, msg)
        }
    }

    func parse(_ data: Data) throws -> LLMResponse {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.badResponse(TextUtils.truncate(String(decoding: data.prefix(200), as: UTF8.self), 120))
        }
        let model = (o["model"] as? String) ?? config.model
        switch config.apiProtocol {
        case .openAICompatible:
            guard let choices = o["choices"] as? [[String: Any]], let msg = choices.first?["message"] as? [String: Any] else {
                throw LLMError.badResponse("缺少 choices[0].message")
            }
            let text = (msg["content"] as? String) ?? ""
            let u = o["usage"] as? [String: Any]
            return LLMResponse(text: text, inputTokens: u?["prompt_tokens"] as? Int ?? 0, outputTokens: u?["completion_tokens"] as? Int ?? 0, model: model)
        case .anthropicCompatible:
            guard let content = o["content"] as? [[String: Any]] else { throw LLMError.badResponse("缺少 content") }
            let text = content.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
            let u = o["usage"] as? [String: Any]
            return LLMResponse(text: text, inputTokens: u?["input_tokens"] as? Int ?? 0, outputTokens: u?["output_tokens"] as? Int ?? 0, model: model)
        }
    }

    /// GET /models. Not every provider supports it.
    public func listModels() async throws -> [String] {
        guard let url = config.modelsURL else { throw LLMError.notConfigured("Base URL 无效") }
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        var r = URLRequest(url: url)
        r.timeoutInterval = min(config.timeout, 30)
        switch config.apiProtocol {
        case .openAICompatible: r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .anthropicCompatible:
            r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await http.send(r) } catch { throw LLMError.network(error.localizedDescription) }
        try Self.checkStatus(resp.statusCode, data)
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = o["data"] as? [[String: Any]] else {
            throw LLMError.badResponse("模型列表格式无法识别")
        }
        return arr.compactMap { $0["id"] as? String }.sorted()
    }

    /// Minimal round trip used by "测试连接". Costs a few tokens.
    public func testConnection() async throws -> LLMResponse {
        try await complete(LLMRequest(system: "You are a connectivity check. Reply with the single word OK.",
                                      user: "ping", maxTokens: 16, json: false))
    }
}
