import Foundation
import RadarCore

// radar-cli: headless checks against the real network, using a separate database.
//   radar-cli sources [db-path]     collect every default source once and print per-source results
//   radar-cli stats   [db-path]     print stored counts
let args = CommandLine.arguments
let cmd = args.count > 1 ? args[1] : "sources"
let dbPath = args.count > 2 ? args[2] : NSTemporaryDirectory() + "radar-cli.sqlite"

let store = try RadarStore(path: dbPath)
try store.seedSourcesIfNeeded()

switch cmd {
case "sources":
    let all = try store.sources()
    // Probe every source, including disabled ones, so their status is documented.
    let results = await Collector(store: store, http: URLSessionHTTPClient()).collect(sourceIDs: all.map(\.id))
    var ok = 0
    for r in results {
        let enabled = all.first { $0.id == r.sourceID }?.enabled ?? false
        let mark = r.error == nil ? "OK  " : "FAIL"
        if r.error == nil { ok += 1 }
        print("\(mark) \(enabled ? " " : "[disabled]") \(r.sourceName.padding(toLength: 40, withPad: " ", startingAt: 0)) fetched=\(r.fetched) new=\(r.inserted) dup=\(r.duplicates) \(r.error ?? "")")
    }
    print("---\n\(ok)/\(results.count) sources OK; articles stored: \(store.articleCount()); db: \(dbPath)")
case "stats":
    var q = ArticleQuery(); q.includeFiltered = true; q.limit = 100000
    let a = try store.articles(q)
    let byStatus = Dictionary(grouping: a, by: \.status.rawValue).mapValues(\.count)
    let byOrigin = Dictionary(grouping: a, by: \.contentOrigin.rawValue).mapValues(\.count)
    print("articles (cluster representatives): \(a.count), all rows: \(store.articleCount())")
    print("status: \(byStatus)\norigin: \(byOrigin)")
default:
    print("usage: radar-cli [sources|stats] [db-path]")
}
