import PencilKit
import CryptoKit
import Foundation

/// An immutable import, never a write to a board in use by another device.
struct CloudCopy: Identifiable {
    let id: String
    let title: String
    let data: Data
    let revision: Int
    var versions: [String: CloudVersion]? = nil
}

struct CloudVersion: Codable, Equatable {
    let n: Int
    let writer: String
    var manual: Bool? = nil

    func wins(over old: CloudVersion?) -> Bool {
        guard let old else { return true }
        if let manual, let previous = old.manual, previous != manual { return manual }
        return (n, writer) > (old.n, old.writer)
    }
}

struct CloudChange {
    let version: CloudVersion
    let value: CloudArchive.Object?
}

struct CloudPull {
    let cursor: String
    let deleted: Bool
    var received: [String: CloudChange]
    var acknowledged: Set<String> = []
}

/// Interoperate with the append-only v1 files used by the web app. Index files
/// are optional and cannot stand in for the original records.
struct CloudArchive {
    typealias Object = [String: Any]
    private struct Entry {
        var revision: Int
        var writer: String
        var value: Object?
    }
    private var values: [String: [String: Entry]] = [:]
    private var deleted = Set<String>()
    var preferencesChanged = false
    static let limit = 256 * 1024 * 1024

    static func packs(title: String, board: Data) throws -> [Data] {
        var checkpoint = CloudCheckpoint()
        return try delta(title: title, board: board, checkpoint: &checkpoint)
    }

    // The portable v5 envelope contains length-delimited arrays (including
    // single-document arrays). Stream these into Drive's independent batches.
    static func enumerate(_ data: Data, consume: ([Object]) throws -> Void) throws {
        try chunks(data) { chunk, legacy in
            let rows = try decodeChunk(chunk, legacy: legacy)
            try consume(rows)
            return rows.count
        }
    }

    private static func decodeChunk(_ data: Data, legacy: Bool) throws -> [Object] {
        if !legacy {
            guard let items = try JSONSerialization.jsonObject(with: data) as? [Object],
                  !items.isEmpty, items.count <= 100_000 else { throw CloudFailure.invalid }
            return items
        }
        guard let file = try JSONSerialization.jsonObject(with: data) as? Object,
              file["format"] as? String == "miles-write", (1...4).contains(file["version"] as? Int ?? 0),
              let rows = file["strokes"] as? [Object], rows.count <= 100_000 else { throw CloudFailure.invalid }
        return rows
    }

    private static func chunks(_ data: Data, visit: (Data,Bool) throws -> Int) throws {
        let signature = Data("MilesWrite/5\n".utf8)
        guard data.count <= 2_147_483_648 else { throw CloudFailure.exceeded }
        if !data.starts(with: signature) {
            guard data.count <= limit else { throw CloudFailure.exceeded }
            _ = try visit(data,true)
            return
        }
        let start = signature.count + 8
        guard data.count >= start, data[signature.count..<start].allSatisfy({ (48...57).contains($0) }),
              let length = Int(String(decoding: data[signature.count..<start], as: UTF8.self)),
              (1...1_048_576).contains(length), start + length <= data.count,
              let header = try JSONSerialization.jsonObject(with: data[start..<(start + length)]) as? Object,
              let sizes = header["sizes"] as? [NSNumber], sizes.count <= 100_000 else { throw CloudFailure.invalid }
        var offset = start + length, count = 0
        for number in sizes {
            let size = number.intValue
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == Double(size),
                  (3...limit).contains(size), size <= data.count - offset else { throw CloudFailure.invalid }
            try autoreleasepool {
                count += try visit(data[offset..<(offset + size)],false)
                guard count <= 500_000 else { throw CloudFailure.exceeded }
            }
            offset += size
        }
        guard offset == data.count else { throw CloudFailure.invalid }
    }

    static func delta(title: String, board: Data, checkpoint: inout CloudCheckpoint) throws -> [Data] {
        var next = checkpoint
        next.exportedVersion = nil
        let packs = try stage(title: title, board: board, checkpoint: &next)
        checkpoint = next
        return packs
    }

    private static func stage(title: String, board: Data, checkpoint: inout CloudCheckpoint) throws -> [Data] {
        guard (0..<9_007_199_254_740_990).contains(checkpoint.clock) else { throw CloudFailure.invalid }
        let id = checkpoint.board
        var clipped = String(title.prefix(100))
        while clipped.utf16.count > 100 { clipped.removeLast() }
        let header: Object = ["title": clipped, "uuid": id, "manual": true]
        let stamp: Object = ["n": checkpoint.clock + 1, "writer": checkpoint.writer]
        var changes: [Object] = []
        var retryingDocuments = Set<String>()
        var hashes: [String: Data] = [:]
        var result: [Data] = []
        func flush() throws {
            let pack: Object = ["format": "miles-write-drive", "version": 1, "changes": changes]
            let data = try JSONSerialization.data(withJSONObject: pack, options: [.sortedKeys, .withoutEscapingSlashes])
            guard data.count <= limit else { throw CloudFailure.exceeded }
            result.append(data)
            changes.removeAll(keepingCapacity: true)
        }
        func add(_ key: String, _ item: Object) throws {
            try Task.checkCancellation()
            let data = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
            let hash = Data(SHA256.hash(data: data))
            hashes[key] = hash
            if checkpoint.hashes[key] == hash && !checkpoint.pending.contains(key) { return }
            let isDocument = item["tool"] as? String == "document"
            if !changes.isEmpty && (changes.count == 48 || isDocument) { try flush() }
            // A v1 document is a single immutable batch. Keep the exact stamp for
            // a byte-identical, still unacknowledged local document, even after relaunch.
            var version = stamp
            if isDocument, checkpoint.pending.contains(key), checkpoint.hashes[key] == hash,
               let prior = checkpoint.versions?[key], prior.writer == checkpoint.writer,
               prior.n > 0, prior.n <= checkpoint.clock {
                version["n"] = prior.n
                retryingDocuments.insert(key)
            }
            changes.append(["key": [id, key], "stamp": version, "value": item])
            checkpoint.pending.insert(key)
            if isDocument { try flush() }
        }
        try add("", header)
        let mapping = try JSONSerialization.data(withJSONObject:checkpoint.aliases ?? [:],options:[.sortedKeys])
        let identity = Data(SHA256.hash(data:mapping))
        let previous = checkpoint.merkle?.aliases == identity ? checkpoint.merkle : nil
        var tree = CloudMerkle(aliases:identity)
        // A newly inserted/split chunk shifts following attachment leaves. Build
        // the fallback index only on a positional miss. Never trust a digest
        // alone: the existing alias, receipt and per-object binding checks apply.
        var positionsByDigest: [Data:Int]?
        func priorLeaf(for digest: Data, at i: Int) throws -> CloudMerkle.Leaf? {
            guard let previous else { return nil }
            if previous.leaves.indices.contains(i), previous.leaves[i].digest == digest { return previous.leaves[i] }
            guard (2...100_000).contains(previous.leaves.count),
                  previous.leaves.indices.contains(i) || positionsByDigest != nil else { return nil }
            if positionsByDigest == nil {
                var positions = [Data:Int]()
                for (index, leaf) in previous.leaves.enumerated() {
                    if index.isMultiple(of: 256) { try Task.checkCancellation() }
                    // Ambiguous digest: let the normal decoder check the chunk.
                    positions[leaf.digest] = positions[leaf.digest] == nil ? index : -1
                }
                positionsByDigest = positions
            }
            guard let index = positionsByDigest?[digest], index >= 0 else { return nil }
            return previous.leaves[index]
        }
        try chunks(board) { data, legacy in
            try Task.checkCancellation()
            let digest = Data(SHA256.hash(data:data))
            let i = tree.leaves.count
            if let leaf = try priorLeaf(for: digest, at: i) {
                if leaf.keys.count <= 100_000,
                   checkpoint.pending.isDisjoint(with:leaf.keys),
                   CloudMerkle.Leaf.bind(digest,leaf.keys,hashes:checkpoint.hashes) == leaf.binding {
                    for key in leaf.keys {
                        guard validKey(key), hashes[key] == nil else { throw CloudFailure.invalid }
                        hashes[key] = checkpoint.hashes[key]
                    }
                    tree.leaves.append(leaf)
                    return leaf.keys.count
                }
            }
            let items = try decodeChunk(data,legacy:legacy)
            var keys = [String]()
            for var item in items {
                guard let local = item["id"] as? String, validKey(local) else { throw CloudFailure.invalid }
                let key = checkpoint.key(for: local, tool: item["tool"] as? String)
                guard validKey(key), hashes[key] == nil else { throw CloudFailure.invalid }
                item["id"] = key
                try add(key, item)
                keys.append(key)
            }
            guard let binding = CloudMerkle.Leaf.bind(digest,keys,hashes:hashes) else { throw CloudFailure.invalid }
            tree.leaves.append(.init(digest:digest,keys:keys,binding:binding))
            return items.count
        }
        tree.finish(reusing:previous)
        checkpoint.merkle = tree
        // Collect only missing keys instead of copying the whole prior key set.
        var removed = [String]()
        for key in checkpoint.hashes.keys where hashes[key] == nil {
            removed.append(key)
        }
        // A deletion that still needs to be replayed may no longer have a prior hash.
        for key in checkpoint.pending where checkpoint.hashes[key] == nil && hashes[key] == nil {
            removed.append(key)
        }
        removed.sort()
        for key in removed {
            if changes.count == 48 { try flush() }
            changes.append(["key": [id, key], "stamp": stamp, "value": NSNull()])
            checkpoint.pending.insert(key)
        }
        if !changes.isEmpty { try flush() }
        if !result.isEmpty {
            if retryingDocuments != checkpoint.pending { checkpoint.clock += 1 }
            if var versions = checkpoint.versions {
                for key in checkpoint.pending where !retryingDocuments.contains(key) {
                    versions[key] = CloudVersion(n: checkpoint.clock, writer: checkpoint.writer, manual: key.isEmpty ? true : nil)
                }
                checkpoint.versions = versions
            }
        }
        checkpoint.hashes = hashes
        return result
    }

    private static func validKey(_ key: String) -> Bool {
        (1...96).contains(key.utf8.count) && key.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validUUID(_ key: String) -> Bool {
        guard let parsed = UUID(uuidString: key) else { return false }
        return parsed.uuid.6 >> 4 == 4 && parsed.uuid.8 >> 6 == 2
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Index legacy immutable packs without retaining their embedded attachment data.
    /// The whole chosen pack is still validated by apply during actual recovery.
    static func boardIDs(inBatch data: Data) throws -> Set<String> {
        struct Header: Decodable {
            struct Change: Decodable { let key: [String] }
            let format: String
            let version: Int
            let changes: [Change]
        }
        let index = try JSONDecoder().decode(Header.self, from: data)
        guard index.format == "miles-write-drive", index.version == 1, index.changes.count <= 48 else {
            throw CloudFailure.invalid
        }
        return try Set(index.changes.map { change in
            guard change.key.count == 2,
                  change.key[0] == "home" || validUUID(change.key[0]),
                  change.key[1].isEmpty || validKey(change.key[1]) else { throw CloudFailure.invalid }
            return change.key[0]
        })
    }

    @discardableResult
    mutating func apply(_ data: Data, only boardID: String? = nil) throws -> Bool {
        let ids = try applyAndIndex(data, only: boardID)
        return boardID.map { ids.contains($0) } ?? !ids.isEmpty
    }

    /// Complete routing for this pack, including tombstones and older versions.
    /// Only the requested board's values are applied; every routing key and
    /// stamp is validated before the caller is allowed to cache membership.
    mutating func applyAndIndex(_ data: Data, only boardID: String?) throws -> Set<String> {
        guard let pack = try JSONSerialization.jsonObject(with: data) as? Object,
              pack["format"] as? String == "miles-write-drive", Self.boolean(pack["version"]) == nil,
              pack["version"] as? Int == 1,
              let edits = pack["changes"] as? [Object], edits.count <= 48 else { throw CloudFailure.invalid }
        var ids = Set<String>()
        for edit in edits {
            guard let key = edit["key"] as? [String], key.count == 2,
                  key[0] == "home" || Self.validUUID(key[0]),
                  key[1].isEmpty || Self.validKey(key[1]),
                  let stamp = edit["stamp"] as? Object, Self.boolean(stamp["n"]) == nil,
                  let revision = stamp["n"] as? Int,
                  (1..<9_007_199_254_740_991).contains(revision),
                  let writer = stamp["writer"] as? String, Self.validUUID(writer) else {
                throw CloudFailure.invalid
            }
            let board = key[0], item = key[1]
            ids.insert(board)
            if let boardID, boardID != board { continue }
            guard !deleted.contains(board) else { continue }
            let value = edit["value"] as? Object
            if item.isEmpty {
                guard value?["uuid"] as? String == board, let title = value?["title"] as? String,
                      title.utf16.count <= 100, Self.boolean(value?["manual"]) != nil, value?["recovery"] == nil,
                      value?["deleted"] == nil || Self.boolean(value?["deleted"]) == true else { throw CloudFailure.invalid }
                if value?["deleted"] as? Bool == true {
                    deleted.insert(board)
                    values[board] = nil
                    continue
                }
            } else if !(edit["value"] is NSNull) && value?["id"] as? String != item {
                throw CloudFailure.invalid
            }
            if let previous = values[board]?[item] {
                let older = (revision, writer) <= (previous.revision, previous.writer)
                if item.isEmpty, let manual = previous.value?["manual"] as? Bool,
                   manual != (value?["manual"] as? Bool) {
                    if manual { continue }
                } else if older { continue }
            }
            values[board, default: [:]][item] = Entry(revision: revision, writer: writer, value: value)
        }
        return ids
    }

    static func portable(_ records: [Object]) throws -> Data {
        guard records.count <= 500_000 else { throw CloudFailure.exceeded }
        func cost(_ item: Object) -> Int {
            let text = (item["text"] as? String)?.utf16.count ?? 0
            let points = (item["points"] as? [Any])?.count ?? 0
            return text + points + (item["shape"] == nil ? 0 : 1024)
        }
        if records.count <= 100_000, records.reduce(0, { $0 + cost($1) }) <= 1_500_000 {
            let file: Object = ["format": "miles-write", "version": 4, "strokes": records]
            let bytes = try JSONSerialization.data(withJSONObject: file, options: .withoutEscapingSlashes)
            if bytes.count <= limit { return bytes }
        }
        var chunks: [Data] = []
        var pending: [Object] = []
        var weight = 0
        func flush() throws {
            if pending.isEmpty { return }
            guard chunks.count < 100_000 else { throw CloudFailure.exceeded }
            chunks.append(try JSONSerialization.data(withJSONObject: pending, options: .withoutEscapingSlashes))
            weight = 0
            pending.removeAll(keepingCapacity: true)
        }
        for item in records {
            let amount = cost(item)
            let document = item["tool"] as? String == "document"
            if document || pending.count == 1024 || amount + weight > 32_000 { try flush() }
            pending.append(item)
            weight += amount
            if document { try flush() }
        }
        try flush()
        let header = try JSONSerialization.data(withJSONObject: ["sizes": chunks.map(\.count)])
        guard header.count <= 1_048_576 else { throw CloudFailure.exceeded }
        var result = Data(("MilesWrite/5\n" + String(format: "%08d", header.count)).utf8)
        result.append(header)
        for chunk in chunks { result.append(chunk) }
        return result
    }

    /// Resolve batches in any order, dropping our own confirmed uploads.
    /// Remote deletion is permanent even if its timestamp precedes a local edit.
    func incoming(_ checkpoint: CloudCheckpoint, cursor: String) throws -> CloudPull {
        var pull = CloudPull(cursor: cursor, deleted: deleted.contains(checkpoint.board), received: [:])
        for (key, entry) in values[checkpoint.board] ?? [:] {
            let stamp = CloudVersion(n: entry.revision, writer: entry.writer, manual: entry.value?["manual"] as? Bool)
            if entry.writer == checkpoint.writer {
                guard entry.revision <= checkpoint.clock else { throw CloudFailure.conflict }
                if checkpoint.pending.contains(key), checkpoint.versions?[key] == stamp {
                    // An interrupted PUT may have succeeded. Never re-send an
                    // attachment already acknowledged with the same bytes.
                    let actual = try entry.value.map { item -> Data in
                        let encoded = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
                        return Data(SHA256.hash(data: encoded))
                    }
                    guard actual == checkpoint.hashes[key] else { throw CloudFailure.conflict }
                    pull.acknowledged.insert(key)
                }
                continue
            }
            // Older versions lack per-record baselines. Require manual
            // reconciliation before accepting external edits to those copies.
            guard let versions = checkpoint.versions else { throw CloudFailure.conflict }
            let hasPending = checkpoint.pending.contains(key)
            if !hasPending && !stamp.wins(over: versions[key]) { continue }
            pull.received[key] = CloudChange(version: stamp, value: entry.value)
        }
        return pull
    }

    var boardIDs: Set<String> { Set(values.keys) }
    var affectedIDs: Set<String> { boardIDs.union(deleted) }

    func copies() throws -> [CloudCopy] {
        try values.keys.sorted().map { try copy(id: $0) }
    }

    func copy(id: String) throws -> CloudCopy {
        guard let entries = values[id] else { throw CloudFailure.invalid }
        let strokes = entries.keys.filter { !$0.isEmpty }.sorted().compactMap { entries[$0]?.value }
        let data = try Self.portable(strokes)
        guard data.count <= Self.limit else { throw CloudFailure.exceeded }
        let fallback = id == "home" ? String(localized: "主页", table: "Sync") : String(localized: "云端画板")
        let title = entries[""]?.value?["title"] as? String ?? ""
        let revision = entries.values.map(\.revision).max() ?? 0
        let versions = entries.mapValues { CloudVersion(n: $0.revision, writer: $0.writer, manual: $0.value?["manual"] as? Bool) }
        return CloudCopy(id: id, title: title.isEmpty ? fallback : title, data: data, revision: revision, versions: versions)
    }
}
