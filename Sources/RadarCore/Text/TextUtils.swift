import Foundation
import CryptoKit

public enum TextUtils {
    public static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Lowercased word tokens (ASCII words and CJK characters), stop words removed.
    public static func tokens(_ s: String) -> Set<String> {
        let lowered = s.lowercased()
        var out = Set<String>()
        var word = ""
        func flush() {
            if word.count >= 2, !stopWords.contains(word) { out.insert(word) }
            word = ""
        }
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                if ch.unicodeScalars.first.map({ $0.value >= 0x4E00 && $0.value <= 0x9FFF }) == true {
                    flush(); out.insert(String(ch))
                } else {
                    word.append(ch)
                }
            } else { flush() }
        }
        flush()
        return out
    }

    public static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    public static func collapseWhitespace(_ s: String) -> String {
        s.replacingOccurrences(of: "[\\s\\u00A0]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func truncate(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n)) + "…"
    }

    /// Rough token estimate: ~4 ASCII chars per token, ~1 token per CJK char. Errs high.
    public static func estimateTokens(_ s: String) -> Int {
        var ascii = 0, other = 0
        for u in s.unicodeScalars { if u.isASCII { ascii += 1 } else { other += 1 } }
        return ascii / 4 + other + 1
    }

    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "with", "is", "are", "by", "at",
        "from", "as", "its", "it", "new", "how", "we", "our", "your", "you", "this", "that", "into",
        "now", "be", "can", "via", "using", "use", "about", "what", "why", "announcing", "introducing",
    ]
}

public enum URLNormalizer {
    static let trackingParams: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "ref", "ref_src", "fbclid", "gclid", "mc_cid", "mc_eid",
    ]

    /// Canonical form used for URL de-duplication.
    public static func normalize(_ raw: String) -> String {
        guard var c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return raw }
        c.scheme = (c.scheme ?? "https").lowercased() == "http" ? "https" : (c.scheme ?? "https").lowercased()
        c.host = c.host?.lowercased()
        if c.host?.hasPrefix("www.") == true { c.host = String(c.host!.dropFirst(4)) }
        c.fragment = nil
        if let items = c.queryItems {
            let kept = items.filter { !trackingParams.contains($0.name.lowercased()) }
            c.queryItems = kept.isEmpty ? nil : kept.sorted { $0.name < $1.name }
        }
        var path = c.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        c.path = path
        // arXiv: drop version suffix so v1/v2 dedupe
        if c.host == "arxiv.org", let r = path.range(of: "v[0-9]+$", options: .regularExpression) {
            c.path = String(path[..<r.lowerBound])
        }
        return c.string ?? raw
    }
}

public enum DateParser {
    private static let rfc822: [DateFormatter] = {
        ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z",
         "EEE, d MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z",
         "yyyy-MM-dd'T'HH:mm:ssZZZZZ", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"].map {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = $0
            return f
        }
    }()
    private static let lock = NSLock()

    public static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        lock.lock(); defer { lock.unlock() }
        for f in rfc822 { if let d = f.date(from: s) { return d } }
        return nil
    }
}

extension Calendar {
    public static var radar: Calendar {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = .current
        c.firstWeekday = 2
        return c
    }
}

public enum PeriodKey {
    public static func day(_ d: Date, calendar: Calendar = .radar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public static func week(_ d: Date, calendar: Calendar = .radar) -> String {
        let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
        return String(format: "%04d-W%02d", c.yearForWeekOfYear!, c.weekOfYear!)
    }
}
