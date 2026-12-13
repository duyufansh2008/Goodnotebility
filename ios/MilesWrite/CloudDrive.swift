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
            try Task.checkCancellation()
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
                let key = checkpoint.key(for: local, tool: item["tool"] as? String)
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
        if !result.isEmpty {
            checkpoint.clock += 1
            if var versions = checkpoint.versions {
                for key in checkpoint.pending {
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

    @discardableResult
    mutating func apply(_ data: Data, only boardID: String? = nil) throws -> Bool {
        guard let pack = try JSONSerialization.jsonObject(with: data) as? Object,
              pack["format"] as? String == "miles-write-drive", Self.boolean(pack["version"]) == nil,
              pack["version"] as? Int == 1,
              let edits = pack["changes"] as? [Object], edits.count <= 48 else { throw CloudFailure.invalid }
        var relevant = false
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
            if let boardID, boardID != board { continue }
            relevant = true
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
        return relevant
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

    func copies() throws -> [CloudCopy] {
        try values.keys.sorted().map { id in
            let entries = values[id] ?? [:]
            let strokes = entries.keys.filter { !$0.isEmpty }.sorted().compactMap { entries[$0]?.value }
            let data = try Self.portable(strokes)
            guard data.count <= Self.limit else { throw CloudFailure.exceeded }
            let fallback = id == "home" ? String(localized: "主页") : String(localized: "云端画板")
            let title = entries[""]?.value?["title"] as? String ?? ""
            let revision = entries.values.map(\.revision).max() ?? 0
            let versions = entries.mapValues { CloudVersion(n: $0.revision, writer: $0.writer, manual: $0.value?["manual"] as? Bool) }
            return CloudCopy(id: id, title: title.isEmpty ? fallback : title, data: data, revision: revision, versions: versions)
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
    let interactive: Bool
    var notes = false
    private let root = URL(string: "https://www.googleapis.com/drive/v3/files")!

    func transfer(_ url: URL, method: String = "GET", data: Data? = nil,
                          type: String = "application/json", contentSize: Int? = nil,
                          downloadSize: Int = 0, contentRange: String? = nil) async throws -> (Data, HTTPURLResponse) {
        guard !notes || method == "GET", url.scheme == "https", url.host == "www.googleapis.com", url.port == nil,
              url.user == nil, url.password == nil, !grant.token.isEmpty,
              grant.expires > Date().timeIntervalSince1970 * 1000,
              await account.acceptsDrive(subject: grant.subject, generation: generation, notes: notes) else {
            throw CloudFailure.identity
        }
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.httpBody = data
        request.setValue("Bearer " + grant.token, forHTTPHeaderField: "Authorization")
        if data != nil { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        if let contentRange { request.setValue(contentRange, forHTTPHeaderField: "Content-Range") }
        if let contentSize {
            request.setValue("application/json", forHTTPHeaderField: "X-Upload-Content-Type")
            request.setValue(String(contentSize), forHTTPHeaderField: "X-Upload-Content-Length")
        }
        if interactive, method == "GET" {
            await account.driveProgress(String(localized: "正在读取 Drive…"))
        }
        // Bound both network silence and total transfer time. Actual
        // attachment transfers get extra time proportional to payload size.
        request.timeoutInterval = 20
        let bytes = max(downloadSize, data?.count ?? 0)
        let deadline = account.controlTimeout + .seconds(bytes / (96 * 1024))
        let (body, response) = try await CloudTransport.send(request, session: account.session, deadline: deadline)
        try Task.checkCancellation()
        guard await account.acceptsDrive(subject: grant.subject, generation: generation, notes: notes) else { throw CloudFailure.identity }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        switch http.statusCode {
        case 200..<300: break
        case 308 where contentRange != nil: break // Drive Resume Incomplete, never follow as a redirect
        case 410: throw CloudFailure.conflict
        case 408, 429, 500...599: throw CloudFailure.transient
        case 401, 403: throw CloudFailure.service(String(localized: "Google Drive 拒绝访问，请检查授权或可用空间。"))
        default: throw CloudFailure.service(String(localized: "Google Drive 请求失败，请检查授权、存储空间或网络连接"))
        }
        return (body, http)
    }

    private func media(_ url: URL, size: Int, hash: String?) async throws -> Data {
        let digest = hash?.lowercased()
        if let digest, digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) == nil { throw CloudFailure.invalid }
        let owner = SHA256.hash(data: Data(grant.subject.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = URL.cachesDirectory.appending(path: "DriveBatches/" + owner, directoryHint: .isDirectory)
        func checksum(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        if let digest, let stored = try? Data(contentsOf: folder.appending(path: digest), options: .mappedIfSafe),
           stored.count == size, checksum(stored) == digest {
            try Task.checkCancellation()
            guard await account.acceptsDrive(subject: grant.subject, generation: generation, notes: notes) else { throw CloudFailure.identity }
            return stored
        }
        let (data, _) = try await transfer(url, downloadSize: size)
        guard data.count == size else { throw CloudFailure.invalid }
        if let digest {
            guard checksum(data) == digest else { throw CloudFailure.invalid }
            if size >= 96 * 1024 {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: folder.appending(path: digest), options: [.atomic, .completeFileProtectionUnlessOpen])
            }
        }
        return data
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
                let data = try await media(url, size: size, hash: file.sha256Checksum)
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

    private func postFile(name: String, data pack: Data, progress: (@MainActor (Int) -> Void)? = nil) async throws {
        let metadata: [String: Any] = ["name": name, "parents": ["appDataFolder"], "mimeType": "application/json"]
        let description = try JSONSerialization.data(withJSONObject: metadata)
        let data: Data
        if pack.count <= 4 * 1024 * 1024 {
            // Small stroke batches need only one round trip. Use Drive's
            // multipart/related API, not a separate upload session per batch.
            let boundary = "miles-" + UUID().uuidString
            let header = "--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n"
            var body = Data(header.utf8)
            body.append(description)
            body.append(Data(("\r\n" + header).utf8))
            body.append(pack)
            body.append(Data(("\r\n--" + boundary + "--\r\n").utf8))
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id")!
            data = try await transfer(url, method: "POST", data: body, type: "multipart/related; boundary=" + boundary).0
        } else {
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id")!
            let (_, response) = try await transfer(url, method: "POST", data: description, contentSize: pack.count)
            guard let value = response.value(forHTTPHeaderField: "Location"), let destination = URL(string: value),
                  destination.path == "/upload/drive/v3/files" else { throw CloudFailure.invalid }
            // Google requires 256 KiB multiples before the last chunk. A
            // stalled PUT therefore holds at most one MiB and has a short
            // independent deadline. Do not advance on partial acknowledgments.
            var offset = 0
            while true {
                try Task.checkCancellation()
                let end = min(offset + 1024 * 1024, pack.count)
                let range = "bytes \(offset)-\(end - 1)/\(pack.count)"
                let (reply, response) = try await transfer(destination, method: "PUT",
                    data: pack.subdata(in: offset..<end), contentRange: range)
                if end == pack.count {
                    guard response.statusCode != 308 else { throw CloudFailure.transient }
                    data = reply
                    break
                }
                guard response.statusCode == 308,
                      response.value(forHTTPHeaderField: "Range") == "bytes=0-\(end - 1)" else {
                    throw CloudFailure.transient
                }
                offset = end
                await progress?(end * 100 / pack.count)
            }
        }
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = file["id"] as? String, !id.isEmpty else { throw CloudFailure.invalid }
    }

    func upload(_ packs: [Data], progress: (@MainActor (Int) -> Void)? = nil) async throws {
        var uploaded = 0
        do {
            for pack in packs {
                try Task.checkCancellation()
                if interactive {
                    await account.driveProgress(String(localized: "正在同步到 Drive · \(uploaded + 1) / \(packs.count)"))
                }
                let name = "miles-write-v1-" + UUID().uuidString.lowercased() + ".json"
                try await postFile(name: name, data: pack, progress: progress)
                try Task.checkCancellation()
                uploaded += 1
            }
        } catch {
            if error is URLError || error is CancellationError { throw error }
            if let reason = error as? CloudFailure, case .transient = reason { throw reason }
            if uploaded > 0 { throw CloudFailure.service(String(localized: "上传中断，云端可能有未完成的副本。本机画板已保留。")) }
            throw error
        }
    }
}

extension CloudAccount {
    func driveClient(interactive: Bool = true) async throws -> CloudDrive {
        guard inAccountWorkspace, drive else { throw CloudFailure.identity }
        if interactive { driveProgress(String(localized: "正在验证 Drive 授权…")) }
        let data = try await request("drive-token", method: "POST")
        let grant = try JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        guard !subject.isEmpty, grant.subject == subject else { throw CloudFailure.identity }
        guard !grant.token.isEmpty, grant.expires > Date().timeIntervalSince1970 * 1000 else { throw CloudFailure.invalid }
        return CloudDrive(account: self, grant: grant, generation: generation, interactive: interactive)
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

extension CloudDrive {
    /// Check every immutable v1 change since the last verified cursor before
    /// appending. An external edit, deletion, or missing record halts backup.
    func checkedCursor(_ checkpoint: CloudCheckpoint) async throws -> String {
        let incoming = try await changesSince(checkpoint)
        guard !incoming.deleted, incoming.received.isEmpty else { throw CloudFailure.conflict }
        return incoming.cursor
    }

    func changesSince(_ checkpoint: CloudCheckpoint) async throws -> CloudPull {
        var archive = CloudArchive()
        let changes = URL(string: "https://www.googleapis.com/drive/v3/changes")!
        guard var token = checkpoint.cursor else {
            let (data, _) = try await transfer(changes.appending(path: "startPageToken"))
            struct Initial: Decodable { let startPageToken: String? }
            guard let start = try JSONDecoder().decode(Initial.self, from: data).startPageToken,
                  !start.isEmpty else { throw CloudFailure.invalid }
            return CloudPull(cursor: start, deleted: false, received: [:])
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
                guard let size = Int(file.size ?? ""), size > 0, size <= CloudArchive.limit,
                      file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                    throw CloudFailure.exceeded
                }
                let url = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
                let batch = try await media(url, size: size, hash: file.sha256Checksum)
                // A shared changes feed includes every notebook. Do not
                // accumulate other boards or charge them to this board's cap.
                if try archive.apply(batch, only: checkpoint.board) {
                    guard size <= CloudArchive.limit - bytes else { throw CloudFailure.exceeded }
                    bytes += size
                }
            }
            if let next = page.nextPageToken { token = next }
            else if let start = page.newStartPageToken, !start.isEmpty {
                return try archive.incoming(checkpoint, cursor: start)
            }
            else { throw CloudFailure.invalid }
        }
        throw CloudFailure.invalid
    }
}

/// A three-way merge between the last verified local hashes, the current
/// PencilKit export and the winning remote records since our cursor.
struct CloudMerge {
    typealias Object = CloudArchive.Object
    struct Decision: Equatable {
        let receipt: [String: CloudVersion]
        let local: [String: Data]
        let preferRemote: Bool
    }

    private var records: [String: Object] = [:]
    private var order: [String] = []
    private var title: String
    private let pull: CloudPull
    private let base: CloudCheckpoint
    private let local: CloudCheckpoint
    let conflicts: Set<String>

    init(pull: CloudPull, base: CloudCheckpoint, title: String, snapshot: Data) throws {
        guard !pull.deleted, !pull.cursor.isEmpty else { throw CloudFailure.conflict }
        self.pull = pull
        self.base = base
        self.title = title
        var staged = base
        _ = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &staged)
        local = staged
        var divergent = Set<String>()
        for key in staged.pending.intersection(pull.received.keys) {
            let remote = try pull.received[key]?.value.map { item -> Data in
                let bytes = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
                return Data(SHA256.hash(data: bytes))
            }
            if staged.hashes[key] != remote { divergent.insert(key) }
        }
        conflicts = divergent
        try CloudArchive.enumerate(snapshot) { items in
            for var item in items {
                guard let raw = item["id"] as? String else { throw CloudFailure.invalid }
                let key = base.key(for: raw, tool: item["tool"] as? String)
                item["id"] = key
                records[key] = item
                order.append(key)
            }
        }
    }

    func matchesSaved(_ snapshot: Data) throws -> Bool {
        var saved = local
        saved.pending.removeAll()
        return try CloudArchive.delta(title: title, board: snapshot, checkpoint: &saved).isEmpty
    }

    func decision(preferRemote: Bool) -> Decision {
        Decision(receipt: pull.received.mapValues(\.version), local: local.hashes, preferRemote: preferRemote)
    }

    /// Local-only keys remain pending. The persisted cursor, clock and hashes
    /// describe exactly the snapshot installed in the notebook.
    func merged(_ choice: Decision?) throws -> (CloudCopy, Set<String>, Set<String>) {
        if !conflicts.isEmpty {
            guard let choice, choice == decision(preferRemote: choice.preferRemote) else { throw CloudFailure.conflict }
        }
        var pending = local.pending
        var versions = base.versions ?? [:]
        var incoming = Set<String>()
        var next = records
        var keys = order
        var name = title
        var clock = base.clock
        for key in pull.received.keys.sorted() {
            guard let change = pull.received[key] else { continue }
            clock = max(clock, change.version.n)
            versions[key] = change.version
            if conflicts.contains(key) && choice?.preferRemote == false { continue }
            pending.remove(key)
            incoming.insert(key)
            if key.isEmpty {
                guard let raw = change.value?["title"] as? String, raw.utf16.count <= 100 else { throw CloudFailure.invalid }
                name = raw.isEmpty ? (base.board == "home" ? String(localized: "主页") : String(localized: "云端画板")) : raw
            } else {
                if next[key] == nil { keys.append(key) }
                next[key] = change.value
            }
        }
        let data = try CloudArchive.portable(keys.compactMap { next[$0] })
        let copy = CloudCopy(id: base.board, title: name, data: data, revision: clock, versions: versions)
        return (copy, pending, incoming)
    }

    /// Preserve untouched native brush samples rather than re-inking them from
    /// web control points. Ambiguous eraser fragments need a separate copy.
    private func preservingInk(_ converted: PKDrawing, original: PKDrawing, before: [String],
                               after: [String], incoming: Set<String>) throws -> PKDrawing {
        let previous = original.strokes
        let updated = converted.strokes
        if before == after, incoming.isDisjoint(with: before) { return original }
        guard before.count == previous.count, after.count == updated.count else { throw CloudFailure.unmappable }
        let source = Dictionary(uniqueKeysWithValues: zip(before, previous))
        let sorted = after.sorted {
            let order = $0.compare($1, locale: Locale(identifier: "en_US"))
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        let result = zip(sorted, updated).map { key, stroke in
            !incoming.contains(key) ? (source[key] ?? stroke) : stroke
        }
        return PKDrawing(strokes: result)
    }

    @MainActor
    func apply(to original: Board, choice: Decision?) throws -> (Board, String, CloudCheckpoint) {
        let (copy, pending, incoming) = try merged(choice)
        var board = try WebBoard.read(copy.data, viewport: .zero)
        board.zoom = original.zoom
        board.center = original.center
        board.paper = original.paper
        board.tools = original.tools
        board.inkGroups.merge(original.inkGroups) { _, previous in previous }
        func layer(_ record: Object) -> String? {
            guard let tool = record["tool"] as? String, tool == "pencil" || tool == "marker" else { return nil }
            guard let attachment = record["book"] as? Object,
                  let id = attachment["id"] as? String, let page = attachment["page"] as? Int else { return "" }
            return id + "/" + String(page - 1)
        }
        var before = [String: [String]](), after = [String: [String]]()
        for key in order {
            if let value = records[key], let page = layer(value) { before[page, default: []].append(key) }
        }
        try CloudArchive.enumerate(copy.data) { items in
            for value in items {
                if let page = layer(value), let id = value["id"] as? String { after[page, default: []].append(id) }
            }
        }
        let partitioned = try WebBoard.partitionPDFInk(original)
        board.drawing = try preservingInk(board.drawing, original: partitioned.drawing,
                                          before: before[""] ?? [], after: after[""] ?? [], incoming: incoming)
        let existing = Dictionary(uniqueKeysWithValues: partitioned.blocks.map { ($0.id, $0) })
        for i in board.blocks.indices {
            let id = board.blocks[i].id
            guard let previous = existing[id] else { continue }
            var merged = board.blocks[i]
            if !incoming.contains(id) {
                let pages = merged.pageInk
                merged = previous
                merged.pageInk = pages
            }
            if let pages = merged.pageInk {
                for (page, payload) in pages {
                    let key = id + "/" + String(page)
                    if let old = previous.pageInk?[page] {
                        let drawing = try preservingInk(PKDrawing(data: payload), original: PKDrawing(data: old),
                                                        before: before[key] ?? [], after: after[key] ?? [], incoming: incoming)
                        merged.pageInk?[page] = drawing.dataRepresentation()
                    }
                }
            }
            board.blocks[i] = merged
        }
        let normalized = try BoardStore.decode(BoardStore.encode(board))
        let encoded = try WebBoard.export(normalized, visible: .zero)
        var checkpoint = try CloudCheckpoint.linked(copy, native: encoded, cursor: pull.cursor)
        checkpoint.writer = base.writer
        checkpoint.pending = pending
        return (normalized, copy.title, checkpoint)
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

/// Separate from the web board namespace. Only explicit, non-sensitive UI
/// settings may cross devices. Never serialize the full defaults dictionary.
struct DrivePreferences: Codable, Equatable {
    var version = 1
    var appearance: String
    var fingerDrawing: Bool
    var shapes: Bool
    var hover: Bool
    var prediction: Bool
    var lowPower: Bool

    init(defaults: UserDefaults = .standard) {
        appearance = defaults.string(forKey: "writeAppearance") ?? "system"
        fingerDrawing = defaults.bool(forKey: "fingerDrawing")
        shapes = defaults.object(forKey: "shapeAssist") as? Bool ?? true
        hover = defaults.object(forKey: "hover") as? Bool ?? true
        prediction = defaults.object(forKey: "prediction") as? Bool ?? true
        lowPower = defaults.bool(forKey: "lowPower")
    }

    func validate() throws {
        guard version == 1, ["light", "dark", "system"].contains(appearance) else { throw CloudFailure.invalid }
    }

    func install(defaults: UserDefaults = .standard) throws {
        try validate()
        defaults.set(appearance, forKey: "writeAppearance")
        defaults.set(fingerDrawing, forKey: "fingerDrawing")
        defaults.set(shapes, forKey: "shapeAssist")
        defaults.set(hover, forKey: "hover")
        defaults.set(prediction, forKey: "prediction")
        defaults.set(lowPower, forKey: "lowPower")
    }
}

extension CloudDrive {
    private static let preferencesName = "miles-write-ios-preferences-v1.json"

    func uploadPreferences(_ prefs: DrivePreferences) async throws {
        try prefs.validate()
        if interactive { await account.driveProgress(String(localized: "正在同步到 Drive")) }
        try await postFile(name: Self.preferencesName, data: JSONEncoder().encode(prefs))
    }

    func preferences() async throws -> DrivePreferences {
        struct Query: Decodable {
            struct File: Decodable { let id: String; let size: String; let sha256Checksum: String? }
            let files: [File]
            let incompleteSearch: Bool?
        }
        let url = root.appending(queryItems: [
            URLQueryItem(name: "spaces", value: "appDataFolder"),
            URLQueryItem(name: "q", value: "trashed = false and name = '" + Self.preferencesName + "'"),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "pageSize", value: "1"),
            URLQueryItem(name: "fields", value: "incompleteSearch,files(id,size,sha256Checksum)")
        ])
        let (data, _) = try await transfer(url)
        let page = try JSONDecoder().decode(Query.self, from: data)
        guard page.incompleteSearch != true else { throw CloudFailure.invalid }
        guard let file = page.files.first else { throw CloudFailure.service(String(localized: "Drive 中还没有原生版偏好。")) }
        guard file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
              let size = Int(file.size), (1...4096).contains(size) else { throw CloudFailure.invalid }
        let source = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
        let prefs = try await media(source, size: size, hash: file.sha256Checksum)
        let result = try JSONDecoder().decode(DrivePreferences.self, from: prefs)
        try result.validate()
        return result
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
