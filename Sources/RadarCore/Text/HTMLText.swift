import Foundation

/// Lightweight HTML -> plain paragraphs conversion (reader mode). No WebKit, no JS.
public enum HTMLText {
    public struct PageMeta: Sendable {
        public var title: String?
        public var description: String?
        public var published: Date?
        public var author: String?
    }

    private static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static let dropBlocks = regex("<(script|style|noscript|svg|nav|header|footer|form|aside|button|iframe|template|figure)\\b[^>]*>.*?</\\1\\s*>")
    private static let comments = regex("<!--.*?-->")
    private static let blockBreak = regex("</?(p|div|section|article|h[1-6]|li|ul|ol|br|pre|blockquote|tr|table|dd|dt|hr)\\b[^>]*>")
    private static let liOpen = regex("<li\\b[^>]*>")
    private static let anyTag = regex("<[^>]+>")
    private static let metaTag = regex("<meta\\b[^>]*>")
    private static let attr = regex("([a-zA-Z:_-]+)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')")
    private static let titleTag = regex("<title[^>]*>(.*?)</title>")

    public static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }

    /// Returns the inner HTML of the first matching container tag, if any.
    static func innerOf(tag: String, in html: String) -> String? {
        guard let open = html.range(of: "<\(tag)\\b[^>]*>", options: [.regularExpression, .caseInsensitive]),
              let close = html.range(of: "</\(tag)>", options: [.caseInsensitive, .backwards]),
              open.upperBound < close.lowerBound else { return nil }
        return String(html[open.upperBound..<close.lowerBound])
    }

    /// Convert an HTML fragment or page into readable paragraphs.
    public static func paragraphs(fromHTML html: String, maxParagraphs: Int = 300) -> [String] {
        var s = replace(comments, in: html, with: " ")
        s = replace(dropBlocks, in: s, with: " ")
        if let a = innerOf(tag: "article", in: s), a.count > 500 { s = a }
        else if let m = innerOf(tag: "main", in: s), m.count > 500 { s = m }
        else if let b = innerOf(tag: "body", in: s) { s = b }
        s = replace(liOpen, in: s, with: "\u{1F}• ")
        s = replace(blockBreak, in: s, with: "\u{1F}")
        s = replace(anyTag, in: s, with: " ")
        s = decodeEntities(s)
        var out: [String] = []
        var seen = Set<String>()
        for part in s.split(separator: "\u{1F}") {
            let p = TextUtils.collapseWhitespace(String(part))
                .replacingOccurrences(of: " ([.,;:!?)\\]])", with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "([(\\[]) ", with: "$1", options: .regularExpression)
            if p.isEmpty || p == "•" { continue }
            if isBoilerplate(p) { continue }
            if p.count < 3 && !p.contains(where: { $0.isLetter }) { continue }
            if seen.contains(p) && p.count < 200 { continue }
            seen.insert(p)
            out.append(p)
            if out.count >= maxParagraphs { break }
        }
        return out
    }

    /// Share buttons and similar page chrome that reader mode should drop.
    static let boilerplate: Set<String> = [
        "facebook", "twitter", "x", "linkedin", "mail", "email", "share", "copy link", "link copied", "reddit",
        "whatsapp", "print", "copied", "share this", "share on x", "share on linkedin", "share on facebook",
        "previous", "next", "back to top", "skip to content", "skip to main content",
    ]
    static func isBoilerplate(_ p: String) -> Bool {
        var s = p.lowercased()
        if s.hasPrefix("• ") { s.removeFirst(2) }
        return boilerplate.contains(s.trimmingCharacters(in: .whitespaces))
    }

    public static func plainText(fromHTML html: String) -> String {
        paragraphs(fromHTML: html).joined(separator: "\n\n")
    }

    public static func meta(fromHTML html: String) -> PageMeta {
        var m = PageMeta()
        let ns = html as NSString
        var props: [String: String] = [:]
        for match in metaTag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            var attrs: [String: String] = [:]
            let tns = tag as NSString
            for a in attr.matches(in: tag, range: NSRange(location: 0, length: tns.length)) {
                let k = tns.substring(with: a.range(at: 1)).lowercased()
                let r = a.range(at: 3).location != NSNotFound ? a.range(at: 3) : a.range(at: 4)
                attrs[k] = r.location != NSNotFound ? tns.substring(with: r) : ""
            }
            if let key = (attrs["property"] ?? attrs["name"] ?? attrs["itemprop"])?.lowercased(), let c = attrs["content"] {
                if props[key] == nil { props[key] = decodeEntities(c) }
            }
        }
        m.title = props["og:title"] ?? props["twitter:title"]
        if m.title == nil, let t = titleTag.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) {
            m.title = decodeEntities(TextUtils.collapseWhitespace(ns.substring(with: t.range(at: 1))))
        }
        m.description = props["og:description"] ?? props["description"] ?? props["twitter:description"]
        m.published = DateParser.parse(props["article:published_time"] ?? props["datepublished"] ?? props["date"] ?? props["publish_date"])
        if m.published == nil,
           let r = html.range(of: "\"datePublished\"\\s*:\\s*\"([^\"]+)\"", options: .regularExpression) {
            let v = html[r].split(separator: "\"").dropFirst(2).first.map(String.init)
            m.published = DateParser.parse(v)
        }
        m.author = props["author"] ?? props["article:author"]
        if let a = m.author, a.hasPrefix("http") { m.author = nil }
        return m
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "hellip": "…",
        "mdash": "—", "ndash": "–", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”",
        "copy": "©", "reg": "®", "trade": "™", "middot": "·", "bull": "•", "rarr": "→", "larr": "←",
        "times": "×", "deg": "°", "laquo": "«", "raquo": "»", "zwj": "", "zwnj": "", "#8203": "",
    ]

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var rep: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    if let v = UInt32(name.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else if name.hasPrefix("#") {
                    if let v = UInt32(name.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else {
                    rep = named[name]
                }
                if let rep {
                    out += rep
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(ch)
            i = s.index(after: i)
        }
        return out
    }
}
