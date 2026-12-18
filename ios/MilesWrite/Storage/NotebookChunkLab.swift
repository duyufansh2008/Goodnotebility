import CryptoKit
import Foundation
import PencilKit
import SQLite3
import SwiftUI

// Development opt-in, deliberately not an autosave backend. Derived SQLite data is
// never an input to production restore, sharing, sync, indexing or backup.
actor NotebookChunkLab {
    static let shared = NotebookChunkLab()
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-MWNotebookChunkLab")
    #else
    static let enabled = false
    #endif
    #if DEBUG
    static let shadowEnabled = ProcessInfo.processInfo.arguments.contains("-MWNotebookRevisionShadow")
    #endif
    enum Failure: Error { case unsupported, changed, invalid, database }
    struct Revision: Equatable, Sendable {
        let number: Int64
        let manifest: String
        fileprivate let source: String
    }
    struct Summary: Sendable {
        let written: Int
        let reused: Int
        let inkChunks: Int
        let revision: Revision
        let retained: Int
    }
    fileprivate static let historyLimit = 3
    private static let maxSource = 24 * 1024 * 1024
    fileprivate static let maxBlob = 32 * 1024 * 1024
    private static let maxLogical = 48 * 1024 * 1024
    private static let strideCount = 64
    // The manifest uses ordered references; IDs alone never imply drawing order.
    private struct Object: Codable {
        let body: String
        let data: String?
        let thumbnail: String?
        let paper: String?
    }
    private struct Head: Codable {
        let version: Int
        let notebook: UUID
        let scope: String
        let meta: String
        let ink: [String]
        let count: Int
        let objects: [Object]
    }
    fileprivate static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }

    // Read only bounded, independently decodable canonical snapshots. In particular,
    // never open a sibling asset/audio file just because serialized bytes named it.
    private static func source(_ store: BoardStore) throws -> (Board, BoardStore.JournalFiles, String) {
        let version = try store.journalFiles()
        guard let base = version.base, base.size > 0, base.size <= UInt64(maxSource) else { throw Failure.unsupported }
        if let suffix = version.suffix {
            guard suffix.size <= UInt64(maxSource) - base.size else { throw Failure.unsupported }
        }
        func bytes(_ url: URL, size: UInt64) throws -> Data {
            let props = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard props.isRegularFile == true, props.isSymbolicLink == false,
                  let count = props.fileSize, count >= 0, UInt64(count) == size else { throw Failure.changed }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count == count else { throw Failure.changed }
            return data
        }
        let data = try bytes(store.url, size: base.size)
        var result = try BoardStore.readBackup(data)
        // Hash two bounded, delimited byte streams, never filenames or mtimes.
        var identity = "MWSource/1:" + digest(data)
        // Mirror BoardStore.replay: a valid, stale UUID is not this checkpoint's ink.
        if let id = result.baseline, let file = version.suffix {
            let raw = try bytes(store.url.appendingPathExtension("ink"), size: file.size)
            let header = Data(id.uuidString.utf8)
            guard raw.count >= header.count,
                  UUID(uuidString: String(decoding: raw.prefix(header.count), as: UTF8.self)) != nil else { throw Failure.invalid }
            if raw.starts(with: header) {
                identity += ":" + digest(raw)
                let tail = try BoardStore.readBackup(Data(raw.dropFirst(header.count)))
                guard tail.blocks.isEmpty, tail.pages == nil, tail.drawing.strokes.count <= 128 else { throw Failure.invalid }
                result.drawing.strokes.append(contentsOf: tail.drawing.strokes)
                result.zoom = tail.zoom
                result.center = tail.center
            }
        }
        guard try store.journalFiles() == version else { throw Failure.changed }
        result.baseline = nil
        return (result, version, digest(Data(identity.utf8)))
    }

    private static func namespace(book: Notebook, scope: String) throws -> String {
        // Only a real library-owned notebook gets a namespace. Never take a
        // destination path from a document, a block ID or an imported manifest.
        guard scope.isEmpty || (scope.count == 64 && scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })),
              (scope.isEmpty ? book.directory.deletingLastPathComponent().lastPathComponent != "Workspaces" :
                book.directory.lastPathComponent == scope && book.directory.deletingLastPathComponent().lastPathComponent == "Workspaces"),
              (book.filename == "Notebook.mwpk" || book.filename == book.id.uuidString + ".mwpk"), !book.archived else { throw Failure.unsupported }
        return digest(Data(("MWRevisionShadow/2/" + scope + "/" + book.id.uuidString).utf8))
    }

    private static func folder(_ namespace: String, root: URL, create: Bool) throws -> URL {
        let fm = FileManager.default
        let parent = root.appendingPathComponent("MWRevisionShadow-v2", isDirectory: true)
        let folder = parent.appendingPathComponent(namespace, isDirectory: true)
        func directory(_ url: URL) throws {
            var target = url
            let props = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard props.isDirectory == true, props.isSymbolicLink == false else { throw Failure.invalid }
            if create {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try target.setResourceValues(values)
            }
        }
        if create {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
        try directory(parent)
        if create && !fm.fileExists(atPath: folder.path) {
            // Bounded, disposable cache. Never reclaim another notebook's history to admit a new one.
            var listed = true
            guard let entries = fm.enumerator(at: parent, includingPropertiesForKeys: nil,
                                               options: .skipsSubdirectoryDescendants, errorHandler: { _, _ in listed = false; return false })
            else { throw Failure.database }
            var count = 0
            while entries.nextObject() != nil {
                count += 1
                if count >= 4 { throw Failure.unsupported }
            }
            guard listed else { throw Failure.database }
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
        }
        try directory(folder)
        return folder
    }

    func capture(book: Notebook, scope: String, root: URL = .cachesDirectory) throws -> Summary {
        let namespace = try Self.namespace(book: book, scope: scope)
        try Task.checkCancellation()
        let store = book.store
        let (input, stamp, sourceID) = try Self.source(store)
        let strokes = input.drawing.strokes
        guard strokes.count <= 32_768, input.blocks.count <= 2_048 else { throw Failure.unsupported }
        let db = try ChunkDatabase(folder: Self.folder(namespace, root: root, create: true))
        try db.exec("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? db.exec("ROLLBACK") } }
        let prior = try db.revisions()
        if let latest = prior.first, latest.source == sourceID {
            // Byte-identical checkpoint and journal. Verify persisted data before
            // reporting a hit; neither opaque PencilKit bytes nor history are rewritten.
            let head = try Self.readHead(db.bytes(latest.manifest, budget: 2 * 1024 * 1024), bookID: book.id, scope: namespace)
            guard try Self.equal(Self.reconstruct(db, root: latest.manifest, bookID: book.id, scope: namespace), input)
            else { throw Failure.invalid }
            let reused = 2 + head.ink.count + head.objects.reduce(0) { total, obj in
                total + 1 + [obj.data, obj.thumbnail, obj.paper].compactMap { $0 }.count
            }
            try Task.checkCancellation()
            guard try store.journalFiles() == stamp else { throw Failure.changed }
            try db.exec("COMMIT")
            committed = true
            return Summary(written: 0, reused: reused, inkChunks: head.ink.count, revision: latest, retained: prior.count)
        }
        var writes = 0, hits = 0, logical = 0
        func blob(_ data: Data) throws -> String {
            try Task.checkCancellation()
            guard data.count <= Self.maxBlob, data.count <= Self.maxLogical - logical else { throw Failure.unsupported }
            logical += data.count
            let hash = Self.digest(data)
            if try db.put(hash, data) { writes += 1 } else { hits += 1 }
            return hash
        }

        // A portable metadata-only board preserves paper/page order, tools,
        // page geometry, scene origin/zoom and the app's own group identifiers.
        var metadata = input
        metadata.drawing = PKDrawing()
        metadata.blocks = []
        let meta = try blob(BoardStore.encode(metadata))
        // PKDrawing archives are opaque; don't assume serializing an unchanged
        // drawing creates identical bytes. Compare the actual old stroke chunk
        // at the same ordinal, then retain its already verified blob unchanged.
        let previous: Head?
        if let old = prior.first?.manifest {
            previous = try Self.readHead(db.bytes(old, budget: 2 * 1024 * 1024), bookID: book.id, scope: namespace)
        } else { previous = nil }
        var priorBudget = Self.maxLogical
        var ink: [String] = []
        for i in stride(from: 0, to: strokes.count, by: Self.strideCount) {
            try autoreleasepool {
                let slice = Array(strokes[i..<min(i + Self.strideCount, strokes.count)])
                if let previous, ink.count < previous.ink.count {
                    let bytes = try db.bytes(previous.ink[ink.count], budget: priorBudget)
                    priorBudget -= bytes.count
                    let old = try BoardStore.readBackup(bytes)
                    if old.blocks.isEmpty, old.drawing.strokes.count == slice.count,
                       BoardStore.hasPrefix(slice, old.drawing) {
                        // Already SHA-verified on read, and equal against native
                        // ink. Carry the immutable key forward without another
                        // hash, INSERT or existence lookup for this chunk.
                        guard bytes.count <= Self.maxLogical - logical else { throw Failure.unsupported }
                        logical += bytes.count
                        hits += 1
                        ink.append(previous.ink[ink.count])
                        return
                    }
                }
                // Keep the app's solid-index side table with each PencilKit blob.
                let capsule = Board(drawing: PKDrawing(strokes: slice))
                ink.append(try blob(BoardStore.encode(capsule)))
            }
        }
        var objects: [Object] = []
        for var block in input.blocks {
            try autoreleasepool {
                let attachment = try block.data.map(blob)
                let thumbnail = try block.thumbnail.map(blob)
                let paper = try block.milesPaper.map(blob)
                block.data = nil; block.thumbnail = nil; block.milesPaper = nil
                objects.append(Object(body: try blob(Self.encoded(block)), data: attachment, thumbnail: thumbnail, paper: paper))
            }
        }
        let head = Head(version: 1, notebook: book.id, scope: namespace, meta: meta,
                        ink: ink, count: strokes.count, objects: objects)
        let rootHash = try blob(Self.encoded(head))
        let revision = try db.append(root: rootHash, source: sourceID)

        // Read the staged root through the same code used after reopening. Both
        // per-blob authentication and equivalence to the durable source precede COMMIT.
        let candidate = try Self.reconstruct(db, root: rootHash, bookID: book.id, scope: namespace)
        guard try Self.equal(candidate, input) else { throw Failure.invalid }
        let portable = try BoardStore.readBackup(BoardStore.encode(candidate))
        guard try Self.equal(portable, input) else { throw Failure.invalid }
        try Task.checkCancellation()
        guard try store.journalFiles() == stamp else { throw Failure.changed }
        // Changes, pruning and GC have the SAME commit boundary. Mark the references
        // in every retained authenticated manifest (not just those touched by this write).
        // SQLite rolls the entire transaction back if any later check / write fails.
        try db.pruneRevisions()
        let retained = try db.revisions()
        for item in retained {
            let manifest = try Self.readHead(db.bytes(item.manifest, budget: 2 * 1024 * 1024), bookID: book.id, scope: namespace)
            var keys = Set([item.manifest, manifest.meta])
            keys.formUnion(manifest.ink)
            for obj in manifest.objects {
                keys.insert(obj.body)
                keys.formUnion([obj.data, obj.thumbnail, obj.paper].compactMap { $0 })
            }
            try db.mark(keys)
        }
        try db.collect()
        try Task.checkCancellation()
        guard try store.journalFiles() == stamp else { throw Failure.changed }
        try db.exec("COMMIT")
        committed = true
        return Summary(written: writes, reused: hits, inkChunks: ink.count, revision: revision, retained: retained.count)
    }

    // Inspection/export only. Open an existing database read-only; missing, evicted,
    // wrong-owner or corrupt revisions never fall back to unrelated or newer content.
    func portableRevision(_ revision: Revision, book: Notebook, scope: String, root: URL = .cachesDirectory) throws -> Data {
        let namespace = try Self.namespace(book: book, scope: scope)
        let db = try ChunkDatabase(folder: Self.folder(namespace, root: root, create: false), access: .readOnly)
        try db.exec("BEGIN")
        defer { try? db.exec("ROLLBACK") }
        guard try db.revisions().contains(revision) else { throw Failure.invalid }
        let board = try Self.reconstruct(db, root: revision.manifest, bookID: book.id, scope: namespace)
        let data = try BoardStore.encode(board)
        guard try Self.equal(BoardStore.readBackup(data), board) else { throw Failure.invalid }
        return data
    }

    func revisions(book: Notebook, scope: String, root: URL = .cachesDirectory) throws -> [Revision] {
        let id = try Self.namespace(book: book, scope: scope)
        return try ChunkDatabase(folder: Self.folder(id, root: root, create: false), access: .readOnly).revisions()
    }

    private static func readHead(_ data: Data, bookID: UUID, scope: String) throws -> Head {
        guard data.count <= 2 * 1024 * 1024 else { throw Failure.invalid }
        let head = try PropertyListDecoder().decode(Head.self, from: data)
        guard head.version == 1, head.notebook == bookID, head.scope == scope,
              (0...32_768).contains(head.count), head.ink.count == (head.count + strideCount - 1) / strideCount,
              head.objects.count <= 2_048 else { throw Failure.invalid }
        return head
    }

    private static func reconstruct(_ db: ChunkDatabase, root: String, bookID: UUID, scope: String) throws -> Board {
        var remaining = maxLogical
        func get(_ key: String) throws -> Data {
            try Task.checkCancellation()
            let data = try db.bytes(key, budget: remaining)
            remaining -= data.count
            return data
        }
        let head = try readHead(get(root), bookID: bookID, scope: scope)
        var result = try BoardStore.readBackup(get(head.meta))
        guard result.blocks.isEmpty, result.drawing.strokes.isEmpty else { throw Failure.invalid }
        var strokes: [PKStroke] = []
        strokes.reserveCapacity(head.count)
        for key in head.ink {
            try autoreleasepool {
                let chunk = try BoardStore.readBackup(get(key))
                let next = chunk.drawing.strokes
                guard chunk.blocks.isEmpty, next.count == min(strideCount, head.count - strokes.count) else { throw Failure.invalid }
                strokes.append(contentsOf: next)
            }
        }
        result.drawing = PKDrawing(strokes: strokes)
        for ref in head.objects {
            var block = try PropertyListDecoder().decode(BoardBlock.self, from: get(ref.body))
            guard block.data == nil, block.thumbnail == nil, block.milesPaper == nil else { throw Failure.invalid }
            block.data = try ref.data.map(get)
            block.thumbnail = try ref.thumbnail.map(get)
            block.milesPaper = try ref.paper.map(get)
            guard block.valid else { throw Failure.invalid }
            result.blocks.append(block)
        }
        return result
    }

    private static func equal(_ a: Board, _ b: Board) throws -> Bool {
        let settings = JSONEncoder()
        settings.outputFormatting = .sortedKeys
        guard a.zoom == b.zoom, a.center == b.center, a.paper == b.paper, a.pages == b.pages,
              a.blocks == b.blocks, a.inkGroups == b.inkGroups,
              try settings.encode(a.tools) == settings.encode(b.tools),
              a.drawing.strokes.count == b.drawing.strokes.count else { return false }
        return BoardStore.hasPrefix(a.drawing.strokes, b.drawing)
    }
}

// The actor serializes capture and inspection; independent read-only opens are short lived.
// Preserve FULL rollback journaling: no live concurrent readers or sync of SQLite sidecars.
private final class ChunkDatabase {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var failed: NotebookChunkLab.Failure { .database }
    enum Access { case readOnly, recoverExisting, writable }
    init(folder: URL, access: Access = .writable) throws {
        let file = folder.appendingPathComponent("chunks.sqlite")
        let mode: Int32
        switch access {
        case .readOnly: mode = SQLITE_OPEN_READONLY
        case .recoverExisting: mode = SQLITE_OPEN_READWRITE // VFS may roll back a hot journal; never create a database.
        case .writable: mode = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        }
        let flags = mode | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw NotebookChunkLab.Failure.database
        }
        do {
            _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(NotebookChunkLab.maxBlob + 4096))
            if access != .writable { try exec("PRAGMA query_only=ON"); return }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            try exec("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA page_size=4096; PRAGMA max_page_count=24576; PRAGMA temp_store=MEMORY;")
            try exec("CREATE TABLE IF NOT EXISTS chunk(key TEXT PRIMARY KEY, payload BLOB NOT NULL) WITHOUT ROWID; CREATE TABLE IF NOT EXISTS revision(serial INTEGER PRIMARY KEY, manifest TEXT NOT NULL, source TEXT NOT NULL); CREATE TEMP TABLE live(key TEXT PRIMARY KEY) WITHOUT ROWID;")
        } catch {
            sqlite3_close(db); db = nil; throw error
        }
    }
    deinit { if let db { sqlite3_close(db) } }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failed }
    }
    private func statement<T>(_ sql: String, _ action: (OpaquePointer) throws -> T) throws -> T {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw failed }
        defer { sqlite3_finalize(s) }
        return try action(s)
    }
    private func bind(_ key: String, to s: OpaquePointer, at index: Int32 = 1) throws {
        guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              sqlite3_bind_text(s, index, key, -1, transient) == SQLITE_OK else { throw failed }
    }
    func put(_ key: String, _ bytes: Data) throws -> Bool {
        let exists = try statement("SELECT length(payload) FROM chunk WHERE key=?") { s in
            try bind(key, to: s)
            switch sqlite3_step(s) {
            case SQLITE_DONE: return false
            case SQLITE_ROW: guard sqlite3_column_int64(s, 0) == Int64(bytes.count) else { throw failed }; return true
            default: throw failed
            }
        }
        if exists { return false } // The reconstruction verifies the existing bytes before commit.
        try statement("INSERT INTO chunk VALUES(?,?)") { s in
            try bind(key, to: s)
            let rc: Int32
            if bytes.isEmpty { rc = sqlite3_bind_zeroblob(s, 2, 0) }
            else { rc = bytes.withUnsafeBytes { p in sqlite3_bind_blob(s, 2, p.baseAddress, Int32(p.count), transient) } }
            guard rc == SQLITE_OK, sqlite3_step(s) == SQLITE_DONE else { throw failed }
        }
        return true
    }
    func append(root: String, source: String) throws -> NotebookChunkLab.Revision {
        try statement("INSERT INTO revision(manifest,source) VALUES(?,?)") { s in
            try bind(root, to: s); try bind(source, to: s, at: 2)
            guard sqlite3_step(s) == SQLITE_DONE else { throw failed }
        }
        return .init(number: sqlite3_last_insert_rowid(db), manifest: root, source: source)
    }
    #if DEBUG
    func anchored(to source: String) throws -> Bool {
        // A restored root may have the same contents but must not replace the independent canonical anchor.
        try statement("SELECT 1 FROM revision WHERE serial=1 AND source=?") { s in
            try bind(source, to: s)
            switch sqlite3_step(s) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw failed
            }
        }
    }
    #endif
    func contains(_ revision: NotebookChunkLab.Revision) throws -> Bool {
        try statement("SELECT 1 FROM revision WHERE serial=? AND manifest=? AND source=?") { s in
            guard sqlite3_bind_int64(s, 1, revision.number) == SQLITE_OK else { throw failed }
            try bind(revision.manifest, to: s, at: 2); try bind(revision.source, to: s, at: 3)
            switch sqlite3_step(s) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw failed
            }
        }
    }
    func revisions(onlyLatest: Bool = false) throws -> [NotebookChunkLab.Revision] {
        let query = onlyLatest ? "SELECT serial,manifest,source FROM revision ORDER BY serial DESC LIMIT 1"
                               : "SELECT serial,manifest,source FROM revision ORDER BY serial DESC LIMIT 4"
        return try statement(query) { s in
            func hash(_ index: Int32) throws -> String {
                guard sqlite3_column_bytes(s, index) == 64, let ptr = sqlite3_column_text(s, index)
                else { throw failed }
                let value = String(decoding: UnsafeBufferPointer(start: ptr, count: 64), as: UTF8.self)
                guard value.utf8.count == 64, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { throw failed }
                return value
            }
            var list: [NotebookChunkLab.Revision] = []
            while true {
                let status = sqlite3_step(s)
                if status == SQLITE_DONE { return list }
                guard status == SQLITE_ROW, list.count < NotebookChunkLab.historyLimit else { throw failed }
                let serial = sqlite3_column_int64(s, 0)
                guard serial > 0 else { throw failed }
                list.append(try .init(number: serial, manifest: hash(1), source: hash(2)))
            }
        }
    }
    func pruneRevisions() throws {
        try exec("DELETE FROM revision WHERE serial NOT IN (SELECT serial FROM revision ORDER BY serial DESC LIMIT \(NotebookChunkLab.historyLimit))")
    }
    func mark(_ keys: Set<String>) throws {
        try statement("INSERT OR IGNORE INTO live VALUES(?)") { s in
            for key in keys {
                try Task.checkCancellation()
                try bind(key, to: s)
                guard sqlite3_step(s) == SQLITE_DONE, sqlite3_reset(s) == SQLITE_OK else { throw failed }
            }
        }
    }
    func collect() throws {
        try statement("SELECT 1 FROM live LEFT JOIN chunk USING(key) WHERE chunk.key IS NULL LIMIT 1") { s in
            guard sqlite3_step(s) == SQLITE_DONE else { throw failed }
        }
        try exec("DELETE FROM chunk WHERE key NOT IN (SELECT key FROM live)")
    }
    func bytes(_ key: String, budget: Int) throws -> Data {
        try statement("SELECT payload FROM chunk WHERE key=?") { s in
            try bind(key, to: s)
            guard sqlite3_step(s) == SQLITE_ROW else { throw failed }
            let n = Int(sqlite3_column_bytes(s, 0))
            guard n >= 0, n <= NotebookChunkLab.maxBlob, n <= budget else { throw failed }
            let value: Data
            if n == 0 { value = Data() }
            else if let p = sqlite3_column_blob(s, 0) { value = Data(bytes: p, count: n) }
            else { throw failed }
            guard NotebookChunkLab.digest(value) == key else { throw failed }
            return value
        }
    }
}

#if DEBUG
// A staging adapter, not an autosave backend. The only caller today is XCTest.
// Its namespace cannot collide with the disposable #101 cache or a notebook file.
// The caller supplies a complete portable input, NEVER a partly resident editor Board.
actor PagedRevisionStage {
    struct Receipt: Equatable, Sendable {
        fileprivate let owner: String
        fileprivate let version: NotebookChunkLab.Revision

        /// A newer number alone does not authorize transferring across scopes.
        func isLaterInSameStage(than previous: Receipt) -> Bool {
            owner == previous.owner && version.number > previous.version.number
        }
    }
    struct Result: Sendable { let receipt: Receipt; let newPageBlobs: Int }
    private struct Page: Codable {
        let id: UUID
        let ink: [Int]
        let objects: [Int]
        let content: String?
    }
    private struct Manifest: Codable {
        let format: Int
        let owner: String
        let metadata: String
        let ink: Int
        let objects: Int
        let pages: [Page]
        let retainedOriginal: String? // Format 2 only: exact portable bytes, never editable from pages.
    }
    private static let maxBytes = 24 * 1024 * 1024
    private static let maxManifest = 2 * 1024 * 1024
    private let owner: String
    private let directory: URL
    private let receiptOwner: String
    init(scratch: URL, book: UUID, workspace: String) throws {
        // No raw user paths, archive-provided IDs as paths, or real library locations.
        // A discarded stage is recoverable from its untouched canonical notebook.
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let root = scratch.resolvingSymlinksInPath().standardizedFileURL
        guard try scratch.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              root.deletingLastPathComponent().path == tmp.path,
              UUID(uuidString: root.lastPathComponent) != nil,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              workspace.utf8.count <= 64 else { throw NotebookChunkLab.Failure.unsupported }
        let namespace = NotebookChunkLab.digest(Data(("MWPagedStage/1/" + book.uuidString + "/" + workspace).utf8))
        let location = root.appendingPathComponent(namespace, isDirectory: true)
        owner = namespace
        directory = location
        // A disposable copy in another scratch root can have the same book,
        // initial bytes, and revision number. It is not the bound stage.
        receiptOwner = NotebookChunkLab.digest(Data(("MWPagedStageReceipt/1/" + location.path).utf8))
    }
    private func open(_ access: ChunkDatabase.Access = .writable) throws -> ChunkDatabase {
        // Recheck the scratch parent on every access, including a reopen after suspension.
        let parent = directory.deletingLastPathComponent()
        let parentInfo = try parent.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard parentInfo.isDirectory == true, parentInfo.isSymbolicLink == false,
              parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.standardizedFileURL.path
        else { throw NotebookChunkLab.Failure.invalid }
        if access == .writable {
            let fm = FileManager.default
            if !fm.fileExists(atPath: directory.path) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                                       attributes: [.protectionKey: FileProtectionType.complete])
            }
        }
        let info = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else { throw NotebookChunkLab.Failure.invalid }
        return try ChunkDatabase(folder: directory, access: access)
    }
    private func transaction<T>(_ db: ChunkDatabase, snapshot: Bool = false, _ body: () throws -> T) throws -> T {
        if snapshot { try db.exec("BEGIN DEFERRED") } else { try db.exec("BEGIN IMMEDIATE") }
        do {
            let result = try body()
            try Task.checkCancellation()
            try db.exec("COMMIT")
            return result
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
    }
    private func match(_ expected: Receipt?, _ db: ChunkDatabase) throws {
        let actual = try db.revisions(onlyLatest: true).first
        guard expected?.owner == (actual == nil ? nil : receiptOwner),
              expected?.version == actual else { throw NotebookChunkLab.Failure.changed }
        // No automatic GC: no retained undo token may silently lose its blobs.
        guard (actual?.number ?? 0) < 1_024 else { throw NotebookChunkLab.Failure.unsupported }
    }
    private func pinned(_ value: Receipt, _ db: ChunkDatabase) throws {
        guard value.owner == receiptOwner, try db.contains(value.version) else { throw NotebookChunkLab.Failure.changed }
    }
    private func blob(_ bytes: Data, _ db: ChunkDatabase) throws -> (key: String, isNew: Bool) {
        let key = NotebookChunkLab.digest(bytes)
        let inserted = try db.put(key, bytes)
        return (key, inserted)
    }
    private func manifest(_ revision: NotebookChunkLab.Revision, _ db: ChunkDatabase) throws -> Manifest {
        let bytes = try db.bytes(revision.manifest, budget: Self.maxManifest)
        let head = try PropertyListDecoder().decode(Manifest.self, from: bytes)
        guard (head.format == 1 && head.retainedOriginal == nil) ||
              (head.format == 2 && head.retainedOriginal == revision.source),
              head.owner == owner, (1...1024).contains(head.pages.count),
              Set(head.pages.map(\.id)).count == head.pages.count, (0...32_768).contains(head.ink),
              (0...2_048).contains(head.objects) else { throw NotebookChunkLab.Failure.invalid }
        return head
    }
    // Each payload omits the global ranks. Inserting a stroke on page A can
    // change B's rank table but is not a reason to write B's immutable payload.
    func stage(complete bytes: Data, over expected: Receipt?) throws -> Result {
        guard let plan = try BoardStore.inspectPortablePageOwnership(bytes) else { throw NotebookChunkLab.Failure.unsupported }
        return try persist(complete: bytes, plan: plan, over: expected, retainingOriginal: false)
    }

    /// Isolated compatibility handoff, not a new writable source. Derive a
    /// verifiable view of the pages, but return the exact retained archive to the
    /// complete editor. The same stage cannot later promote this into a writer.
    func retainReadOnlyArchive(complete bytes: Data) throws -> Result {
        let layout = try BoardStore.portablePageLayout(bytes).get()
        return try persist(complete: bytes, plan: layout.plan, over: nil, retainingOriginal: true)
    }

    private func persist(complete bytes: Data, plan: PagedOwnership, over expected: Receipt?,
                         retainingOriginal: Bool) throws -> Result {
        let input = try BoardStore.readBackup(bytes)
        let db = try open()
        return try transaction(db) {
            try match(expected, db)
            if let expected, try manifest(expected.version, db).format != 1 {
                throw NotebookChunkLab.Failure.unsupported
            }
            var metadata = input
            metadata.drawing = PKDrawing(); metadata.blocks = []
            // Groups belong to the root; a standalone metadata-only Board
            // cannot carry groups referencing absent strokes through decode().
            metadata.inkGroups = [:]
            let meta = try blob(BoardStore.encode(metadata), db).key
            let strokes = input.drawing.strokes
            var pages = [Page](), writes = 0
            for sheet in plan.sheets {
                try Task.checkCancellation()
                let key: String? = try autoreleasepool {
                    guard !sheet.ink.isEmpty || !sheet.blocks.isEmpty else { return nil }
                    let local = Board(drawing: PKDrawing(strokes: sheet.ink.map { strokes[$0] }),
                                      blocks: sheet.blocks.map { input.blocks[$0] })
                    let payload = try BoardStore.encode(local)
                    guard payload.count <= Self.maxBytes else { throw NotebookChunkLab.Failure.unsupported }
                    let stored = try blob(payload, db)
                    if stored.isNew { writes += 1 }
                    return stored.key
                }
                pages.append(Page(id: sheet.id, ink: sheet.ink, objects: sheet.blocks, content: key))
            }
            // Preserve groups in a separate lossless envelope, not in a partial drawing.
            let envelope = RootMetadata(board: meta, groups: input.inkGroups)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let original = retainingOriginal ? try blob(bytes, db).key : nil
            let root = Manifest(format: retainingOriginal ? 2 : 1, owner: owner,
                                metadata: try blob(encoder.encode(envelope), db).key,
                                ink: strokes.count, objects: input.blocks.count, pages: pages,
                                retainedOriginal: original)
            let encoded = try encoder.encode(root)
            guard encoded.count <= Self.maxManifest else { throw NotebookChunkLab.Failure.unsupported }
            let key = try blob(encoded, db).key
            let row = try db.append(root: key, source: NotebookChunkLab.digest(bytes))
            // Use the cold reader, never compare just IDs or just ink counts.
            let unpacked = try reconstruct(row, db)
            if retainingOriginal {
                guard unpacked == bytes else { throw NotebookChunkLab.Failure.invalid }
            } else {
                guard try Self.sameArchive(unpacked, bytes) else { throw NotebookChunkLab.Failure.invalid }
            }
            return Result(receipt: Receipt(owner: receiptOwner, version: row), newPageBlobs: writes)
        }
    }
    struct InkAppend: Sendable {
        let sheet: UUID
        let stroke: PKStroke
    }
    // A narrow writable transaction for already-admitted stages. Coordinates
    // are in paper/world space. This API cannot move, erase, replace or omit
    // a cold stroke. A native eraser or lasso must NOT be represented as append.
    func appendInk(_ edits: [InkAppend], over expected: Receipt) throws -> Result {
        guard (1...128).contains(edits.count) else { throw NotebookChunkLab.Failure.unsupported }
        let db = try open()
        return try transaction(db) {
            try match(expected, db)
            let old = try manifest(expected.version, db)
            guard old.format == 1, edits.count <= 32_768 - old.ink else { throw NotebookChunkLab.Failure.unsupported }
            let envelope = try PropertyListDecoder().decode(RootMetadata.self, from: db.bytes(old.metadata, budget: Self.maxManifest))
            let metadata = try BoardStore.readBackup(db.bytes(envelope.board, budget: Self.maxBytes))
            guard let geometry = metadata.pages, geometry.sheets.map(\.id) == old.pages.map(\.id) else {
                throw NotebookChunkLab.Failure.invalid
            }
            let positions = Dictionary(uniqueKeysWithValues: old.pages.enumerated().map { ($1.id, $0) })
            var byPage = [Int: [(rank: Int, stroke: PKStroke)]]()
            var points = 0
            for (offset, edit) in edits.enumerated() {
                try Task.checkCancellation()
                let bounds = edit.stroke.renderBounds
                guard let index = positions[edit.sheet], !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite,
                      geometry.frame(index).contains(bounds), envelope.groups[edit.stroke.groupKey] == nil,
                      !edit.stroke.path.isEmpty, edit.stroke.path.count <= 8192 - points else {
                    throw NotebookChunkLab.Failure.unsupported
                }
                points += edit.stroke.path.count
                byPage[index, default: []].append((old.ink + offset, edit.stroke))
            }
            var updated = old.pages, writes = 0, remaining = Self.maxBytes
            for (index, changes) in byPage {
                let page = old.pages[index]
                var local = Board()
                if let key = page.content {
                    let bytes = try db.bytes(key, budget: remaining)
                    remaining -= bytes.count
                    local = try BoardStore.readBackup(bytes)
                }
                let original = local.drawing
                guard local.pages == nil, original.strokes.count == page.ink.count, local.blocks.count == page.objects.count else {
                    throw NotebookChunkLab.Failure.invalid
                }
                local.drawing.strokes.append(contentsOf: changes.map { $0.stroke })
                let bytes = try BoardStore.encode(local)
                guard bytes.count <= Self.maxBytes else { throw NotebookChunkLab.Failure.unsupported }
                let stored = try blob(bytes, db)
                let back = try BoardStore.readBackup(db.bytes(stored.key, budget: Self.maxBytes))
                guard back.blocks == local.blocks, back.drawing.strokes.count == local.drawing.strokes.count,
                      BoardStore.hasPrefix(back.drawing.strokes, local.drawing) else { throw NotebookChunkLab.Failure.invalid }
                // Also compare the opaque native encoding of the complete old
                // page prefix; a count/geometry match alone is insufficient.
                let prefix = PKDrawing(strokes: Array(back.drawing.strokes.prefix(original.strokes.count)))
                guard prefix.dataRepresentation() == original.dataRepresentation() else { throw NotebookChunkLab.Failure.unsupported }
                if stored.isNew { writes += 1 }
                updated[index] = Page(id: page.id, ink: page.ink + changes.map { $0.rank }, objects: page.objects, content: stored.key)
            }
            let root = Manifest(format: 1, owner: owner, metadata: old.metadata,
                                ink: old.ink + edits.count, objects: old.objects, pages: updated, retainedOriginal: nil)
            let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
            let bytes = try encoder.encode(root)
            guard bytes.count <= Self.maxManifest else { throw NotebookChunkLab.Failure.unsupported }
            let hash = try blob(bytes, db).key
            let source = NotebookChunkLab.digest(Data(("append/1/" + expected.version.manifest + "/" + hash).utf8))
            let row = try db.append(root: hash, source: source)
            // No cold page is rewritten. For this first implementation, the
            // verification pass DOES read cold pages: never acknowledge a delta
            // that would exceed the complete export budget or fail to decode.
            let roundTrip = try BoardStore.readBackup(reconstruct(row, db))
            guard roundTrip.drawing.strokes.count == root.ink, roundTrip.blocks.count == root.objects,
                  roundTrip.pages == metadata.pages, roundTrip.inkGroups == envelope.groups,
                  BoardStore.hasPrefix(Array(roundTrip.drawing.strokes.suffix(edits.count)),
                                       PKDrawing(strokes: edits.map { $0.stroke })) else { throw NotebookChunkLab.Failure.invalid }
            return Result(receipt: Receipt(owner: receiptOwner, version: row), newPageBlobs: writes)
        }
    }
    private struct RootMetadata: Codable { let board: String; let groups: [String: String] }
    private static func sameArchive(_ lhs: Data, _ rhs: Data, includingNativeBytes: Bool = true) throws -> Bool {
        guard var a = try PropertyListSerialization.propertyList(from: lhs, format: nil) as? [String: Any],
              var b = try PropertyListSerialization.propertyList(from: rhs, format: nil) as? [String: Any] else { return false }
        if !includingNativeBytes {
            // Safe only for read-only use: the returned archive is the other,
            // exact authenticated original; no native bytes are rewritten.
            a.removeValue(forKey: "strokes")
            b.removeValue(forKey: "strokes")
        }
        return NSDictionary(dictionary: a).isEqual(NSDictionary(dictionary: b)) // includes original solid indices
    }
    private struct WholeRead {
        let bytes: Data
        let active: ResidentSheet?
    }
    private func reconstruct(_ revision: NotebookChunkLab.Revision, _ db: ChunkDatabase) throws -> Data {
        try reconstruct(revision, db, capturing: nil).bytes
    }
    private func reconstruct(_ revision: NotebookChunkLab.Revision, _ db: ChunkDatabase, capturing activeID: UUID?)
        throws -> WholeRead {
        let head = try manifest(revision, db)
        var budget = 48 * 1024 * 1024
        func get(_ key: String) throws -> Data {
            let bytes = try db.bytes(key, budget: budget)
            budget -= bytes.count
            return bytes
        }
        let envelope = try PropertyListDecoder().decode(RootMetadata.self, from: get(head.metadata))
        var board = try BoardStore.readBackup(get(envelope.board))
        guard board.pages?.sheets.map(\.id) == head.pages.map(\.id), board.blocks.isEmpty,
              board.drawing.strokes.isEmpty, board.inkGroups.isEmpty else { throw NotebookChunkLab.Failure.invalid }
        var ink = [PagedOwnership.Slice<PKStroke>](), blocks = [PagedOwnership.Slice<BoardBlock>]()
        var active: ResidentSheet? = nil
        for (index, page) in head.pages.enumerated() {
            let capture = page.id == activeID
            if !capture, page.content == nil {
                try Task.checkCancellation()
                guard page.ink.isEmpty, page.objects.isEmpty else { throw NotebookChunkLab.Failure.invalid }
                continue // Do not construct a PencilKit drawing for every empty cold sheet.
            }
            let decoded = try readSheet(index, of: head, db: db, remaining: &budget,
                                        limit: capture ? 4 * 1024 * 1024 : Int.max)
            // The borrowed native drawing is the very same drawing contributing
            // the original stroke ranks to the complete reconstruction below.
            if capture { active = decoded }
            ink.append(.init(ranks: page.ink, items: decoded.drawing.strokes))
            blocks.append(.init(ranks: page.objects, items: decoded.blocks))
        }
        if activeID != nil, active == nil { throw NotebookChunkLab.Failure.changed }
        guard let strokes = PagedOwnership.restoreOrder(ink, count: head.ink),
              let objects = PagedOwnership.restoreOrder(blocks, count: head.objects) else { throw NotebookChunkLab.Failure.invalid }
        board.drawing = PKDrawing(strokes: strokes); board.blocks = objects; board.inkGroups = envelope.groups
        let complete = try BoardStore.encode(board)
        guard complete.count <= Self.maxBytes else { throw NotebookChunkLab.Failure.unsupported }
        if let retained = head.retainedOriginal {
            // The whole+page proof must be fresh even when the untouched original is available.
            // Never return an original while one required cold chunk is missing or changed.
            let exact = try get(retained)
            guard exact.count <= Self.maxBytes else { throw NotebookChunkLab.Failure.unsupported }
            let original = try BoardStore.readBackup(exact)
            guard try Self.sameArchive(complete, exact, includingNativeBytes: false),
                  original.drawing.strokes.count == strokes.count,
                  BoardStore.hasPrefix(strokes, original.drawing) else { throw NotebookChunkLab.Failure.invalid }
            return WholeRead(bytes: exact, active: active)
        }
        return WholeRead(bytes: complete, active: active)
    }
    struct ResidentSheet: Sendable {
        let index: Int // Absolute zero-based position in this immutable manifest, not in the window.
        let id: UUID
        let drawing: PKDrawing
        let blocks: [BoardBlock]
    }
    struct Window: Sendable {
        let revision: Receipt
        let active: UUID
        let sheets: [ResidentSheet]
        let allowsStagedWrites: Bool
    }
    // Never cache a second window. Replacing this value drops cold page data;
    // the full export path cannot accept Window or ResidentSheet.
    func window(revision: Receipt, active: UUID) throws -> Window {
        let db = try open(.readOnly)
        return try transaction(db, snapshot: true) {
            try pinned(revision, db)
            let head = try manifest(revision.version, db)
            // This compatibility-only path never treats a healthy visible page as
            // proof of a sound archive. No reusable cross-transaction receipt is cached.
            if head.format == 2 { _ = try reconstruct(revision.version, db) }
            guard let i = head.pages.firstIndex(where: { $0.id == active }) else { throw NotebookChunkLab.Failure.changed }
            let range = max(0, i - 1)...min(head.pages.count - 1, i + 1)
            var remaining = 4 * 1024 * 1024
            let sheets = try range.map { index in
                try readSheet(index, of: head, db: db, remaining: &remaining)
            }
            return Window(revision: revision, active: active, sheets: sheets, allowsStagedWrites: head.format == 1)
        }
    }
    private func readSheet(_ index: Int, of head: Manifest, db: ChunkDatabase,
                           remaining: inout Int, limit: Int = .max) throws -> ResidentSheet {
        let page = head.pages[index]
        try Task.checkCancellation()
        if let key = page.content {
            guard !page.ink.isEmpty || !page.objects.isEmpty else { throw NotebookChunkLab.Failure.invalid }
            let bytes = try db.bytes(key, budget: min(remaining, limit))
            remaining -= bytes.count
            let local = try BoardStore.readBackup(bytes)
            guard page.ink.count == local.drawing.strokes.count, page.objects.count == local.blocks.count,
                  local.pages == nil else { throw NotebookChunkLab.Failure.invalid }
            return ResidentSheet(index: index, id: page.id, drawing: local.drawing, blocks: local.blocks)
        }
        guard page.ink.isEmpty, page.objects.isEmpty else { throw NotebookChunkLab.Failure.invalid }
        return ResidentSheet(index: index, id: page.id, drawing: PKDrawing(), blocks: [])
    }
    // This type cannot be manufactured from an editor Window. Both the inspected bytes and
    // their receipt describe a single complete snapshot, including every nonresident page.
    struct CompleteArchive: Sendable {
        let revision: Receipt
        let bytes: Data
        fileprivate init(revision: Receipt, bytes: Data) {
            self.revision = revision
            self.bytes = bytes
        }
    }
    private func archive(_ receipt: Receipt, _ db: ChunkDatabase) throws -> CompleteArchive {
        try pinned(receipt, db)
        return try CompleteArchive(revision: receipt, bytes: reconstruct(receipt.version, db))
    }
    // An explicit history operation. A retained revision is valid even when it is not current.
    func completeArchive(at receipt: Receipt) throws -> CompleteArchive {
        let db = try open(.readOnly)
        return try transaction(db, snapshot: true) { try archive(receipt, db) }
    }
    // A save/export consumer that intends to capture the *current* head must not silently
    // use a stale token. A later edit still needs its own receipt at the destination.
    func currentArchive(expecting receipt: Receipt) throws -> CompleteArchive {
        let db = try open(.readOnly)
        return try transaction(db, snapshot: true) {
            guard receipt.owner == receiptOwner, try db.revisions(onlyLatest: true).first == receipt.version else {
                throw NotebookChunkLab.Failure.changed
            }
            return try archive(receipt, db)
        }
    }
    struct CompleteHandoff: Sendable {
        let archive: CompleteArchive
        let active: ResidentSheet
        fileprivate init(archive: CompleteArchive, active: ResidentSheet) {
            self.archive = archive
            self.active = active
        }
    }

    /// Even an undamaged active drawing is not a proof that cold pages exist.
    /// Verify both from one immutable head under one SQLite read transaction.
    func completeHandoff(expecting receipt: Receipt, page: UUID) throws -> CompleteHandoff {
        let db = try open(.readOnly)
        return try transaction(db, snapshot: true) {
            guard receipt.owner == receiptOwner, try db.revisions(onlyLatest: true).first == receipt.version else {
                throw NotebookChunkLab.Failure.changed
            }
            let sameRead = try reconstruct(receipt.version, db, capturing: page)
            guard let active = sameRead.active else { throw NotebookChunkLab.Failure.changed }
            return CompleteHandoff(archive: CompleteArchive(revision: receipt, bytes: sameRead.bytes), active: active)
        }
    }

    // Recover an existing disposable stage only if its original complete input still matches
    // independently supplied canonical bytes. Missing/locked/changed stores and bad cold data
    // return no candidate; never substitute a blank, resident-only, or earlier revision.
    func recover(anchoredTo canonical: Data) throws -> CompleteArchive {
        guard !canonical.isEmpty, canonical.count <= Self.maxBytes else { throw NotebookChunkLab.Failure.unsupported }
        try Task.checkCancellation()
        let anchor = NotebookChunkLab.digest(canonical)
        let db = try open(.recoverExisting)
        return try transaction(db, snapshot: true) {
            guard try db.anchored(to: anchor), let head = try db.revisions(onlyLatest: true).first else {
                throw NotebookChunkLab.Failure.changed
            }
            return try archive(Receipt(owner: receiptOwner, version: head), db)
        }
    }
    func portable(_ receipt: Receipt) throws -> Data {
        try completeArchive(at: receipt).bytes
    }
    // Restoration is a new commit. A stale pre-undo token cannot pass CAS after
    // undo/redo returns to byte-identical content (the serial never goes backwards).
    func restore(_ retained: Receipt, over expected: Receipt) throws -> Receipt {
        let db = try open()
        return try transaction(db) {
            try match(expected, db); try pinned(retained, db)
            guard try manifest(expected.version, db).format == 1,
                  try manifest(retained.version, db).format == 1 else { throw NotebookChunkLab.Failure.unsupported }
            _ = try reconstruct(retained.version, db)
            return try Receipt(owner: receiptOwner, version: db.append(root: retained.version.manifest, source: retained.version.source))
        }
    }
}

// Read-only admission bridge for ONE already-mounted native surface, never a
// PKCanvasViewDelegate, an UndoManager, or a replacement backing store. Run at
// a settled edit boundary, not on touch-moved or every drawing notification.
// Using a page projection as if it were a complete drawing is not permitted.
@MainActor
final class PagedNativeInkGate {
    enum Change {
        case unchanged
        case append([PagedRevisionStage.InkAppend])
        // The view may contain unsaved eraser/lasso edits. Do not reload from
        // disk or discard it: a future host must hand off BEFORE destructive
        // gestures, or transactionally translate the actual native operation.
        case needsCompleteEditor
    }
    private weak var surface: PKCanvasView?
    private let revision: PagedRevisionStage.Receipt
    private let page: UUID
    private let baseline: PKDrawing
    private init(surface: PKCanvasView, revision: PagedRevisionStage.Receipt, page: UUID, baseline: PKDrawing) {
        self.surface = surface
        self.revision = revision
        self.page = page
        self.baseline = baseline
    }

    private static func small(_ strokes: [PKStroke]) -> Bool {
        guard strokes.count <= 384 else { return false }
        var remaining = 8192
        for stroke in strokes {
            guard stroke.path.count <= remaining else { return false }
            remaining -= stroke.path.count
        }
        return true
    }

    /// The synthetic host installs its active sheet in world coordinates. No
    /// scroll offset, zoom, predicted stroke, or neighbour is ever written here.
    static func bind(_ surface: PKCanvasView, to window: PagedRevisionStage.Window) -> PagedNativeInkGate? {
        guard window.allowsStagedWrites, let active = window.sheets.first(where: { $0.id == window.active }) else { return nil }
        let actual = surface.drawing
        guard small(actual.strokes), small(active.drawing.strokes),
              actual.strokes.count == active.drawing.strokes.count,
              BoardStore.hasPrefix(actual.strokes, active.drawing),
              actual.dataRepresentation() == active.drawing.dataRepresentation() else { return nil }
        return PagedNativeInkGate(surface: surface, revision: window.revision, page: window.active, baseline: actual)
    }

    // The live owner/revision and active sheet are supplied by the host at the
    // moment of capture. A stale window cannot write through the actor's CAS.
    func classify(_ candidate: PKCanvasView, current: PagedRevisionStage.Receipt, active: UUID) -> Change {
        guard surface === candidate, current == revision, active == page else { return .needsCompleteEditor }
        let drawing = candidate.drawing, strokes = drawing.strokes, oldCount = baseline.strokes.count
        guard Self.small(strokes), strokes.count >= oldCount, strokes.count - oldCount <= 128,
              BoardStore.hasPrefix(strokes, baseline) else { return .needsCompleteEditor }
        if strokes.count == oldCount {
            return drawing.dataRepresentation() == baseline.dataRepresentation() ? .unchanged : .needsCompleteEditor
        }
        // Refuse opaque or newly recoloured prefixes even when count/geometry
        // still match. The stage separately checks bounds, groups and slot order.
        let prefix = PKDrawing(strokes: Array(strokes.prefix(oldCount)))
        guard prefix.dataRepresentation() == baseline.dataRepresentation() else { return .needsCompleteEditor }
        return .append(strokes.dropFirst(oldCount).map { .init(sheet: page, stroke: $0) })
    }
}

#endif // temporary page-revision stage and read-only native ink gate

#if DEBUG
// This invisible observer is never constructed in release builds. A positive
// revision is a *confirmed* save. Coalesce changes until the user is off the
// canvas on the foreground shelf; cancel on every eligibility/identity change.
struct NotebookShadowCheckpoint: View {
    let book: Notebook
    let scope: String
    let generation: UInt64
    let savedRevision: Int
    let eligible: Bool

    private struct Ticket: Equatable {
        let id: UUID
        let scope: String
        let generation: UInt64
        let saved: Int
    }
    @State private var lastAttempt: Ticket?
    private var ticket: Ticket? {
        guard eligible, savedRevision > 0, !book.archived else { return nil }
        return Ticket(id: book.id, scope: scope, generation: generation, saved: savedRevision)
    }
    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .task(id: ticket, priority: .utility) {
                guard let request = ticket, request != lastAttempt else { return }
                do {
                    try await Task.sleep(for: .seconds(3))
                    let process = ProcessInfo.processInfo
                    guard !process.isLowPowerModeEnabled,
                          process.thermalState == .nominal || process.thermalState == .fair else { return }
                    try Task.checkCancellation()
                    _ = try await NotebookChunkLab.shared.capture(book: book, scope: scope)
                    try Task.checkCancellation()
                    lastAttempt = request
                } catch {
                    // Retry a cancelled shelf visit later, not a bad/busy/oversize
                    // note over and over for the same save. No notebook data in logs.
                    if !Task.isCancelled { lastAttempt = request }
                }
            }
    }
}
#endif

// Only mounted with the explicit development launch argument and diagnostics on.
// Rebinding or dismissing the view cancels its task; there is no on-launch capture.
struct ChunkLabPanel: View {
    let book: Notebook
    let scope: String
    @State private var request: UUID?
    @State private var running = false
    @State private var previous = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settingText("分块存储实验")).font(.headline)
            Text(settingText("仅处理已保存的本机笔记，不替换原件。不会读取外置录音或共享 PDF。")).font(.footnote)
            Button(settingText("核对分块快照")) {
                previous = false; running = true; message = ""; request = UUID()
            }.disabled(running)
            Button(settingText("核对上一版（不恢复）")) {
                previous = true; running = true; message = ""; request = UUID()
            }.disabled(running)
            if running { ProgressView() }
            if !message.isEmpty { Text(verbatim: message).font(.footnote) }
        }
        .task(id: request) {
            guard request != nil else { return }
            do {
                if previous {
                    let revisions = try await NotebookChunkLab.shared.revisions(book: book, scope: scope)
                    guard let prior = revisions.dropFirst().first else { throw NotebookChunkLab.Failure.unsupported }
                    let data = try await NotebookChunkLab.shared.portableRevision(prior, book: book, scope: scope)
                    try Task.checkCancellation()
                    message = String(format: settingText("上一版已从分块重建并核对（%lld 字节），未覆盖当前笔记。"), Int64(data.count))
                } else {
                    let sample = try await NotebookChunkLab.shared.capture(book: book, scope: scope)
                    try Task.checkCancellation()
                    message = String(format: settingText("已核对：%lld 个笔迹块，新写 %lld 个资源，复用 %lld 个资源。"),
                                     Int64(sample.inkChunks), Int64(sample.written), Int64(sample.reused))
                }
            } catch {
                if !Task.isCancelled {
                    message = previous ? settingText("没有可核对的上一版，或缓存不可读。当前笔记未改变。") :
                        settingText("未生成快照：笔记可能仍在保存、超过实验上限或依赖外置资源。原件未改变。")
                }
            }
            if !Task.isCancelled { running = false }
        }
    }
}
