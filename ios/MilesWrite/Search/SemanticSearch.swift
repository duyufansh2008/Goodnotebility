import Foundation
import NaturalLanguage
import Accelerate
import SQLite3

/// The search actor owns this bounded cache. No embeddings, queries or FTS rows go to disk.
actor SemanticSearch {
    private final class Corpus {
        let db: OpaquePointer
        var texts = [String]()
        init?() {
            var handle: OpaquePointer?
            guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let handle,
                  sqlite3_exec(handle, "CREATE VIRTUAL TABLE chunks USING fts5(words, hanPairs)", nil, nil, nil) == SQLITE_OK
            else { sqlite3_close(handle); return nil }
            db = handle
        }
        deinit { sqlite3_close(db) }

        func prepare(_ passages: [Entry]) throws -> Bool {
            let next = passages.map(\.text)
            if next == texts { return true }
            guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return false }
            defer { if sqlite3_get_autocommit(db) == 0 { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
            var insert: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO chunks(rowid,words,hanPairs) VALUES(?,?,?)"
            guard sqlite3_prepare_v2(db,sql,-1,&insert,nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(insert) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (id, text) in next.enumerated() where !texts.indices.contains(id) || texts[id] != text {
                try Task.checkCancellation()
                let words = SemanticSearch.terms(text).joined(separator: " ")
                guard sqlite3_reset(insert) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 1, Int64(id)) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, words, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 3, SemanticSearch.hanPairColumn(text), -1, transient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE else { return false }
            }
            if next.count < texts.count {
                guard sqlite3_exec(db, "DELETE FROM chunks WHERE rowid >= \(next.count)", nil,nil,nil) == SQLITE_OK else { return false }
            }
            guard sqlite3_exec(db,"COMMIT",nil,nil,nil) == SQLITE_OK else { return false }
            texts = next
            return true
        }
    }
    private var corpora = [String: Corpus]()
    private var recent = [String]()
    private(set) var tablesBuilt = 0
    typealias Entry = BoardSearchIndex.Entry
    private var vectors = NSCache<NSData, Vector>()
    // Instance ownership is an epoch: clearRelated drops the engine on a
    // workspace change; tutor-local, ephemeral engines never share results.
    private final class Batch {
        var waiters = [UUID: AsyncStream<Void>.Continuation]()
        var result: [[Double]?]?
    }
    private var flights = [[Data]: Batch]()
    private var models = [(language: NLLanguage, revision: Int, model: NLEmbedding)]()
    private final class Vector: NSObject {
        let values: [Double]
        init(_ values: [Double]) { self.values = values }
    }

    init() { vectors.totalCostLimit = 16 * 1024 * 1024 }

    static func terms(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var words = [String]()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let value = BoardSearchIndex.fold(String(text[range]))
            if value.count > 1, value.allSatisfy({ $0.isLetter || $0.isNumber }) { words.append(value) }
            return words.count < 96
        }
        return words
    }

    // NLTokenizer word boundaries may differ between a short query and mixed-script PDF prose.
    // This second, low-weight FTS column represents exact adjacency inside one Han run only.
    // The numeric separator is a real unicode61 token, so phrases cannot bridge punctuation.
    private static func hanRuns(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.unicodeScalars.contains(where: { $0.properties.isIdeographic }) })
            .filter { $0.count >= 2 }.map { BoardSearchIndex.fold(String($0)) }
    }

    private static func pairs(_ run: String) -> String {
        zip(run, run.dropFirst()).map { String([$0.0, $0.1]) }.joined(separator: " ")
    }

    static func hanPairColumn(_ text: String) -> String {
        hanRuns(text).map(pairs).joined(separator: " 0 ")
    }

    struct LexicalQuery: Sendable {
        let terms: [String]
        let match: String

        init(_ text: String) {
            func unique(_ values: [String]) -> [String] {
                var seen = Set<String>()
                return values.filter { seen.insert($0).inserted }
            }
            // Quote even operator words and double embedded quotes. SQL binding alone
            // would not prevent the user's text from being interpreted as FTS syntax.
            func quoted(_ value: String) -> String {
                "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            // UI queries are shorter; bound model-supplied tutor queries as well.
            let bounded = String(text.prefix(180))
            let words = unique(SemanticSearch.terms(bounded))
            let runs = SemanticSearch.hanRuns(bounded)
            terms = unique(words + runs)
            let han = unique(runs + words.flatMap { SemanticSearch.hanRuns($0) })
            let wordClauses = words.prefix(12).map { "words : " + quoted($0) }
            let pairClauses = han.prefix(12).map { "hanPairs : " + quoted(SemanticSearch.pairs($0)) }
            match = (wordClauses + pairClauses).joined(separator: " OR ")
        }
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count else { return .nan }
        return a.count < 64 ? zip(a,b).reduce(0.0) { $0 + $1.0 * $1.1 } : vDSP.dot(a,b)
    }

    private func model(for language: NLLanguage) async throws -> NLEmbedding? {
        let revision = NLEmbedding.currentSentenceEmbeddingRevision(for: language)
        guard revision > 0 else { return nil }
        models.removeAll { $0.language == language && $0.revision != revision }
        if let index = models.firstIndex(where: { $0.language == language }) {
            let hit = models.remove(at: index)
            models.append(hit)
            return hit.model
        }
        return try await LocalInferenceGate.recognition(.interactive) {
            try SearchModel.checkPower()
            if let hit = self.models.first(where: { $0.language == language && $0.revision == revision }) {
                return hit.model
            }
            guard let device = NLEmbedding.sentenceEmbedding(for: language, revision: revision) else { return nil }
            self.models.append((language, revision, device))
            if self.models.count > 2 { self.models.removeFirst() }
            return device
        }
    }

    /// Passages, locations and FTS row IDs belong to a single row revision.
    /// A normalized native vector has no location: only its exact input,
    /// model and authorization lane matter. This namespace lives in the
    /// workspace's existing disposable engine, not in a shared or disk cache.
    struct NotebookScope {
        let corpus: String
        let vectors: String

        init(indexKey: String, rowID: String, configuration: String, recordings: Bool, formulas: Bool) {
            func field(_ value: String) -> String { "\(value.utf8.count):\(value)" }
            let lane = field(indexKey) + field(configuration) + (recordings ? "1" : "0") + (formulas ? "1" : "0")
            vectors = lane
            corpus = lane + field(rowID)
        }
    }

    // Byte-exact prefix framing: neither delimiter-like user text nor Unicode
    // normalization may alias different input or a different model revision.
    static func vectorKey(scope: String, language: String, revision: Int, dimension: Int, text: String) -> Data {
        let prefix = "\(scope.utf8.count):\(scope)\(language.utf8.count):\(language)/\(revision)/\(dimension)/"
        var bytes = Data(prefix.utf8)
        bytes.append(contentsOf: text.utf8)
        return bytes
    }

    private func vectorsFor(_ texts: [String], scope: String, language: NLLanguage,
                            model: NLEmbedding) async throws -> [[Double]?] {
        let keys = texts.map { Self.vectorKey(scope: scope, language: language.rawValue,
            revision: model.revision, dimension: model.dimension, text: $0) }
        try Task.checkCancellation()
        let cached = keys.map { vectors.object(forKey: $0 as NSData)?.values }
        if cached.allSatisfy({ $0 != nil }) { return cached }

        // Only a matching, bounded deterministic batch can join. A cancelled
        // subscriber detaches; if the producer is cancelled a survivor retries.
        while let pending = flights[keys] {
            let id = UUID()
            let (stream, wake) = AsyncStream<Void>.makeStream()
            pending.waiters[id] = wake
            for await _ in stream {}
            pending.waiters[id] = nil
            try Task.checkCancellation()
            if let result = pending.result { return result }
        }
        let batch = Batch()
        flights[keys] = batch
        defer {
            flights[keys] = nil
            for waiter in batch.waiters.values { waiter.finish() }
        }
        let result: [[Double]?] = try await LocalInferenceGate.recognition(.interactive) {
            try SearchModel.checkPower()
            return try zip(texts, keys).map { pair -> [Double]? in
                let (text, bytes) = pair
                try Task.checkCancellation()
                let key = bytes as NSData
                if let hit = self.vectors.object(forKey: key) { return hit.values }
                guard let raw = model.vector(for: text) else { return nil }
                let length = sqrt(Self.dot(raw, raw))
                guard length.isFinite, length > 0 else { return nil }
                let unit = raw.count >= 64 ? vDSP.divide(raw, length) : raw.map { $0 / length }
                self.vectors.setObject(Vector(unit), forKey: key, cost: unit.count * 8 + bytes.count)
                return unit
            }
        }
        batch.result = result
        return result
    }

    /// Only the first 24 semantic IDs feed rank fusion. Keep a short run of
    /// challengers rather than retaining every qualifying score until the end.
    struct SemanticLeaders {
        private static let limit = 24
        private var candidates = [(id: Int, score: Double)]()
        private var cutoff: Double?

        mutating func consider(id: Int, score: Double) {
            guard score >= 0.52 else { return }
            // A later tie cannot displace the 24 already ahead of it.
            if let cutoff, score <= cutoff { return }
            candidates.append((id, score))
            if candidates.count == 2 * Self.limit {
                // Stable sort preserves encounter order both within each run
                // and across runs (the survivors always precede challengers).
                candidates.sort { $0.score > $1.score }
                candidates.removeLast(Self.limit)
                cutoff = candidates[Self.limit - 1].score
            }
        }

        var ids: [Int] {
            candidates.sorted { $0.score > $1.score }.prefix(Self.limit).map(\.id)
        }
    }

    static func fusion(lexical: [Int], semantic: [Int]) -> [(Int, Double)] {
        var scores = [Int: Double]()
        for list in [lexical, semantic] {
            for (i, id) in list.enumerated() { scores[id, default: 0] += 1 / Double(60 + i) }
        }
        return scores.map { ($0.key, $0.value) }.sorted { a, b in
            a.1 == b.1 ? a.0 < b.0 : a.1 > b.1
        }
    }

    // Keep fallback keyword matches available when the device lacks a sentence model.
    func keywordOrder(_ query: LexicalQuery, passages: [Entry], scope: String) throws -> [Int] {
        guard !query.match.isEmpty else { return [] }
        if corpora[scope] == nil {
            guard let new = Corpus() else { return [] }
            corpora[scope] = new
            tablesBuilt += 1
        }
        recent.removeAll { $0 == scope }
        recent.append(scope)
        if recent.count > 4 { corpora.removeValue(forKey: recent.removeFirst()) }
        guard let corpus = corpora[scope], try corpus.prepare(passages) else { return [] }
        let db = corpus.db
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var search: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT rowid FROM chunks WHERE chunks MATCH ? ORDER BY bm25(chunks, 1.0, 0.25), rowid LIMIT 32", -1, &search, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(search) }
        guard sqlite3_bind_text(search, 1, query.match, -1, transient) == SQLITE_OK else { return [] }
        var result = [Int]()
        while sqlite3_step(search) == SQLITE_ROW { result.append(Int(sqlite3_column_int64(search, 0))) }
        return result
    }

    /// Two immutable snapshots share the existing array storage. Row IDs still
    /// address the sample first, then the query-specific additions.
    struct RankedPassages {
        private let sampled: [Entry]
        let additions: [Entry]

        init(sampled: [Entry], extra: [Entry]) {
            self.sampled = sampled
            // Preserve separate entries at different positions as well as
            // duplicates within extra; only entries already in sampled are excluded.
            self.additions = extra.filter { !sampled.contains($0) }
        }

        var count: Int { sampled.count + additions.count }

        subscript(id: Int) -> Entry {
            id < sampled.count ? sampled[id] : additions[id - sampled.count]
        }
    }

    func ranked(_ passages: [Entry], query: String, scope: String = "session",
                notebookScope: NotebookScope? = nil,
                extra: [Entry] = [], excluding exact: String? = nil) async throws -> [(Entry, Double)] {
        guard !passages.isEmpty || !extra.isEmpty else { return [] }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let corpus = RankedPassages(sampled: passages, extra: extra)
        func includes(_ passage: Entry) -> Bool {
            guard let exact, !exact.isEmpty else { return true }
            return !BoardSearchIndex.fold(passage.text).contains(exact)
        }
        let lexical = LexicalQuery(query)
        let known = try keywordOrder(lexical, passages: passages, scope: notebookScope?.corpus ?? scope).filter { includes(passages[$0]) }
        let scoredAdditions: [(id: Int, score: Int)] = corpus.additions.enumerated().map { offset, passage in
            let text = BoardSearchIndex.fold(passage.text)
            let score = lexical.terms.filter { term in text.contains(term) }.count
            return (id: passages.count + offset, score: score)
        }
        let added = scoredAdditions.filter { $0.score > 0 && includes(corpus[$0.id]) }
            .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
            .prefix(16).map(\.id)
        let words = added.isEmpty ? known : Self.fusion(lexical: known, semantic: added).map(\.0)
        // Callers without an explicit notebook partition retain their original session isolation.
        let embeddingScope = notebookScope?.vectors ?? scope
        let language = NLLanguageRecognizer.dominantLanguage(for: query) ?? .english
        var leaders = SemanticLeaders()
        if let model = try await model(for: language),
           let target = try await vectorsFor([query], scope: embeddingScope, language: language, model: model)[0] {
            for start in stride(from: 0, to: corpus.count, by: 8) {
                try await LocalWorkScheduler.shared.checkpoint(.recognition)
                let ids = (start..<min(start + 8, corpus.count)).filter { includes(corpus[$0]) }
                guard !ids.isEmpty else { continue }
                let batch = try await vectorsFor(ids.map { corpus[$0].text }, scope: embeddingScope, language: language, model: model)
                for (index, value) in zip(ids, batch) {
                    guard let value else { continue }
                    let score = Self.dot(value, target)
                    leaders.consider(id: index, score: score)
                }
            }
        }
        return Self.fusion(lexical: words, semantic: leaders.ids).prefix(12).map { (corpus[$0.0], $0.1) }
    }
}
