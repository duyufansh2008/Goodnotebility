import PencilKit
import CryptoKit
import Foundation

/// Per-account and per-notebook, in Application Support. Never store access
/// credentials or user content in the checkpoint. Any IO error stops writes.
struct CloudCheckpoint: Codable {
    var board = UUID().uuidString.lowercased()
    var writer = UUID().uuidString.lowercased()
    var clock = 0
    var cursor: String?
    // Only valid when pending is empty. A mismatch always rechecks the content.
    var exportedVersion: BoardFileVersion?
    var merkle: CloudMerkle?
    var hashes: [String: Data] = [:]
    var pending: Set<String> = []
    // Web ink uses persistent UUIDs, while PencilKit exports stable hashes.
    // Maintain the correspondence so an edit addresses the original object.
    var aliases: [String: String]?
    var versions: [String: CloudVersion]? = [:]

    // Boards synced before 1.2.1 used the geometry digest alone. Resolve
    // that identity on upgrade so adding paint order does not re-upload ink.
    func key(for id: String, tool: String?) -> String {
        if let key = aliases?[id] { return key }
        guard tool == "pencil" || tool == "marker", id.hasPrefix("mw"),
              id.utf8.count >= 54, !hashes.keys.contains(id) else { return id }
        let legacy = String(id.dropFirst(22))
        if let key = aliases?[legacy] { return key }
        return hashes[legacy] != nil ? legacy : id
    }

    static func linked(_ remote: CloudCopy, native: Data, cursor: String) throws -> Self {
        guard !cursor.isEmpty, remote.revision > 0, remote.revision < 9_007_199_254_740_990,
              remote.id == "home" || UUID(uuidString: remote.id) != nil else { throw CloudFailure.invalid }
        typealias Object = CloudArchive.Object
        func records(_ data: Data) throws -> [Object] {
            var result = [Object]()
            try CloudArchive.enumerate(data) { chunk in
                for item in chunk {
                    result.append(item.filter { ["id", "tool", "book", "afterEraser"].contains($0.key) })
                }
            }
            return result
        }
        func layer(_ item: Object) -> String {
            guard let book = item["book"] as? Object, let id = book["id"] as? String,
                  let page = book["page"] as? Int else { return "" }
            return id + "/" + String(page)
        }
        func isInk(_ item: Object) -> Bool {
            ["pencil", "marker"].contains(item["tool"] as? String ?? "")
        }
        let input = try records(remote.data)
        let output = try records(native)
        // A web eraser can split one stroke into many. Such a drawing may be
        // imported, but must not silently replace the original Drive objects.
        guard !input.contains(where: { $0["tool"] as? String == "eraser" || $0["afterEraser"] != nil }),
              input.count == output.count else { throw CloudFailure.unmappable }
        let original = Dictionary(grouping: input.filter(isInk), by: layer)
        let exported = Dictionary(grouping: output.filter(isInk), by: layer)
        guard original.keys == exported.keys else { throw CloudFailure.unmappable }
        var aliases = [String: String]()
        for (layer, marks) in original {
            let keys = marks.sorted { a, b in
                let lhs = a["id"] as? String ?? "", rhs = b["id"] as? String ?? ""
                let order = lhs.compare(rhs, locale: Locale(identifier: "en_US"))
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
            guard let serialized = exported[layer], serialized.count == keys.count else { throw CloudFailure.unmappable }
            for (raw, converted) in zip(keys, serialized) {
                guard let id = raw["id"] as? String, let transformed = converted["id"] as? String,
                      raw["tool"] as? String == converted["tool"] as? String else { throw CloudFailure.unmappable }
                if id != transformed { aliases[transformed] = id }
            }
        }
        var checkpoint = Self()
        checkpoint.board = remote.id
        checkpoint.aliases = aliases
        _ = try CloudArchive.delta(title: remote.title, board: native, checkpoint: &checkpoint)
        let ids = Set(input.compactMap { $0["id"] as? String })
        guard ids.count == input.count, Set(checkpoint.hashes.keys) == ids.union([""]) else {
            throw CloudFailure.unmappable
        }
        checkpoint.pending = []
        checkpoint.versions = remote.versions
        checkpoint.clock = remote.revision
        checkpoint.cursor = cursor
        return checkpoint
    }

    func checkChanges(_ data: Data) throws {
        typealias Object = CloudArchive.Object
        guard let pack = try JSONSerialization.jsonObject(with: data) as? Object,
              pack["format"] as? String == "miles-write-drive", pack["version"] as? Int == 1,
              let edits = pack["changes"] as? [Object], edits.count <= 48 else { throw CloudFailure.invalid }
        for edit in edits {
            guard let key = edit["key"] as? [String], key.count == 2 else { throw CloudFailure.invalid }
            if key[0] == board {
                guard let stamp = edit["stamp"] as? Object, stamp["writer"] as? String == writer,
                      let version = stamp["n"] as? Int, version <= clock else { throw CloudFailure.conflict }
            }
        }
    }
}

extension CloudCheckpoint {
    static func keys(in data: Data, board: String) throws -> Set<String> {
        struct Batch: Decodable {
            struct Change: Decodable { var key: [String] }
            let changes: [Change]
        }
        let batch = try JSONDecoder().decode(Batch.self, from: data)
        return try Set(batch.changes.map { change in
            guard change.key.count == 2, change.key[0] == board else { throw CloudFailure.invalid }
            return change.key[1]
        })
    }
}

extension CloudCheckpoint {
    func tombstone() throws -> Data {
        guard cursor != nil, clock > 0, clock < 9_007_199_254_740_990, pending.isEmpty else {
            throw CloudFailure.service(String(localized: "请先完成同步，再删除云端画板。", table: "Sync"))
        }
        let record: CloudArchive.Object = ["title": "", "uuid": board, "manual": true, "deleted": true]
        let stamp: CloudArchive.Object = ["writer": writer, "n": clock + 1]
        let change: CloudArchive.Object = ["key": [board, ""], "stamp": stamp, "value": record]
        let pack: CloudArchive.Object = ["format": "miles-write-drive", "version": 1, "changes": [change]]
        return try JSONSerialization.data(withJSONObject: pack)
    }
}

/// A hint only. The per-board cursor and pending receipts remain authoritative.
/// Both the base and the cumulative journal are replaced atomically.
struct BoardFileVersion: Equatable, Codable {
    struct File: Equatable, Codable {
        let inode: UInt64
        let modified: Date
        let size: UInt64
        init(_ url: URL) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let id = attrs[.systemFileNumber] as? NSNumber,
                  let date = attrs[.modificationDate] as? Date,
                  let bytes = attrs[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
            inode = id.uint64Value
            modified = date
            size = bytes.uint64Value
        }

        static func optional(_ url: URL) throws -> Self? {
            do { return try Self(url) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            catch CocoaError.fileNoSuchFile { return nil }
        }
    }

    let base: File
    let suffix: File?
    let titleDigest: Data
    var journalFiles: BoardStore.JournalFiles { .init(base: base, suffix: suffix) }

    init(_ book: Notebook) throws {
        let file = book.store.url
        base = try File(file)
        suffix = try File.optional(file.appendingPathExtension("ink"))
        titleDigest = Data(SHA256.hash(data: Data(book.name.utf8)))
    }
}

/// Only successful, fully acknowledged inspections enter this session cache.
/// When the account feed advances, evict affected boards *before* doing any
/// cancellable work. A failed merge will retry from its durable board cursor.
struct ShelfInspection {
    struct Entry {
        let board: String
        let local: BoardFileVersion
        let checkpoint: BoardFileVersion.File
    }
    private var clean = [UUID: Entry]()

    mutating func advance(changed: Set<String>, current: UUID) {
        clean[current] = nil
        if !changed.isEmpty { clean = clean.filter { !changed.contains($0.value.board) } }
    }

    mutating func remember(_ book: Notebook, board: String, local: BoardFileVersion, checkpoint: BoardFileVersion.File) {
        clean[book.id] = Entry(board: board, local: local, checkpoint: checkpoint)
    }

    func canSkip(_ book: Notebook, local: BoardFileVersion, checkpoint: BoardFileVersion.File?) -> Bool {
        guard let prior = clean[book.id] else { return false }
        return prior.local == local && prior.checkpoint == checkpoint
    }
}

/// Serializes the two automatic exporters. No UIKit view or live drawing
/// crosses the actor boundary, only an immutable saved notebook and its stamp.
actor DriveSnapshotWorker {
    // Negative *local export* result only. No upload receipt, cursor, remote
    // identity, title or exported payload is cached here. Explicit file checks
    // still surround the export and its caller still processes the remote feed.
    private var recordingBlocker: (url: URL, files: BoardStore.JournalFiles)?
    // A recent successful conversion proved this base self-contained. No raw
    // bytes, receipt or pending state is retained. Only the caller knows
    // whether the previous wire records were actually acknowledged by Drive.
    private var selfContainedBases: [(url: URL, base: BoardFileVersion.File)] = []

    func hasSameDriveRecords(_ book: Notebook, previouslyExported: BoardFileVersion?,
                             current: BoardFileVersion) throws -> Bool {
        guard !Task.isCancelled, let previous = previouslyExported,
              selfContainedBases.contains(where: { $0.url == book.store.url && $0.base == previous.base }),
              previous.titleDigest == current.titleDigest,
              NotebookChangeSet.Ledger.shared.unchanged(.driveRecords, book: book,
                  from: previous.journalFiles, through: current.journalFiles),
              try BoardFileVersion(book) == current else { return false }
        // Drive v1 stages the title + records only. WebBoard's view (including
        // saved zoom) is deliberately ignored by CloudArchive.stage in both
        // v4 and v5. Never reuse across edits, retries or an unproven suffix.
        return true
    }

    func export(_ book: Notebook, visible: CGRect = .zero, version: BoardFileVersion) async throws -> Data? {
        let interval = BoardSignposts.begin("Drive snapshot")
        defer { BoardSignposts.end("Drive snapshot", interval) }
        try Task.checkCancellation()
        guard try BoardFileVersion(book) == version else { return nil }
        if let prior = recordingBlocker, prior.url == book.store.url,
           NotebookChangeSet.Ledger.shared.unchanged(.recordingPresence, book: book,
               from: prior.files, through: version.journalFiles),
           try BoardFileVersion(book) == version {
            recordingBlocker = (book.store.url, version.journalFiles)
            throw WebBoardError.recording
        }
        let scene = try book.store.load()
        try Task.checkCancellation()
        if scene.blocks.contains(where: { $0.kind == .recording }) {
            guard try BoardFileVersion(book) == version else { return nil }
            recordingBlocker = (book.store.url, version.journalFiles)
            throw WebBoardError.recording
        }
        recordingBlocker = nil
        let result: Data
        if scene.blocks.contains(where: { $0.kind == .sheet && $0.webPages?.first == nil }) {
            result = try await WebBoard.export(scene, visible: visible, preferSegments: true)
        } else {
            result = try WebBoard.encode(scene, visible: visible, preferSegments: true) { _ in throw WebBoardError.unsupported }
        }
        try Task.checkCancellation()
        guard try BoardFileVersion(book) == version else { return nil }
        selfContainedBases.removeAll { $0.url == book.store.url }
        if scene.isSelfContained {
            selfContainedBases.append((book.store.url, version.base))
            if selfContainedBases.count > 8 { selfContainedBases.removeFirst() }
        }
        return result
    }
}

// Optional local acceleration only. The Drive v1 protocol, clocks and object
// digests remain authoritative. Never retain raw chunks in a checkpoint.
struct CloudMerkle: Codable {
    struct Leaf: Codable {
        let digest: Data
        let keys: [String]
        let binding: Data
        static func bind(_ digest: Data, _ keys: [String], hashes: [String:Data]) -> Data? {
            var proof = digest
            for key in keys {
                guard let h = hashes[key], h.count == 32, key.utf8.count <= 96 else { return nil }
                proof.append(UInt8(key.utf8.count))
                proof.append(contentsOf: key.utf8)
                proof.append(h)
            }
            return Data(SHA256.hash(data:proof))
        }
    }
    let aliases: Data
    var leaves = [Leaf]()
    var levels = [[Data]]()
    var root: Data? { levels.last?.first ?? leaves.first?.digest }
    mutating func finish(reusing old: CloudMerkle?) {
        var row = leaves.map(\.digest)
        var prior = old?.leaves.map(\.digest) ?? []
        while row.count > 1 {
            let index = levels.count
            let oldParents = (old?.levels.indices.contains(index) == true) ? old?.levels[index] ?? [] : []
            var parents = [Data]()
            for i in stride(from:0,to:row.count,by:2) {
                let j = min(i+1,row.count-1)
                if prior.indices.contains(j), prior[i] == row[i], prior[j] == row[j],
                   (i == j) == (i+1 == prior.count), oldParents.indices.contains(i/2) {
                    parents.append(oldParents[i/2])
                } else {
                    var pair = Data([i == j ? 1 : 2])
                    pair.append(row[i]); pair.append(row[j])
                    parents.append(Data(SHA256.hash(data:pair)))
                }
            }
            levels.append(parents)
            prior = oldParents
            row = parents
        }
    }
}
