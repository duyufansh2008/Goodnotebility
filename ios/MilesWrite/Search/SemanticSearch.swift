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
    private var vectors = NSCache<NSString, Vector>()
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

    private func vector(_ text: String, model: NLEmbedding, language: NLLanguage) -> [Double]? {
        let key = (language.rawValue + ":" + text) as NSString
        if let hit = vectors.object(forKey: key) { return hit.values }
        guard let raw = model.vector(for: text) else { return nil }
        let length = sqrt(Self.dot(raw, raw))
        guard length.isFinite, length > 0 else { return nil }
        let unit = raw.count >= 64 ? vDSP.divide(raw, length) : raw.map { $0 / length }
        vectors.setObject(Vector(unit), forKey: key, cost: unit.count * 8 + text.utf8.count)
        return unit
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

    func ranked(_ passages: [Entry], query: String, scope: String = "session",
                extra: [Entry] = [], excluding exact: String? = nil) async throws -> [(Entry, Double)] {
        guard !passages.isEmpty || !extra.isEmpty else { return [] }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let additions = extra.filter { !passages.contains($0) }
        let corpus = passages + additions
        func includes(_ passage: Entry) -> Bool {
            guard let exact, !exact.isEmpty else { return true }
            return !BoardSearchIndex.fold(passage.text).contains(exact)
        }
        let lexical = LexicalQuery(query)
        let known = try keywordOrder(lexical, passages: passages, scope: scope).filter { includes(passages[$0]) }
        let scoredAdditions: [(id: Int, score: Int)] = additions.enumerated().map { offset, passage in
            let text = BoardSearchIndex.fold(passage.text)
            let score = lexical.terms.filter { term in text.contains(term) }.count
            return (id: passages.count + offset, score: score)
        }
        let added = scoredAdditions.filter { $0.score > 0 && includes(corpus[$0.id]) }
            .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
            .prefix(16).map(\.id)
        let words = added.isEmpty ? known : Self.fusion(lexical: known, semantic: added).map(\.0)
        let language = NLLanguageRecognizer.dominantLanguage(for: query) ?? .english
        var scores = [(Int, Double)]()
        if let model = NLEmbedding.sentenceEmbedding(for: language),
           let target = vector(query, model: model, language: language) {
            for (index, passage) in corpus.enumerated() {
                if index.isMultiple(of: 8) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
                guard includes(passage), let v = vector(passage.text, model: model, language: language) else { continue }
                let score = Self.dot(v, target)
                if score >= 0.52 { scores.append((index, score)) }
            }
        }
        let semantic = scores.sorted { $0.1 > $1.1 }.prefix(24).map { $0.0 }
        return Self.fusion(lexical: words, semantic: semantic).prefix(12).map { (corpus[$0.0], $0.1) }
    }
}
