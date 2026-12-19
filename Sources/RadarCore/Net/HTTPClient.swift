import Foundation

public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPClient: HTTPClient {
    let session: URLSession
    public static let userAgent = "GlobalAIRadar/1.0 (macOS; personal feed reader)"

    public init(timeout: TimeInterval = 25) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 3
        cfg.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        cfg.waitsForConnectivity = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else { throw RadarError.parse("非 HTTP 响应") }
        return (data, http)
    }
}

extension HTTPClient {
    /// GET with a size cap; throws on non-2xx.
    public func get(_ url: URL, accept: String? = nil, headers: [String: String] = [:], maxBytes: Int = 8_000_000) async throws -> Data {
        var r = URLRequest(url: url)
        if let accept { r.setValue(accept, forHTTPHeaderField: "Accept") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await send(r)
        guard (200..<300).contains(resp.statusCode) else { throw RadarError.http(resp.statusCode, url.absoluteString) }
        guard data.count <= maxBytes else { throw RadarError.parse("响应过大 (\(data.count) bytes)") }
        return data
    }

    public func getString(_ url: URL, maxBytes: Int = 8_000_000) async throws -> String {
        let d = try await get(url, maxBytes: maxBytes)
        return String(decoding: d, as: UTF8.self)
    }
}
