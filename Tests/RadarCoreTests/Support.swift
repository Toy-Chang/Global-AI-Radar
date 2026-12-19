import Foundation
@testable import RadarCore

/// Routes requests to canned responses by URL substring. Records every request.
final class MockHTTP: HTTPClient, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    private var routes: [(String, Handler)] = []
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func on(_ substring: String, _ h: @escaping Handler) { lock.lock(); routes.append((substring, h)); lock.unlock() }
    func on(_ substring: String, status: Int = 200, body: String) { on(substring) { _ in (status, Data(body.utf8)) } }

    private func route(_ request: URLRequest) -> Handler? {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        let url = request.url!.absoluteString
        return routes.last { url.contains($0.0) }?.1
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let h = route(request)
        guard let h else { throw URLError(.cannotFindHost) }
        let (code, data) = try h(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }

    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    func bodies(containing s: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url!.absoluteString.contains(s) }.compactMap {
            $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }
}

/// OpenAI-style chat completion response body.
func openAIReply(_ content: String, input: Int = 100, output: Int = 50) -> Data {
    let o: [String: Any] = ["model": "mock-model", "choices": [["message": ["role": "assistant", "content": content]]],
                            "usage": ["prompt_tokens": input, "completion_tokens": output]]
    return try! JSONSerialization.data(withJSONObject: o)
}

func userPrompt(_ r: URLRequest) -> String {
    guard let b = r.httpBody, let o = try? JSONSerialization.jsonObject(with: b) as? [String: Any],
          let msgs = o["messages"] as? [[String: Any]] else { return "" }
    return (msgs.last?["content"] as? String) ?? ""
}

final class SettingsBox: @unchecked Sendable {
    private var value: AppSettings
    private let lock = NSLock()
    init(_ v: AppSettings) { value = v }
    func get() -> AppSettings { lock.lock(); defer { lock.unlock() }; return value }
    func update(_ f: (inout AppSettings) -> Void) { lock.lock(); f(&value); lock.unlock() }
}

func testSettings() -> AppSettings {
    var s = AppSettings()
    s.providers = [
        ProviderConfig(id: "p1", name: "Mock OpenAI", apiProtocol: .openAICompatible, baseURL: "https://mock-openai.test/v1",
                       model: "m1", priceInputPerM: 1, priceOutputPerM: 2),
        ProviderConfig(id: "p2", name: "Mock Anthropic", apiProtocol: .anthropicCompatible, baseURL: "https://mock-anthropic.test",
                       model: "claude-x", temperature: nil),
    ]
    s.activeProviderID = "p1"
    return s
}

func makeArticle(_ store: RadarStore, title: String, url: String, content: String = "", source: String = "src",
                 score: Double = 50, now: Date = Date()) throws -> Int64 {
    let item = RawItem(url: url, title: title, publishedAt: now, summary: TextUtils.truncate(content, 200), content: content,
                       origin: content.isEmpty ? .metadata : .feedFull)
    return try store.insertArticle(.init(sourceID: source, sourceName: source, item: item, canonical: URLNormalizer.normalize(url),
                                         hash: Dedup.contentHash(item), clusterID: nil, localScore: score, status: .pending), fetchedAt: now)
}

let sampleRSS = """
<?xml version="1.0"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/"><channel><title>T</title>
<item><title>Introducing the Agents SDK &amp; MCP</title><link>https://example.com/a?utm_source=rss</link>
<pubDate>%DATE%</pubDate><dc:creator>Jane</dc:creator><description><![CDATA[<p>Short <b>excerpt</b>.</p>]]></description></item>
<item><title>Old post</title><link>https://example.com/old</link><pubDate>Mon, 01 Jan 2018 00:00:00 +0000</pubDate><description>x</description></item>
</channel></rss>
"""

let sampleAtom = """
<?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>R</title>
<entry><id>tag:github.com,2008:Repository/1/v2.0.0</id><title>v2.0.0</title><updated>%DATE%</updated>
<link rel="alternate" type="text/html" href="https://github.com/o/r/releases/tag/v2.0.0"/><author><name>bot</name></author>
<content type="html">&lt;h2&gt;Features&lt;/h2&gt;&lt;ul&gt;&lt;li&gt;New tool calling API&lt;/li&gt;&lt;/ul&gt;</content></entry>
</feed>
"""

func rfc822(_ d: Date) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"; return f.string(from: d)
}
