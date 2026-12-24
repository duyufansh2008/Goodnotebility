import CryptoKit
import Foundation
import SQLite3

/// Disposable, device-only index. All access is serialized by BoardSearchIndex.
final class SearchStore {
    typealias Entry = BoardSearchIndex.Entry
    static let folder = URL.applicationSupportDirectory.appending(path: "LocalSearch-v2", directoryHint: .isDirectory)
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private enum StorageIssue: LocalizedError {
        case database
        var errorDescription: String? { searchText("无法读取或更新本机索引。请清除缓存后重试。") }
    }

    init(folder: URL = SearchStore.folder) throws {
        var url = folder
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
        var handle: OpaquePointer?
        guard sqlite3_open(url.appending(path: "content.sqlite").path, &handle) == SQLITE_OK,
              let handle else { sqlite3_close(handle); throw StorageIssue.database }
        db = handle
        try run("PRAGMA foreign_keys=ON")
        try run("PRAGMA secure_delete=ON")
        try run("CREATE TABLE IF NOT EXISTS books(k TEXT UNIQUE NOT NULL, revision TEXT, x REAL, y REAL, owner INTEGER PRIMARY KEY)")
        try run("""
            CREATE TABLE IF NOT EXISTS parts(id INTEGER PRIMARY KEY, book TEXT REFERENCES books(k) ON DELETE CASCADE,
                fingerprint TEXT, payload BLOB, UNIQUE(book, fingerprint))
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS grams(gram TEXT, part INTEGER REFERENCES parts(id) ON DELETE CASCADE,
                owner INTEGER, PRIMARY KEY(owner, gram, part)) WITHOUT ROWID
            """)
        try run("CREATE INDEX IF NOT EXISTS cleanup ON grams(part)")
    }

    deinit { sqlite3_close(db) }

    private func statement(_ sql: String, _ args: [String]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw StorageIssue.database }
        for (i, arg) in args.enumerated() {
            if sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, transient) != SQLITE_OK {
                sqlite3_finalize(stmt)
                throw StorageIssue.database
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ args: [String] = [], row: ((OpaquePointer) throws -> Void)? = nil) throws {
        let stmt = try statement(sql, args)
        defer { sqlite3_finalize(stmt) }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try row?(stmt)
            case SQLITE_DONE: return
            default: throw StorageIssue.database
            }
        }
    }

    func payload(_ key: String, fingerprint: String) throws -> [Entry] {
        var entries = [Entry]()
        try run("SELECT payload FROM parts WHERE book=? AND fingerprint=?", [key, fingerprint]) { stmt in
            guard let bytes = sqlite3_column_blob(stmt, 0) else { throw StorageIssue.database }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            entries = try PropertyListDecoder().decode([Entry].self, from: data)
        }
        return entries
    }

    func center(_ key: String, revision: String) throws -> CGPoint? {
        var point: CGPoint?
        try run("SELECT x,y FROM books WHERE k=? AND revision=?", [key, revision]) {
            point = CGPoint(x: sqlite3_column_double($0, 0), y: sqlite3_column_double($0, 1))
        }
        return point
    }

    /// Verified unchanged projection: advance the search location and the
    /// version atomically, without touching any indexed content or grams.
    func advanceProjection(_ key: String, from: String, to: String, center: CGPoint) throws -> Bool {
        try Task.checkCancellation()
        try run("UPDATE books SET revision=?,x=?,y=? WHERE k=? AND revision=?",
                [to, String(Double(center.x)), String(Double(center.y)), key, from])
        return sqlite3_changes(db) == 1
    }

    func fingerprints(_ key: String) throws -> Set<String> {
        var result = Set<String>()
        try run("SELECT fingerprint FROM parts WHERE book=?", [key]) {
            result.insert(String(cString: sqlite3_column_text($0, 0)))
        }
        return result
    }

    func prune(scope: String, keeping keys: Set<String>) throws {
        var removals = [String]()
        var version: Int64 = 0
        // Capture the connection's data_version inside the read snapshot. It changes
        // for commits from another connection, but not for our own bounded deletes.
        try run("SELECT k,(SELECT data_version FROM pragma_data_version) FROM books WHERE k GLOB ?", [scope + ":*"]) {
            let key = String(cString: sqlite3_column_text($0, 0))
            if !keys.contains(key) {
                removals.append(key)
                version = sqlite3_column_int64($0, 1)
            }
        }
        func remove(_ batch: [String]) throws {
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            // The version guard and DELETE use the same write transaction: never
            // remove a replacement inserted under a selected key by another writer.
            try run("DELETE FROM books WHERE k IN (\(placeholders)) AND (SELECT data_version FROM pragma_data_version)=CAST(? AS INTEGER)",
                    batch + [String(version)])
            guard Int(sqlite3_changes(db)) == batch.count else { throw SearchModelError.changed }
        }
        // Keep each journal/lock bounded. The existing foreign-key cascades erase
        // both payloads and grams; no change to journal mode or secure_delete.
        let limit = 8
        for start in stride(from: 0, to: removals.count, by: limit) {
            let batch = Array(removals[start..<min(start + limit, removals.count)])
            let standalone = sqlite3_get_autocommit(db) != 0
            do { try remove(batch) }
            catch let error as StorageIssue {
                // If a batch fails, preserve the old ordered per-key progress and
                // propagate persistent errors. Never interfere with an outer transaction.
                guard standalone, batch.count > 1, sqlite3_get_autocommit(db) != 0 else { throw error }
                for key in batch { try remove([key]) }
            }
        }
    }

    // Only write changed parts. A blank recognition also gets a fingerprint.
    func commit(_ key: String, revision: String, center: CGPoint,
                keep: Set<String>, changes: [String: [Entry]], expectedRevision: String? = nil) throws {
        try run("BEGIN IMMEDIATE")
        do {
            if let expectedRevision, try self.center(key, revision: expectedRevision) == nil {
                throw SearchModelError.changed
            }
            let old = try fingerprints(key)
            guard keep.isSubset(of: old) else { throw CancellationError() }
            try run("""
                INSERT INTO books(k,revision,x,y) VALUES (?,?,?,?) ON CONFLICT(k) DO UPDATE SET
                revision=excluded.revision,x=excluded.x,y=excluded.y
                """, [key, revision, String(Double(center.x)), String(Double(center.y))])
            for id in old.subtracting(keep) {
                try run("DELETE FROM parts WHERE book=? AND fingerprint=?", [key, id])
            }
            var owner: Int64 = 0
            try run("SELECT owner FROM books WHERE k=?", [key]) { owner = sqlite3_column_int64($0, 0) }
            let insert = try statement("INSERT INTO grams(gram, part, owner) VALUES(?,?,?)", [])
            defer { sqlite3_finalize(insert) }
            // Reuse only for this commit, never across connections or notebooks.
            var partInsert: OpaquePointer?
            defer { sqlite3_finalize(partInsert) }
            for (id, entries) in changes {
                try Task.checkCancellation()
                let bytes = try PropertyListEncoder().encode(entries)
                if partInsert == nil {
                    partInsert = try statement("INSERT INTO parts(book,fingerprint,payload) VALUES(?,?,?)", [])
                }
                guard let stmt = partInsert,
                      sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(stmt, 2, id, -1, transient) == SQLITE_OK else { throw StorageIssue.database }
                let code = bytes.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), transient)
                }
                guard code == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw StorageIssue.database }
                let part = sqlite3_last_insert_rowid(db)
                // Reset leaves bindings intact; release the copied payload before indexing its grams.
                guard sqlite3_reset(stmt) == SQLITE_OK,
                      sqlite3_clear_bindings(stmt) == SQLITE_OK else { throw StorageIssue.database }
                var grams = Set<String>()
                for entry in entries {
                    for text in [entry.text] + entry.alternatives {
                        var previous: Character?
                        for c in BoardSearchIndex.fold(text) {
                            grams.insert(String(c))
                            if let previous { grams.insert(String([previous, c])) }
                            previous = c
                        }
                    }
                }
                for gram in grams {
                    guard sqlite3_reset(insert) == SQLITE_OK,
                          sqlite3_bind_text(insert, 1, gram, -1, transient) == SQLITE_OK,
                          sqlite3_bind_int64(insert, 2, part) == SQLITE_OK,
                          sqlite3_bind_int64(insert, 3, owner) == SQLITE_OK,
                          sqlite3_step(insert) == SQLITE_DONE else { throw StorageIssue.database }
                }
            }
            try Task.checkCancellation()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func candidates(_ key: String, query: String, fuzzy: Bool, visit: ([Entry]) throws -> Bool) throws {
        // For one substitution, at least one of two disjoint ends survives.
        let width = fuzzy && query.count == 3 ? 1 : 2
        let left = String(query.prefix(width))
        let right = fuzzy && query.count >= 3 ? String(query.suffix(width)) : left
        let stmt = try statement("""
            SELECT payload FROM parts WHERE id IN
                (SELECT part FROM grams WHERE owner=(SELECT owner FROM books WHERE k=?) AND gram IN (?,?)) ORDER BY id
            """, [key, left, right])
        try visitRows(stmt, visit: visit)
    }

    func spotlightText(_ key: String, handwritingOnly: Bool = false) throws -> String {
        let stmt = try statement("SELECT payload FROM parts WHERE book=? ORDER BY id DESC", [key])
        var text = ""
        try visitRows(stmt) { entries in
            for entry in entries where entry.localRecording != true && entry.recording == nil && entry.graphFormula == nil && entry.boundary == nil {
                try Task.checkCancellation()
                if handwritingOnly && entry.bounds == nil { continue }
                text += String(entry.text.prefix(1024)) + " "
                if text.utf8.count >= 12000 { return false }
            }
            return true
        }
        return text
    }

    private func isPassage(_ row: Entry, recordings: Bool, graphFormulas: Bool) -> Bool {
        row.boundary == nil && (graphFormulas || row.graphFormula == nil) && (recordings || (row.localRecording != true && row.recording == nil))
    }

    private func visitPassages(_ row: Entry, visit: (Entry) -> Bool) throws -> Bool {
        var rest = row.text[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            let next = rest.prefix(180)
            rest = rest.dropFirst(next.count)
            if next.count < 3 { continue }
            let piece = Entry(text: String(next), label: row.label, point: row.point, block: row.block,
                              page: row.page, localRecording: row.localRecording,
                              recording: row.recording, bounds: row.bounds, graphFormula: row.graphFormula,
                              isBlockTitle: row.isBlockTitle)
            if !visit(piece) { return false }
        }
        return true
    }

    /// A deterministic bounded sample from the full notebook, independent of the current search.
    /// This runs once per content revision, not once per keystroke.
    func passages(_ key: String, recordings: Bool, graphFormulas: Bool = false) throws -> [Entry] {
        let stmt = try statement("SELECT payload FROM parts WHERE book=? ORDER BY fingerprint", [key])
        var result = [Entry]()
        var seen = UInt64(0)
        try visitRows(stmt) { rows in
            for row in rows where isPassage(row, recordings: recordings, graphFormulas: graphFormulas) {
                _ = try visitPassages(row) { passage in
                    seen += 1
                    if result.count < 1024 { result.append(passage) }
                    else {
                        // SplitMix64 supplies a stable pseudo-random draw; retain no corpus beyond the cap.
                        var value = seen &* 0x9e3779b97f4a7c15
                        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
                        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
                        let index = Int((value ^ (value >> 31)) % seen)
                        if index < result.count { result[index] = passage }
                    }
                    return true
                }
            }
            return true
        }
        return result
    }

    /// The existing persistent gram index discovers lexical candidates even outside the sample.
    /// Cap each term's contribution and stop before inflating the model/FTS memory budget.
    func relatedCandidates(_ key: String, query: String, recordings: Bool, graphFormulas: Bool = false) throws -> [Entry] {
        let exact = BoardSearchIndex.fold(query)
        let terms = SemanticSearch.LexicalQuery(query).terms.filter { $0 != exact }.prefix(6)
        var result = [Entry]()
        for term in terms {
            var matches = 0
            try candidates(key, query: term, fuzzy: false) { rows in
                for row in rows where isPassage(row, recordings: recordings, graphFormulas: graphFormulas) {
                    if try !visitPassages(row, visit: { passage in
                        let body = BoardSearchIndex.fold(passage.text)
                        if body.contains(term), !body.contains(exact), !result.contains(passage) {
                            result.append(passage)
                            matches += 1
                        }
                        return matches < 16
                    }) { return false }
                }
                return true
            }
        }
        return result
    }

    private func visitRows(_ stmt: OpaquePointer, visit: ([Entry]) throws -> Bool) throws {
        defer { sqlite3_finalize(stmt) }
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW, let ptr = sqlite3_column_blob(stmt, 0) else { throw StorageIssue.database }
            let bytes = Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0)))
            if try !visit(PropertyListDecoder().decode([Entry].self, from: bytes)) { return }
        }
    }
}
