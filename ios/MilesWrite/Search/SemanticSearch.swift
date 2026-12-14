import Foundation
import NaturalLanguage
import SQLite3

/// The search actor owns this bounded cache. No embeddings, queries or FTS rows go to disk.
final class SemanticSearch {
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

    private func vector(_ text: String, model: NLEmbedding, language: NLLanguage) -> [Double]? {
        let key = (language.rawValue + ":" + text) as NSString
        if let hit = vectors.object(forKey: key) { return hit.values }
        guard let raw = model.vector(for: text) else { return nil }
        let length = sqrt(raw.reduce(0.0) { $0 + $1 * $1 })
        guard length.isFinite, length > 0 else { return nil }
        let unit = raw.map { $0 / length }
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
    private func keywordOrder(_ terms: [String], passages: [Entry]) throws -> [Int] {
        guard !terms.isEmpty else { return [] }
        var handle: OpaquePointer?
        guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            return []
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "CREATE VIRTUAL TABLE chunks USING fts5(words)", nil, nil, nil) == SQLITE_OK else { return [] }
        var insert: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO chunks(rowid,words) VALUES(?,?)", -1, &insert, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(insert) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (id, passage) in passages.enumerated() {
            try Task.checkCancellation()
            let words = Self.terms(passage.text).joined(separator: " ")
            sqlite3_reset(insert)
            sqlite3_bind_int64(insert, 1, Int64(id))
            sqlite3_bind_text(insert, 2, words, -1, transient)
            guard sqlite3_step(insert) == SQLITE_DONE else { return [] }
        }
        var search: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT rowid FROM chunks WHERE chunks MATCH ? ORDER BY rank LIMIT 32", -1, &search, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(search) }
        let query = terms.prefix(12).map { "\"" + $0 + "\"" }.joined(separator: " OR ")
        sqlite3_bind_text(search, 1, query, -1, transient)
        var result = [Int]()
        while sqlite3_step(search) == SQLITE_ROW { result.append(Int(sqlite3_column_int64(search, 0))) }
        return result
    }

    func ranked(_ passages: [Entry], query: String) async throws -> [(Entry, Double)] {
        guard !passages.isEmpty else { return [] }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let words = try keywordOrder(Self.terms(query), passages: passages)
        let language = NLLanguageRecognizer.dominantLanguage(for: query) ?? .english
        var scores = [(Int, Double)]()
        if let model = NLEmbedding.sentenceEmbedding(for: language),
           let target = vector(query, model: model, language: language) {
            for (index, passage) in passages.enumerated() {
                if index.isMultiple(of: 8) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
                guard let v = vector(passage.text, model: model, language: language) else { continue }
                let score = zip(v, target).reduce(0.0) { $0 + $1.0 * $1.1 }
                if score >= 0.52 { scores.append((index, score)) }
            }
        }
        let semantic = scores.sorted { $0.1 > $1.1 }.prefix(24).map { $0.0 }
        return Self.fusion(lexical: words, semantic: semantic).prefix(12).map { (passages[$0.0], $0.1) }
    }
}
