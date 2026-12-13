import CryptoKit
import Foundation

/// An immutable import, never a write to a board in use by another device.
struct CloudCopy: Identifiable {
    let id: String
    let title: String
    let data: Data
    let revision: Int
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
    static let limit = 256 * 1024 * 1024

    static func packs(title: String, board: Data) throws -> [Data] {
        var checkpoint = CloudCheckpoint()
        return try delta(title: title, board: board, checkpoint: &checkpoint)
    }

    // The portable v5 envelope contains length-delimited arrays (including
    // single-document arrays). Stream these into Drive's independent batches.
    static func enumerate(_ data: Data, consume: ([Object]) throws -> Void) throws {
        let signature = Data("MilesWrite/5\n".utf8)
        guard data.count <= 2_147_483_648 else { throw CloudFailure.exceeded }
        if !data.starts(with: signature) {
            guard data.count <= limit else { throw CloudFailure.exceeded }
            guard let file = try JSONSerialization.jsonObject(with: data) as? Object,
                  file["format"] as? String == "miles-write",
                  (1...4).contains(file["version"] as? Int ?? 0),
                  let records = file["strokes"] as? [Object], records.count <= 100_000 else {
                throw CloudFailure.invalid
            }
            try consume(records)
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
                guard let records = try JSONSerialization.jsonObject(with: data[offset..<(offset + size)]) as? [Object],
                      !records.isEmpty, records.count <= 100_000 else { throw CloudFailure.invalid }
                count += records.count
                guard count <= 500_000 else { throw CloudFailure.exceeded }
                try consume(records)
            }
            offset += size
        }
        guard offset == data.count else { throw CloudFailure.invalid }
    }

    static func delta(title: String, board: Data, checkpoint: inout CloudCheckpoint) throws -> [Data] {
        var next = checkpoint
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
        var hashes: [String: Data] = [:]
        var result: [Data] = []
        func flush() throws {
            let pack: Object = ["format": "miles-write-drive", "version": 1, "changes": changes]
            let data = try JSONSerialization.data(withJSONObject: pack, options: .withoutEscapingSlashes)
            guard data.count <= limit else { throw CloudFailure.exceeded }
            result.append(data)
            changes.removeAll(keepingCapacity: true)
        }
        func add(_ key: String, _ item: Object) throws {
            let data = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
            let hash = Data(SHA256.hash(data: data))
            hashes[key] = hash
            if checkpoint.hashes[key] == hash && !checkpoint.pending.contains(key) { return }
            let isDocument = item["tool"] as? String == "document"
            if !changes.isEmpty && (changes.count == 48 || isDocument) { try flush() }
            changes.append(["key": [id, key], "stamp": stamp, "value": item])
            checkpoint.pending.insert(key)
            if isDocument { try flush() }
        }
        try add("", header)
        try enumerate(board) { items in
            for var item in items {
                guard let local = item["id"] as? String, validKey(local) else { throw CloudFailure.invalid }
                let key = checkpoint.aliases?[local] ?? local
                guard validKey(key), hashes[key] == nil else { throw CloudFailure.invalid }
                item["id"] = key
                try add(key, item)
            }
        }
        // Replay deletions too, including an interrupted insert removed locally since.
        for key in Set(checkpoint.hashes.keys).union(checkpoint.pending).subtracting(hashes.keys).sorted() {
            if changes.count == 48 { try flush() }
            changes.append(["key": [id, key], "stamp": stamp, "value": NSNull()])
            checkpoint.pending.insert(key)
        }
        if !changes.isEmpty { try flush() }
        if !result.isEmpty { checkpoint.clock += 1 }
        checkpoint.hashes = hashes
        return result
    }

    private static func validKey(_ key: String) -> Bool {
        key.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil
    }

    mutating func apply(_ data: Data) throws {
        guard let pack = try JSONSerialization.jsonObject(with: data) as? Object,
              pack["format"] as? String == "miles-write-drive", pack["version"] as? Int == 1,
              let edits = pack["changes"] as? [Object], edits.count <= 48 else { throw CloudFailure.invalid }
        for edit in edits {
            guard let key = edit["key"] as? [String], key.count == 2,
                  key[0] == "home" || UUID(uuidString: key[0]) != nil,
                  key[1].isEmpty || Self.validKey(key[1]),
                  let stamp = edit["stamp"] as? Object, let revision = stamp["n"] as? Int,
                  (1..<9_007_199_254_740_991).contains(revision),
                  let writer = stamp["writer"] as? String, UUID(uuidString: writer) != nil else {
                throw CloudFailure.invalid
            }
            let board = key[0], item = key[1]
            guard !deleted.contains(board) else { continue }
            let value = edit["value"] as? Object
            if item.isEmpty {
                guard value?["uuid"] as? String == board, value?["title"] is String,
                      value?["manual"] is Bool, value?["recovery"] == nil else { throw CloudFailure.invalid }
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
    }

    private static func portable(_ records: [Object]) throws -> Data {
        guard records.count <= 500_000 else { throw CloudFailure.exceeded }
        func cost(_ item: Object) -> Int {
            let text = (item["text"] as? String)?.utf16.count ?? 0
            let points = (item["points"] as? [Any])?.count ?? 0
            return text + points + (item["shape"] == nil ? 0 : 1024)
        }
        if records.count <= 100_000, records.reduce(0, { $0 + cost($1) }) <= 1_500_000 {
            let file: Object = ["format": "miles-write", "version": 4, "strokes": records]
            return try JSONSerialization.data(withJSONObject: file, options: .withoutEscapingSlashes)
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

    func copies() throws -> [CloudCopy] {
        try values.keys.sorted().map { id in
            let entries = values[id] ?? [:]
            let strokes = entries.keys.filter { !$0.isEmpty }.sorted().compactMap { entries[$0]?.value }
            let data = try Self.portable(strokes)
            guard data.count <= Self.limit else { throw CloudFailure.exceeded }
            let fallback = id == "home" ? "主页" : "云端画板"
            let title = entries[""]?.value?["title"] as? String ?? ""
            let revision = entries.values.map(\.revision).max() ?? 0
            return CloudCopy(id: id, title: title.isEmpty ? fallback : title, data: data, revision: revision)
        }
    }
}

struct CloudDrive {
    struct Grant: Decodable {
        let subject: String
        let token: String
        let expires: Double
    }
    let account: CloudAccount
    let grant: Grant
    let generation: UInt64
    private let root = URL(string: "https://www.googleapis.com/drive/v3/files")!

    private func transfer(_ url: URL, method: String = "GET", data: Data? = nil,
                          contentSize: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        guard url.scheme == "https", url.host == "www.googleapis.com", url.port == nil,
              url.user == nil, url.password == nil, !grant.token.isEmpty,
              grant.expires > Date().timeIntervalSince1970 * 1000,
              await account.acceptsDrive(subject: grant.subject, generation: generation) else {
            throw CloudFailure.identity
        }
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.httpBody = data
        request.setValue("Bearer " + grant.token, forHTTPHeaderField: "Authorization")
        if data != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let contentSize {
            request.setValue("application/json", forHTTPHeaderField: "X-Upload-Content-Type")
            request.setValue(String(contentSize), forHTTPHeaderField: "X-Upload-Content-Length")
        }
        let (body, response) = try await account.session.data(for: request)
        try Task.checkCancellation()
        guard await account.acceptsDrive(subject: grant.subject, generation: generation) else { throw CloudFailure.identity }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        switch http.statusCode {
        case 200..<300: break
        case 410: throw CloudFailure.conflict
        case 408, 429, 500...599: throw CloudFailure.transient
        case 401, 403: throw CloudFailure.service("Google Drive 拒绝访问，请检查授权或可用空间。")
        default: throw CloudFailure.service("Google Drive 请求失败，请检查授权、存储空间或网络连接")
        }
        return (body, http)
    }

    func pull() async throws -> [CloudCopy] {
        struct Page: Decodable {
            struct File: Decodable {
                let id: String
                let name: String
                let size: String?
                let sha256Checksum: String?
            }
            let files: [File]
            let nextPageToken: String?
            let incompleteSearch: Bool?
        }
        var token: String?
        var seen = Set<String>()
        var archive = CloudArchive()
        var bytes = 0
        repeat {
            var fields = [
                URLQueryItem(name: "spaces", value: "appDataFolder"),
                URLQueryItem(name: "q", value: "trashed = false and name contains 'miles-write-v1-'"),
                URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name,size,sha256Checksum)"),
                URLQueryItem(name: "pageSize", value: "1000")
            ]
            if let token { fields.append(URLQueryItem(name: "pageToken", value: token)) }
            let (body, _) = try await transfer(root.appending(queryItems: fields))
            let page = try JSONDecoder().decode(Page.self, from: body)
            guard page.incompleteSearch != true else { throw CloudFailure.invalid }
            for file in page.files where file.name.hasPrefix("miles-write-v1-") {
                guard file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
                      let size = Int(file.size ?? ""), size > 0, size <= CloudArchive.limit - bytes else {
                    throw CloudFailure.exceeded
                }
                bytes += size
                let url = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
                let (data, _) = try await transfer(url)
                guard data.count == size else { throw CloudFailure.invalid }
                if let hash = file.sha256Checksum {
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest == hash.lowercased() else { throw CloudFailure.invalid }
                }
                try archive.apply(data)
            }
            token = page.nextPageToken
            if let token, !seen.insert(token).inserted { throw CloudFailure.invalid }
        } while token != nil
        return try archive.copies()
    }

    func push(title: String, board: Data) async throws {
        try await upload(CloudArchive.packs(title: title, board: board))
    }

    func upload(_ packs: [Data]) async throws {
        var uploaded = 0
        do {
            for pack in packs {
                let name = "miles-write-v1-" + UUID().uuidString.lowercased() + ".json"
                let metadata: [String: Any] = ["name": name, "parents": ["appDataFolder"], "mimeType": "application/json"]
                let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id")!
                let (_, response) = try await transfer(url, method: "POST",
                    data: JSONSerialization.data(withJSONObject: metadata), contentSize: pack.count)
                guard let value = response.value(forHTTPHeaderField: "Location"),
                      let destination = URL(string: value), destination.path == "/upload/drive/v3/files" else {
                    throw CloudFailure.invalid
                }
                let (data, _) = try await transfer(destination, method: "PUT", data: pack)
                guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = file["id"] as? String, !id.isEmpty else { throw CloudFailure.invalid }
                uploaded += 1
            }
        } catch {
            if uploaded > 0 { throw CloudFailure.service("上传中断，云端可能有未完成的副本。本机画板已保留。") }
            throw error
        }
    }
}

extension CloudAccount {
    func driveClient() async throws -> CloudDrive {
        guard inAccountWorkspace, drive else { throw CloudFailure.identity }
        let data = try await request("drive-token", method: "POST")
        let grant = try JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        guard !subject.isEmpty, grant.subject == subject else { throw CloudFailure.identity }
        return CloudDrive(account: self, grant: grant, generation: generation)
    }
}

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

extension CloudDrive {
    /// Check every immutable v1 change since the last verified cursor before
    /// appending. An external edit, deletion, or missing record halts backup.
    func checkedCursor(_ checkpoint: CloudCheckpoint) async throws -> String {
        let changes = URL(string: "https://www.googleapis.com/drive/v3/changes")!
        guard var token = checkpoint.cursor else {
            let (data, _) = try await transfer(changes.appending(path: "startPageToken"))
            guard let start = try JSONDecoder().decode([String: String].self, from: data)["startPageToken"],
                  !start.isEmpty else { throw CloudFailure.invalid }
            return start
        }
        struct Page: Decodable {
            struct Change: Decodable {
                struct File: Decodable {
                    let id: String
                    let name: String
                    let size: String?
                    let trashed: Bool?
                    let sha256Checksum: String?
                }
                let removed: Bool?
                let file: File?
            }
            let changes: [Change]
            let nextPageToken: String?
            let newStartPageToken: String?
        }
        var seen = Set<String>()
        var bytes = 0
        while seen.insert(token).inserted {
            let url = changes.appending(queryItems: [
                URLQueryItem(name: "spaces", value: "appDataFolder"),
                URLQueryItem(name: "pageToken", value: token),
                URLQueryItem(name: "fields", value: "nextPageToken,newStartPageToken,changes(removed,file(id,name,size,trashed,sha256Checksum))")
            ])
            let (data, _) = try await transfer(url)
            let page = try JSONDecoder().decode(Page.self, from: data)
            for event in page.changes {
                guard event.removed != true, let file = event.file else { throw CloudFailure.conflict }
                guard file.name.hasPrefix("miles-write-v1-") else { continue }
                guard file.trashed != true else { throw CloudFailure.conflict }
                guard let size = Int(file.size ?? ""), size > 0, size <= CloudArchive.limit - bytes,
                      file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                    throw CloudFailure.exceeded
                }
                let url = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
                let (batch, _) = try await transfer(url)
                guard batch.count == size else { throw CloudFailure.invalid }
                bytes += size
                if let hash = file.sha256Checksum {
                    let digest = SHA256.hash(data: batch).map { String(format: "%02x", $0) }.joined()
                    guard digest == hash.lowercased() else { throw CloudFailure.invalid }
                }
                try checkpoint.checkChanges(batch)
            }
            if let next = page.nextPageToken { token = next }
            else if let start = page.newStartPageToken, !start.isEmpty { return start }
            else { throw CloudFailure.invalid }
        }
        throw CloudFailure.invalid
    }
}
