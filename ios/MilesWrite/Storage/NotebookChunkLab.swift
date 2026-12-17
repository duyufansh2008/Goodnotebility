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
    enum Failure: Error { case unsupported, changed, invalid, database }
    struct Summary { let written: Int; let reused: Int; let inkChunks: Int }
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
    private static func source(_ store: BoardStore) throws -> (Board, BoardStore.JournalFiles) {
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
        var result = try BoardStore.readBackup(bytes(store.url, size: base.size))
        // Mirror BoardStore.replay: a valid, stale UUID is not this checkpoint's ink.
        if let id = result.baseline, let file = version.suffix {
            let raw = try bytes(store.url.appendingPathExtension("ink"), size: file.size)
            let header = Data(id.uuidString.utf8)
            guard raw.count >= header.count,
                  UUID(uuidString: String(decoding: raw.prefix(header.count), as: UTF8.self)) != nil else { throw Failure.invalid }
            if raw.starts(with: header) {
                let tail = try BoardStore.readBackup(Data(raw.dropFirst(header.count)))
                guard tail.blocks.isEmpty, tail.pages == nil, tail.drawing.strokes.count <= 128 else { throw Failure.invalid }
                result.drawing.strokes.append(contentsOf: tail.drawing.strokes)
                result.zoom = tail.zoom
                result.center = tail.center
            }
        }
        guard try store.journalFiles() == version else { throw Failure.changed }
        result.baseline = nil
        return (result, version)
    }

    func capture(book: Notebook, scope: String, root: URL = .cachesDirectory) throws -> Summary {
        // Only a real library-owned notebook gets a namespace. Never take a
        // destination path from a document, a block ID or an imported manifest.
        guard scope.isEmpty || (scope.count == 64 && scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })),
              (scope.isEmpty ? book.directory.deletingLastPathComponent().lastPathComponent != "Workspaces" :
                book.directory.lastPathComponent == scope && book.directory.deletingLastPathComponent().lastPathComponent == "Workspaces"),
              (book.filename == "Notebook.mwpk" || book.filename == book.id.uuidString + ".mwpk"), !book.archived else { throw Failure.unsupported }
        try Task.checkCancellation()
        let store = book.store
        let (input, stamp) = try Self.source(store)
        let strokes = input.drawing.strokes
        guard strokes.count <= 32_768, input.blocks.count <= 2_048 else { throw Failure.unsupported }
        let namespace = Self.digest(Data(("MWChunkLab/1/" + scope + "/" + book.id.uuidString).utf8))
        let fm = FileManager.default
        var folder = root.appendingPathComponent("MWChunkLab-" + namespace, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let props = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard props.isDirectory == true, props.isSymbolicLink == false else { throw Failure.invalid }
        var privateCache = URLResourceValues()
        privateCache.isExcludedFromBackup = true
        try folder.setResourceValues(privateCache)
        let db = try ChunkDatabase(folder: folder)
        try db.exec("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? db.exec("ROLLBACK") } }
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
        if let old = try db.root() {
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
                        ink.append(try blob(bytes))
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
        try db.setRoot(rootHash)

        // Read the staged root through the same code used after reopening. Both
        // per-blob authentication and equivalence to the durable source precede COMMIT.
        let candidate = try Self.reconstruct(db, bookID: book.id, scope: namespace)
        guard try Self.equal(candidate, input) else { throw Failure.invalid }
        let portable = try BoardStore.readBackup(BoardStore.encode(candidate))
        guard try Self.equal(portable, input) else { throw Failure.invalid }
        try Task.checkCancellation()
        guard try store.journalFiles() == stamp else { throw Failure.changed }
        // Collect only unreferenced LAB blobs, inside this same SQLite transaction.
        try db.exec("DELETE FROM chunk WHERE key NOT IN (SELECT key FROM used)")
        try Task.checkCancellation()
        try db.exec("COMMIT")
        committed = true
        return Summary(written: writes, reused: hits, inkChunks: ink.count)
    }

    private static func readHead(_ data: Data, bookID: UUID, scope: String) throws -> Head {
        guard data.count <= 2 * 1024 * 1024 else { throw Failure.invalid }
        let head = try PropertyListDecoder().decode(Head.self, from: data)
        guard head.version == 1, head.notebook == bookID, head.scope == scope,
              (0...32_768).contains(head.count), head.ink.count == (head.count + strideCount - 1) / strideCount,
              head.objects.count <= 2_048 else { throw Failure.invalid }
        return head
    }

    private static func reconstruct(_ db: ChunkDatabase, bookID: UUID, scope: String) throws -> Board {
        var remaining = maxLogical
        func get(_ key: String) throws -> Data {
            try Task.checkCancellation()
            let data = try db.bytes(key, budget: remaining)
            remaining -= data.count
            return data
        }
        guard let root = try db.root() else { throw Failure.invalid }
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

// One connection and one transaction per manual sample; no DB, task or timer
// is created by normal handwriting. Single-writer rollback journaling is enough;
// WAL, multiple readers, and editing from this store are deliberately not enabled.
private final class ChunkDatabase {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var failed: NotebookChunkLab.Failure { .database }
    init(folder: URL) throws {
        let file = folder.appendingPathComponent("chunks.sqlite")
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw NotebookChunkLab.Failure.database
        }
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(NotebookChunkLab.maxBlob + 4096))
            try exec("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA page_size=4096; PRAGMA max_page_count=24576; PRAGMA temp_store=MEMORY;")
            try exec("CREATE TABLE IF NOT EXISTS chunk(key TEXT PRIMARY KEY, payload BLOB NOT NULL) WITHOUT ROWID; CREATE TABLE IF NOT EXISTS head(id INTEGER PRIMARY KEY CHECK(id=1), key TEXT NOT NULL); CREATE TEMP TABLE used(key TEXT PRIMARY KEY) WITHOUT ROWID;")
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
    private func bind(_ key: String, to s: OpaquePointer) throws {
        guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              sqlite3_bind_text(s, 1, key, -1, transient) == SQLITE_OK else { throw failed }
    }
    func put(_ key: String, _ bytes: Data) throws -> Bool {
        try statement("INSERT OR IGNORE INTO used VALUES(?)") { s in
            try bind(key, to: s); guard sqlite3_step(s) == SQLITE_DONE else { throw failed }
        }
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
    func setRoot(_ key: String) throws {
        try statement("INSERT OR REPLACE INTO head VALUES(1,?)") { s in
            try bind(key, to: s); guard sqlite3_step(s) == SQLITE_DONE else { throw failed }
        }
    }
    func root() throws -> String? {
        try statement("SELECT key FROM head WHERE id=1") { s in
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { return nil }
            guard rc == SQLITE_ROW, sqlite3_column_bytes(s, 0) == 64, let ptr = sqlite3_column_text(s, 0)
            else { throw failed }
            return String(cString: ptr)
        }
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

// Only mounted with the explicit development launch argument and diagnostics on.
// Rebinding or dismissing the view cancels its task; there is no on-launch capture.
struct ChunkLabPanel: View {
    let book: Notebook
    let scope: String
    @State private var request: UUID?
    @State private var running = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settingText("分块存储实验")).font(.headline)
            Text(settingText("仅处理已保存的本机笔记，不替换原件。不会读取外置录音或共享 PDF。")).font(.footnote)
            Button(settingText("核对分块快照")) {
                running = true; message = ""; request = UUID()
            }.disabled(running)
            if running { ProgressView() }
            if !message.isEmpty { Text(verbatim: message).font(.footnote) }
        }
        .task(id: request) {
            guard request != nil else { return }
            do {
                let sample = try await NotebookChunkLab.shared.capture(book: book, scope: scope)
                try Task.checkCancellation()
                message = String(format: settingText("已核对：%lld 个笔迹块，新写 %lld 个资源，复用 %lld 个资源。"),
                                 Int64(sample.inkChunks), Int64(sample.written), Int64(sample.reused))
            } catch {
                if !Task.isCancelled {
                    message = settingText("未生成快照：笔记可能仍在保存、超过实验上限或依赖外置资源。原件未改变。")
                }
            }
            if !Task.isCancelled { running = false }
        }
    }
}
