import Foundation

public struct SourceRunResult: Sendable {
    public var sourceID: String
    public var sourceName: String
    public var fetched: Int
    public var inserted: Int
    public var duplicates: Int
    public var error: String?
}

/// Collection pipeline: fetch -> URL dedup -> content-hash dedup -> cross-source clustering -> local prefilter -> store.
/// Every source is isolated: one failing source never stops the others.
public struct Collector: Sendable {
    let store: RadarStore
    let http: HTTPClient
    let maxConcurrent: Int
    let retryDelayNanos: UInt64

    public init(store: RadarStore, http: HTTPClient, maxConcurrent: Int = 6, retryDelay: Double = 3) {
        self.store = store; self.http = http; self.maxConcurrent = maxConcurrent
        self.retryDelayNanos = UInt64(retryDelay * 1_000_000_000)
    }

    public func collect(sourceIDs: [String]? = nil, now: Date = Date()) async -> [SourceRunResult] {
        let all = ((try? store.sources()) ?? []).filter { s in sourceIDs.map { $0.contains(s.id) } ?? s.enabled }
        var results: [SourceRunResult] = []
        var idx = 0
        while idx < all.count {
            let batch = all[idx..<min(idx + maxConcurrent, all.count)]
            idx += maxConcurrent
            await withTaskGroup(of: (SourceConfig, Result<[RawItem], Error>).self) { g in
                for s in batch {
                    g.addTask {
                        let store = self.store
                        let ctx = FetchContext(http: http, isKnown: { store.isKnownURL($0) }, now: now)
                        do { return (s, .success(try await SourceFetcher.fetch(s, ctx))) } catch is URLError {
                            // One retry for transient network errors (timeouts, dropped connections).
                            try? await Task.sleep(nanoseconds: retryDelayNanos)
                            do { return (s, .success(try await SourceFetcher.fetch(s, ctx))) } catch { return (s, .failure(error)) }
                        } catch { return (s, .failure(error)) }
                    }
                }
                for await (s, r) in g { results.append(record(s, r, now: now)) }
            }
        }
        return results.sorted { $0.sourceName < $1.sourceName }
    }

    func record(_ src: SourceConfig, _ r: Result<[RawItem], Error>, now: Date) -> SourceRunResult {
        var s = (try? store.source(src.id)) ?? src
        s.lastFetchAt = now
        switch r {
        case .failure(let e):
            s.lastStatus = "error"
            s.lastError = TextUtils.truncate((e as? LocalizedError)?.errorDescription ?? e.localizedDescription, 300)
            s.consecutiveFailures += 1
            try? store.saveSource(s)
            return SourceRunResult(sourceID: s.id, sourceName: s.name, fetched: 0, inserted: 0, duplicates: 0, error: s.lastError)
        case .success(let items):
            let (ins, dup) = ingest(items, source: s, now: now)
            s.lastStatus = "ok"; s.lastError = nil; s.lastSuccessAt = now; s.consecutiveFailures = 0; s.lastItemCount = items.count
            try? store.saveSource(s)
            return SourceRunResult(sourceID: s.id, sourceName: s.name, fetched: items.count, inserted: ins, duplicates: dup, error: nil)
        }
    }

    /// Returns (inserted, duplicates).
    public func ingest(_ items: [RawItem], source: SourceConfig, now: Date) -> (Int, Int) {
        var inserted = 0, dups = 0
        let recent = (try? store.recentTitles(since: now.addingTimeInterval(-3 * 86400))) ?? []
        var candidates = recent
        for item in items {
            let canonical = URLNormalizer.normalize(item.url)
            if store.isKnownURL(canonical) { dups += 1; continue }
            let hash = Dedup.contentHash(item)
            if store.articleID(forHash: hash) != nil { dups += 1; continue }
            let cluster = Dedup.findCluster(title: item.title, sourceID: source.id, candidates: candidates)
            let score = Prefilter.score(item, source: source, now: now)
            let status: AnalysisStatus = cluster != nil ? .duplicate : (score < Prefilter.filterThreshold ? .filtered : .pending)
            let new = RadarStore.NewArticle(sourceID: source.id, sourceName: source.name, item: item, canonical: canonical, hash: hash,
                                            clusterID: cluster, localScore: score, status: status)
            guard let id = try? store.insertArticle(new, fetchedAt: now) else { continue }
            try? store.setCategory(id, Prefilter.guessCategory(item, source: source))
            candidates.append(Dedup.Candidate(id: id, cluster: cluster, title: item.title, sourceID: source.id))
            inserted += 1
        }
        return (inserted, dups)
    }
}
