import Foundation

/// Parses RSS 2.0, RSS 1.0 (RDF) and Atom feeds with Foundation's XMLParser.
public final class FeedParser: NSObject, XMLParserDelegate {
    public struct Entry: Sendable {
        public var title = ""
        public var link = ""
        public var summaryHTML = ""
        public var contentHTML = ""
        public var published: String?
        public var updated: String?
        public var author: String?
        public var guid: String?
    }

    private var entries: [Entry] = []
    private var current: Entry?
    private var text = ""
    private var inAuthor = false

    public static func parse(_ data: Data) throws -> [Entry] {
        let p = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.shouldProcessNamespaces = false
        if !parser.parse() {
            if p.entries.isEmpty {
                throw RadarError.parse("XML 解析失败: \(parser.parserError?.localizedDescription ?? "unknown")")
            }
        }
        return p.entries
    }

    public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                       qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let n = name.lowercased()
        if n == "item" || n == "entry" {
            current = Entry()
        } else if current != nil {
            if n == "link" {
                // Atom: <link rel="alternate" href="..."/>
                if let href = attributes["href"] {
                    let rel = attributes["rel"] ?? "alternate"
                    if rel == "alternate" && (current!.link.isEmpty || attributes["type"] == "text/html") {
                        current!.link = href
                    }
                }
            } else if n == "author" || n == "dc:creator" {
                inAuthor = true
            }
        }
        text = ""
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    public func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        let n = name.lowercased()
        guard current != nil else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch n {
        case "item", "entry":
            if var e = current {
                if e.link.isEmpty, let g = e.guid, g.hasPrefix("http") { e.link = g }
                if !e.link.isEmpty || !e.title.isEmpty { entries.append(e) }
            }
            current = nil
        case "title": if current!.title.isEmpty { current!.title = t }
        case "link": if current!.link.isEmpty && !t.isEmpty { current!.link = t }
        case "description", "summary": if current!.summaryHTML.isEmpty { current!.summaryHTML = t }
        case "content:encoded", "content": if t.count > current!.contentHTML.count { current!.contentHTML = t }
        case "pubdate", "published", "dc:date": if current!.published == nil { current!.published = t }
        case "updated": current!.updated = t
        case "guid", "id": current!.guid = t
        case "name": if inAuthor && current!.author == nil { current!.author = t }
        case "dc:creator": if current!.author == nil && !t.isEmpty { current!.author = t }; inAuthor = false
        case "author":
            if current!.author == nil && !t.isEmpty && !t.contains("\n") { current!.author = t }
            inAuthor = false
        default: break
        }
        text = ""
    }
}

public enum RadarError: Error, LocalizedError, Equatable {
    case http(Int, String)
    case parse(String)
    case config(String)
    case blocked(String)

    public var errorDescription: String? {
        switch self {
        case .http(let c, let u): return "HTTP \(c): \(u)"
        case .parse(let m): return m
        case .config(let m): return m
        case .blocked(let m): return m
        }
    }
}
