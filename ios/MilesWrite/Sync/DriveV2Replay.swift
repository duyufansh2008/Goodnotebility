#if DEBUG
import Foundation
import SQLite3

/// Open explicitly against a trusted private cache directory, on a non-UI serial caller.
/// A scope has no singleton, credentials, transport, authoritative head or deletion API.
final class DriveV2Replay {
    typealias Lab = DriveV2Lab
    typealias Failure = DriveV2Lab.Failure
    enum Relationship: Equatable { case identical, directChild, directParent, keepBoth }
    private enum Kind: Int32 { case descriptor = 1, chunk = 2, verified = 3, outboundPlan = 4 }
    private let scope: Lab.Scope
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(scope: Lab.Scope, privateRoot: URL) throws {
        self.scope = scope
        var folder = privateRoot.appendingPathComponent(scope.folderName, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else { throw Failure.invalid }
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let file = folder.appendingPathComponent("replay-2.sqlite")
        let mode = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &db, mode, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw Failure.database
        }
        do {
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Lab.chunkSize + 4096))
            let version = try integer("PRAGMA user_version")
            guard version == 0 || version == 2 else { throw Failure.unsupported }
            try exec("PRAGMA page_size=4096; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;")
            guard try integer("PRAGMA page_size") == 4096,
                  try integer("PRAGMA max_page_count=16384") == 16384 else { throw Failure.database }
            try transaction {
                let current = try integer("PRAGMA user_version")
                guard current == 0 || current == 2 else { throw Failure.unsupported }
                if current == 0 {
                    // Do not adopt arbitrary tables in an unversioned database.
                    guard try integer("SELECT COUNT(*) FROM sqlite_master WHERE type='table'") == 0 else {
                        throw Failure.unsupported
                    }
                    try exec("CREATE TABLE part(kind INTEGER NOT NULL, id BLOB NOT NULL, bytes BLOB NOT NULL, PRIMARY KEY(kind,id)) WITHOUT ROWID; PRAGMA user_version=2;")
                }
            }
        } catch {
            sqlite3_close(db); db = nil; throw error
        }
    }
    deinit { if let db { sqlite3_close(db) } }

    /// The digest comes independently from an explicitly selected local packet, not a remote listing.
    func begin(_ descriptor: Data, expectedRevision id: Data) throws {
        guard descriptor.count <= Lab.maxManifest, id.count == 32, Lab.digest(descriptor) == id
        else { throw Failure.damaged }
        let manifest = try Lab.Manifest.decode(descriptor, scope: scope)
        try transaction {
            if let parent = manifest.parent { _ = try load(parent, verified: true) }
            try insert(.descriptor, id, descriptor)
        }
    }

    /// Persistent resume receipt = pinned descriptor plus the bytes actually present for its references.
    /// Rehash instead of trusting a cursor/checkpoint; repeated references appear once in the plan.
    func missing(for revision: Data) throws -> [Data] {
        let manifest = try load(revision)
        var seen = Set<Data>(), result = [Data]()
        for (i, id) in manifest.chunks.enumerated() where seen.insert(id).inserted {
            try Task.checkCancellation()
            if try chunk(id, size: manifest.length(at: i)) == nil { result.append(id) }
        }
        return result
    }

    func stage(_ bytes: Data, chunk id: Data, for revision: Data) throws {
        let manifest = try load(revision)
        guard let index = manifest.chunks.firstIndex(of: id), bytes.count == manifest.length(at: index),
              Lab.digest(bytes) == id else { throw Failure.damaged }
        try transaction { try insert(.chunk, id, bytes) }
    }

    /// Only returns a fully reconstructed copy. Never installs it into a live board.
    func finish(_ revision: Data) throws -> Data {
        try transaction {
            let manifest = try load(revision)
            var copy = Data()
            copy.reserveCapacity(manifest.length)
            for (i, id) in manifest.chunks.enumerated() {
                try Task.checkCancellation()
                guard let bytes = try chunk(id, size: manifest.length(at: i)) else { throw Failure.missing }
                copy.append(bytes)
            }
            guard copy.count == manifest.length, Lab.digest(copy) == manifest.body else { throw Failure.damaged }
            try Task.checkCancellation()
            // Immutable per-revision receipt; siblings do not overwrite or prune each other.
            try insert(.verified, revision, revision)
            return copy
        }
    }

    /// Deliberately conservative: no transitive claims when the ancestry is incomplete.
    func compare(_ candidate: Data, with other: Data) throws -> Relationship {
        let a = try load(candidate, verified: true), b = try load(other, verified: true)
        if candidate == other { return .identical }
        if a.parent == other { return .directChild }
        if b.parent == candidate { return .directParent }
        return .keepBoth
    }

    /// Save the complete immutable ID plan before a staging upload writes remote bytes.
    /// Multiple sessions choose the same first plan under the same database write lock.
    /// This record neither denotes a local verified revision nor acknowledges a remote backup.
    func outbound(key: Data, candidate: Data?) throws -> Data? {
        guard key.count == 32 else { throw Failure.invalid }
        return try transaction {
            if let existing = try read(.outboundPlan, key, limit: DriveV2Staging.limit) { return existing }
            guard let candidate else { return nil }
            guard !candidate.isEmpty, candidate.count <= DriveV2Staging.limit else { throw Failure.invalid }
            try insert(.outboundPlan, key, candidate)
            return candidate
        }
    }

    private func load(_ id: Data, verified: Bool = false) throws -> Lab.Manifest {
        guard id.count == 32 else { throw Failure.invalid }
        guard let bytes = try read(.descriptor, id, limit: Lab.maxManifest) else { throw Failure.missing }
        guard Lab.digest(bytes) == id else { throw Failure.damaged }
        if verified {
            guard let receipt = try read(.verified, id, limit: 32) else { throw Failure.missing }
            guard receipt == id else { throw Failure.damaged }
        }
        return try Lab.Manifest.decode(bytes, scope: scope)
    }

    private func chunk(_ id: Data, size: Int) throws -> Data? {
        guard let bytes = try read(.chunk, id, limit: size) else { return nil }
        guard bytes.count == size, Lab.digest(bytes) == id else { throw Failure.damaged }
        return bytes
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK"); throw error
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let pointer else { throw Failure.database }
        defer { sqlite3_finalize(pointer) }
        return try body(pointer)
    }

    private func integer(_ sql: String) throws -> Int {
        try statement(sql) { s in
            guard sqlite3_step(s) == SQLITE_ROW else { throw Failure.database }
            return Int(sqlite3_column_int64(s, 0))
        }
    }

    private func bind(_ bytes: Data, at index: Int32, to s: OpaquePointer) throws {
        guard !bytes.isEmpty, bytes.count <= Lab.chunkSize else { throw Failure.invalid }
        let rc = bytes.withUnsafeBytes { p in sqlite3_bind_blob(s, index, p.baseAddress, Int32(p.count), transient) }
        guard rc == SQLITE_OK else { throw Failure.database }
    }

    private func key(_ kind: Kind, _ id: Data, _ s: OpaquePointer) throws {
        guard id.count == 32, sqlite3_bind_int(s, 1, kind.rawValue) == SQLITE_OK else { throw Failure.invalid }
        try bind(id, at: 2, to: s)
    }

    private func read(_ kind: Kind, _ id: Data, limit: Int) throws -> Data? {
        try statement("SELECT bytes FROM part WHERE kind=? AND id=?") { s in
            try key(kind, id, s)
            switch sqlite3_step(s) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW:
                let n = Int(sqlite3_column_bytes(s, 0))
                guard n > 0, n <= limit, let p = sqlite3_column_blob(s, 0) else { throw Failure.damaged }
                return Data(bytes: p, count: n)
            default: throw Failure.database
            }
        }
    }

    // Called under BEGIN IMMEDIATE: deduplicate only byte-identical data, never replace it.
    private func insert(_ kind: Kind, _ id: Data, _ bytes: Data) throws {
        if let old = try read(kind, id, limit: bytes.count) {
            guard old == bytes else { throw Failure.damaged }
            return
        }
        try statement("INSERT INTO part(kind,id,bytes) VALUES(?,?,?)") { s in
            try key(kind, id, s)
            try bind(bytes, at: 3, to: s)
            guard sqlite3_step(s) == SQLITE_DONE else { throw Failure.database }
        }
    }
}
#endif
