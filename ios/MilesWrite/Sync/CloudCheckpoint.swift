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
            throw CloudFailure.service(String(localized: "请先完成同步，再删除云端画板。"))
        }
        let record: CloudArchive.Object = ["title": "", "uuid": board, "manual": true, "deleted": true]
        let stamp: CloudArchive.Object = ["writer": writer, "n": clock + 1]
        let change: CloudArchive.Object = ["key": [board, ""], "stamp": stamp, "value": record]
        let pack: CloudArchive.Object = ["format": "miles-write-drive", "version": 1, "changes": [change]]
        return try JSONSerialization.data(withJSONObject: pack)
    }
}
