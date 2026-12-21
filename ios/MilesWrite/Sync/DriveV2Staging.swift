import Foundation

/// Explicit portable backups only. V1 remains the authority for normal sync.
/// Each predecessor reserves one successor slot; no mutable head or remote deletes.
struct DriveV2Staging {
    typealias Lab = DriveV2Lab
    enum Failure: LocalizedError {
        case incompatible, invalid, conflict, unavailable, tooLarge
        var errorDescription: String? {
            switch self {
            case .incompatible: return String(localized: "不支持这个 Google Drive 备份格式。", table: "Sync")
            case .invalid: return String(localized: "无法核验 Google Drive 备份。", table: "Sync")
            case .conflict: return String(localized: "另一台设备更新了此备份。请刷新后重试，原笔记已保留。", table: "Sync")
            case .unavailable: return String(localized: "暂时无法连接 Google Drive，请稍后重试。", table: "Sync")
            case .tooLarge: return String(localized: "此备份超过 16 MB。请改用「文件」保存可编辑备份。", table: "Sync")
            }
        }
    }
    struct Pin: Equatable, Codable, Sendable { let id: String; let digest: Data }
    struct Entry: Identifiable, Sendable {
        let pin: Pin
        let book: UUID
        let title: String
        let date: Date
        var id: String { pin.id }
    }

    struct EntryPage { let entries: [Entry]; let next: String? }

    /// The envelope names the *one* create-only slot available to successors. The anchor
    /// has no descriptor. Commit IDs are Drive IDs; packet revisions hash the Lab descriptor.
    struct Link: Codable {
        let wire: Int
        let owner: Data
        let book: UUID
        let successor: String
        let descriptor: Data?
        let files: [String]  // parallel to manifest.chunks; repeated digests share one ID
        // Absent in old wire-2 links and anchors. New commits bind the display
        // title to the same SHA-256 pin as the manifest, including an empty title.
        var title: String? = nil

        func validate(in scope: Lab.Scope, occupied: String) throws -> Lab.Manifest? {
            guard wire == 2 else { throw Failure.incompatible }
            guard owner == scope.owner, book == scope.book, DriveV2Staging.validID(occupied),
                  DriveV2Staging.validID(successor), successor != occupied, files.count <= 64,
                  files.allSatisfy({ DriveV2Staging.validID($0) && $0 != occupied && $0 != successor })
            else { throw Failure.invalid }
            guard let descriptor else {
                guard files.isEmpty, title == nil else { throw Failure.invalid }; return nil
            }
            if let title {
                guard title.utf8.count <= 72, title.utf8.elementsEqual(DriveV2Staging.label(title).utf8)
                else { throw Failure.invalid }
            }
            let manifest = try Lab.Manifest.decode(descriptor, scope: scope)
            guard files.count == manifest.chunks.count else { throw Failure.invalid }
            var byHash: [Data: String] = [:], byFile: [String: Data] = [:]
            for (hash, file) in zip(manifest.chunks, files) {
                if let old = byHash.updateValue(file, forKey: hash), old != file { throw Failure.invalid }
                if let old = byFile.updateValue(hash, forKey: file), old != hash { throw Failure.invalid }
            }
            return manifest
        }
    }

    static let limit = 32 * 1024
    static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
    let drive: CloudDrive
    init(drive: CloudDrive) { self.drive = drive }

    /// Fetch authenticated v2 backups only; discovery does not access or mutate V1.
    /// The per-notebook filter accepts only our canonical UUID, not free-form queries.
    func entries(book: UUID? = nil, count: Int = 30, after: String? = nil) async throws -> EntryPage {
        struct Page: Decodable {
            let incompleteSearch: Bool?
            let nextPageToken: String?
            let files: [Meta]
        }
        let key = book?.uuidString.lowercased()
        var query = "trashed = false and name = '\(Self.commit)'"
        if let key { query += " and appProperties has { key='mwV2Book' and value='\(key)' }" }
        var parameters: [URLQueryItem] = [
            .init(name: "spaces", value: "appDataFolder"),
            .init(name: "q", value: query),
            .init(name: "orderBy", value: "createdTime desc"),
            .init(name: "pageSize", value: String(min(max(1, count), 30))),
            .init(name: "fields", value: "incompleteSearch,nextPageToken,files(\(Self.fields))")
        ]
        if let after {
            guard (1...4096).contains(after.utf8.count) else { throw Failure.invalid }
            parameters.append(.init(name: "pageToken", value: after))
        }
        let url = filesURL.appending(queryItems: parameters)
        let (status, response) = try await request(url)
        guard status == 200 else { throw Failure.unavailable }
        let page = try JSONDecoder().decode(Page.self, from: response)
        guard page.incompleteSearch != true, page.files.count <= 30 else { throw Failure.unavailable }
        let entries = try page.files.map { m in
            guard m.appProperties?["mwV2Wire"] == "2" else { throw Failure.incompatible }
            guard m.valid(kind: Self.commit), let rawBook = m.appProperties?["mwV2Book"],
                  let id = UUID(uuidString: rawBook), book == nil || book == id,
                  let hash = Self.unhex(m.sha256Checksum), let created = m.createdTime,
                  let date = ((try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(created))
                               ?? (try? Date.ISO8601FormatStyle().parse(created)))
            else { throw Failure.invalid }
            let title = m.appProperties?["mwV2Title"] ?? ""
            return Entry(pin: Pin(id: m.id, digest: hash), book: id,
                         title: String(title.prefix(72)), date: date)
        }
        if let next = page.nextPageToken {
            guard next != after, (1...4096).contains(next.utf8.count) else { throw Failure.invalid }
        }
        return EntryPage(entries: entries, next: page.nextPageToken)
    }

    /// Establish a new empty chain only when no completed version is found. A stable
    /// local anchor avoids duplication on retry; simultaneous first writers that
    /// have never shared a parent can produce separate backups, never data loss.
    private func anchor(book: UUID, root: URL) async throws -> Pin {
        struct Plan: Codable {
            let id: String
            let encoded: Data
        }
        let scope = try Lab.Scope(subject: drive.grant.subject, book: book)
        let key = Lab.digest(Data("mw-v2-empty-anchor".utf8))
        let database = try DriveV2Replay(scope: scope, privateRoot: root)
        let data: Data
        if let existing = try database.outbound(key: key, candidate: nil) { data = existing }
        else {
            let ids = try await generate(2)
            let link = Link(wire: 2, owner: scope.owner, book: book, successor: ids[1],
                            descriptor: nil, files: [])
            let value = try encode(Plan(id: ids[0], encoded: encode(link)))
            guard let saved = try database.outbound(key: key, candidate: value) else { throw Failure.invalid }
            data = saved
        }
        let plan = try JSONDecoder().decode(Plan.self, from: data)
        let link = try JSONDecoder().decode(Link.self, from: plan.encoded)
        guard try link.validate(in: scope, occupied: plan.id) == nil else { throw Failure.invalid }
        let metadata = Meta.expected(id: plan.id, kind: Self.anchorKind, bytes: plan.encoded, book: book)
        try await ensure(metadata, bytes: plan.encoded)
        return Pin(id: plan.id, digest: Lab.digest(plan.encoded))
    }

    func backup(_ bytes: Data, book: UUID, title: String, privateRoot: URL) async throws -> Pin {
        guard !bytes.isEmpty, bytes.count <= Lab.maxSize else { throw Failure.tooLarge }
        let scope = try Lab.Scope(subject: drive.grant.subject, book: book)
        let title = Self.label(title)
        var page = try await entries(book: book, count: 1)
        var tokens = Set<String>()
        while page.entries.isEmpty, let token = page.next {
            // Drive can return a short or empty page before the end of the list.
            guard tokens.count < 4, tokens.insert(token).inserted else { throw Failure.unavailable }
            page = try await entries(book: book, count: 1, after: token)
        }
        if let previous = page.entries.first {
            let link = try await readLink(at: previous.pin.id, scope: scope, digest: previous.pin.digest, listedTitle: previous.title)
            guard let descriptor = link.descriptor else { throw Failure.invalid }
            let manifest = try Lab.Manifest.decode(descriptor, scope: scope)
            if link.title == title, manifest.body == Lab.digest(bytes), manifest.length == bytes.count {
                // Do not trust the index or a parent checksum alone for a "backed up" result.
                for (hash, index) in firstOccurrence(manifest.chunks) {
                    try await verifyPart(id: link.files[index], book: book, digest: hash, size: manifest.length(at: index))
                }
                try await authorized()
                return previous.pin
            }
            let packet = try Lab.Packet(snapshot: bytes, scope: scope, parent: Lab.digest(descriptor))
            return try await stage(packet, book: book, parent: previous.pin, title: title, privateRoot: privateRoot)
        }
        let root = try await anchor(book: book, root: privateRoot)
        let packet = try Lab.Packet(snapshot: bytes, scope: scope)
        return try await stage(packet, book: book, parent: root, title: title, privateRoot: privateRoot)
    }

    private func firstOccurrence(_ hashes: [Data]) -> [(Data, Int)] {
        var seen = Set<Data>()
        return hashes.enumerated().compactMap { i, hash in seen.insert(hash).inserted ? (hash, i) : nil }
    }

    private func verifyPart(id: String, book: UUID, digest: Data, size: Int) async throws {
        guard let meta = try await metadata(id: id), meta.valid(kind: Self.part), meta.id == id,
              meta.size == String(size), meta.sha256Checksum == Self.hex(digest),
              meta.appProperties?["mwV2Book"] == book.uuidString.lowercased()
        else { throw Failure.invalid }
    }

    /// Verify all selected remote bytes before the caller decodes a .mwpk and saves a new copy.
    /// No shared local receipts, no partial notebook and no write to Google Drive on restore.
    func restore(_ entry: Entry) async throws -> Data {
        let scope = try Lab.Scope(subject: drive.grant.subject, book: entry.book)
        let link = try await readLink(at: entry.pin.id, scope: scope, digest: entry.pin.digest, listedTitle: entry.title)
        guard let descriptor = link.descriptor else { throw Failure.invalid }
        let manifest = try Lab.Manifest.decode(descriptor, scope: scope)
        var result = Data()
        result.reserveCapacity(manifest.length)
        var seen: [Data: Range<Int>] = [:]
        for (index, hash) in manifest.chunks.enumerated() {
            try Task.checkCancellation()
            let size = manifest.length(at: index)
            let bytes: Data
            if let previous = seen[hash] {
                bytes = result.subdata(in: previous)
            } else {
                let id = link.files[index]
                try await verifyPart(id: id, book: scope.book, digest: hash, size: size)
                let path = filesURL.appending(path: id).appending(queryItems: [.init(name: "alt", value: "media")])
                let (status, data) = try await request(path, responseLimit: size)
                guard status == 200, data.count == size, Lab.digest(data) == hash else { throw Failure.invalid }
                seen[hash] = result.count..<(result.count + size)
                bytes = data
            }
            result.append(bytes)
        }
        try await authorized()
        guard result.count == manifest.length, Lab.digest(result) == manifest.body else { throw Failure.invalid }
        return result
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// Upload an immutable envelope to the one reserved successor ID.
    private func stage(_ packet: Lab.Packet, book: UUID, parent: Pin, title: String, privateRoot: URL) async throws -> Pin {
        guard !drive.notes, Self.validID(parent.id), parent.digest.count == 32 else { throw Failure.invalid }
        try await authorized()
        let scope = try Lab.Scope(subject: drive.grant.subject, book: book)
        let next = try Lab.Manifest.decode(packet.descriptor, scope: scope)
        guard Lab.digest(packet.descriptor) == packet.revision else { throw Failure.invalid }
        let object = try await readLink(at: parent.id, scope: scope, digest: parent.digest)
        let base = try object.validate(in: scope, occupied: parent.id)
        guard next.parent == object.descriptor.map(Lab.digest) else { throw Failure.conflict }

        var inherited = [Data: String]()
        for (hash, file) in zip(base?.chunks ?? [], object.files) { inherited[hash] = file }
        // Pin the plan before the first write. Same task after crash/restart gets the same IDs
        // and bytes. Simultaneous planners converge through the SQLite insert transaction.
        // Fixed-size hashes keep framing unambiguous. A rename must never reuse a
        // pending plan for the same archive + parent under a different title.
        let key = Lab.digest(Data(parent.id.utf8) + parent.digest + packet.revision + Lab.digest(Data(title.utf8)))
        let db = try DriveV2Replay(scope: scope, privateRoot: privateRoot)
        let encoded: Data
        if let saved = try db.outbound(key: key, candidate: nil) {
            encoded = saved
        } else {
            let unique = Set(next.chunks).subtracting(inherited.keys).sorted { $0.lexicographicallyPrecedes($1) }
            let ids = try await generate(unique.count + 1)
            var allocated = inherited
            for (hash, id) in zip(unique, ids) { allocated[hash] = id }
            guard let successor = ids.last else { throw Failure.invalid }
            let files = try next.chunks.map { key -> String in
                guard let id = allocated[key] else { throw Failure.invalid }; return id
            }
            let link = Link(wire: 2, owner: scope.owner, book: book, successor: successor,
                            descriptor: packet.descriptor, files: files, title: title)
            let candidate = try encode(link)
            guard let chosen = try db.outbound(key: key, candidate: candidate) else { throw Failure.invalid }
            encoded = chosen
        }
        let link = try JSONDecoder().decode(Link.self, from: encoded)
        _ = try link.validate(in: scope, occupied: object.successor)
        guard link.title == title, link.descriptor == packet.descriptor, link.successor != parent.id,
              !link.files.contains(parent.id) else { throw Failure.invalid }

        // If another writer won, do not stage more unreferenced files on each retry.
        let linkMeta = Meta.expected(id: object.successor, kind: Self.commit, bytes: encoded, book: book, title: title)
        if let winner = try await metadata(id: object.successor) {
            guard winner.matches(linkMeta) else { throw Failure.conflict }
        }
        var visited = Set<Data>()
        for (hash, file) in zip(next.chunks, link.files) where visited.insert(hash).inserted {
            guard let data = packet.payloads[hash], Lab.digest(data) == hash else { throw Failure.invalid }
            let expected = Meta.expected(id: file, kind: Self.part, bytes: data, book: book)
            if let previous = inherited[hash] {
                guard previous == file, let meta = try await metadata(id: file), meta.matches(expected)
                else { throw Failure.conflict }  // Missing parent data is never silently repaired.
            } else {
                try await ensure(expected, bytes: data)
            }
        }
        // Atomic publication: two children target the exact same provider-generated file ID.
        try await ensure(linkMeta, bytes: encoded)
        let committed = Pin(id: object.successor, digest: Lab.digest(encoded))
        _ = try await readLink(at: committed.id, scope: scope, digest: committed.digest)
        return committed
    }

    private static let commit = "mw-v2-commit"
    private static let anchorKind = "mw-v2-anchor"
    private static let part = "mw-v2-part"
    private static let fields = "id,name,mimeType,size,sha256Checksum,spaces,trashed,appProperties,createdTime"

    /// One NFC/UTF-8 prefix used for appProperties, verified contents and plan identity.
    /// Stop at whole-grapheme boundaries and leave room for the property key.
    static func label(_ title: String) -> String {
        var label = "", used = 0
        for character in title.precomposedStringWithCanonicalMapping {
            let n = String(character).utf8.count
            guard n <= 72 - used else { break }
            label.append(character); used += n
        }
        return label
    }

    private struct Meta: Decodable {
        let id, name, mimeType, size, sha256Checksum: String
        let spaces: [String]
        let trashed: Bool
        let appProperties: [String: String]?
        let createdTime: String?
        static func expected(id: String, kind: String, bytes: Data, book: UUID, title: String? = nil) -> Self {
            var props = ["mwV2Book": book.uuidString.lowercased(), "mwV2Wire": "2"]
            if let title, !title.isEmpty { props["mwV2Title"] = title }
            return Self(id: id, name: kind, mimeType: "application/octet-stream", size: String(bytes.count),
                        sha256Checksum: DriveV2Staging.hex(Lab.digest(bytes)), spaces: ["appDataFolder"],
                        trashed: false, appProperties: props, createdTime: nil)
        }
        func valid(kind: String) -> Bool {
            !trashed && spaces.contains("appDataFolder") && DriveV2Staging.validID(id) &&
                name == kind && mimeType == "application/octet-stream" && appProperties?["mwV2Wire"] == "2"
        }
        func matches(_ other: Self) -> Bool {
            valid(kind: other.name) && id == other.id && size == other.size && sha256Checksum == other.sha256Checksum &&
                appProperties?["mwV2Book"] == other.appProperties?["mwV2Book"] &&
                (other.name != DriveV2Staging.commit || (appProperties?["mwV2Title"] ?? "") == (other.appProperties?["mwV2Title"] ?? ""))
        }
    }
    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private static func unhex(_ value: String) -> Data? {
        let s = Array(value.utf8)
        guard s.count == 64 else { return nil }
        func hexDigit(_ n: UInt8) -> UInt8? {
            if (48...57).contains(n) { return n - 48 }
            if (97...102).contains(n) { return n - 87 }
            return nil
        }
        var result = Data()
        for i in stride(from: 0, to: s.count, by: 2) {
            guard let a = hexDigit(s[i]), let b = hexDigit(s[i + 1]) else { return nil }
            result.append(a << 4 | b)
        }
        return result
    }
    private let filesURL = URL(string: "https://www.googleapis.com/drive/v3/files")!
    static let userState = URL.applicationSupportDirectory.appending(path: "DriveV2Backups", directoryHint: .isDirectory)
    private func metadata(id: String) async throws -> Meta? {
        guard Self.validID(id) else { throw Failure.invalid }
        let url = filesURL.appending(path: id).appending(queryItems: [
            URLQueryItem(name: "fields", value: Self.fields)
        ])
        let (status, bytes) = try await request(url)
        if status == 404 { return nil }
        guard status == 200 else { throw Failure.unavailable }
        return try JSONDecoder().decode(Meta.self, from: bytes)
    }
    private func readLink(at id: String, scope: Lab.Scope, digest: Data, listedTitle: String? = nil) async throws -> Link {
        guard let m = try await metadata(id: id), m.id == id, (m.valid(kind: Self.commit) || m.valid(kind: Self.anchorKind)),
              m.appProperties?["mwV2Book"] == scope.book.uuidString.lowercased(),
              let count = Int(m.size), (1...Self.limit).contains(count),
              m.sha256Checksum == Self.hex(digest) else { throw Failure.incompatible }
        let url = filesURL.appending(path: id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
        let (status, data) = try await request(url, responseLimit: count)
        guard status == 200, data.count == count, Lab.digest(data) == digest else { throw Failure.invalid }
        let link = try JSONDecoder().decode(Link.self, from: data)
        let manifest = try link.validate(in: scope, occupied: id)
        guard (manifest == nil) == (m.name == Self.anchorKind) else { throw Failure.invalid }
        let metadataTitle = m.appProperties?["mwV2Title"] ?? ""
        if let title = link.title, title != metadataTitle { throw Failure.invalid }
        if let listedTitle, listedTitle != metadataTitle { throw Failure.invalid }
        return link
    }
    private func generate(_ count: Int) async throws -> [String] {
        let url = filesURL.appending(path: "generateIds").appending(queryItems: [
            URLQueryItem(name: "count", value: String(count)), URLQueryItem(name: "space", value: "appDataFolder")
        ])
        struct IDs: Decodable { let ids: [String]; let space: String }
        let (status, bytes) = try await request(url)
        guard status == 200 else { throw Failure.unavailable }
        let values = try JSONDecoder().decode(IDs.self, from: bytes)
        guard values.space == "appDataFolder", values.ids.count == count,
              Set(values.ids).count == count, values.ids.allSatisfy(Self.validID) else { throw Failure.invalid }
        return values.ids
    }
    private func ensure(_ expected: Meta, bytes: Data) async throws {
        if let old = try await metadata(id: expected.id) {
            guard old.matches(expected) else { throw Failure.conflict }; return
        }
        let meta: [String: Any] = ["id": expected.id, "name": expected.name, "parents": ["appDataFolder"],
                                   "mimeType": expected.mimeType, "appProperties": expected.appProperties ?? [:]]
        let boundary = "mw-" + UUID().uuidString
        var body = Data(("--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n").utf8)
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append(Data(("\r\n--" + boundary + "\r\nContent-Type: application/octet-stream\r\n\r\n").utf8))
        body.append(bytes)
        body.append(Data(("\r\n--" + boundary + "--\r\n").utf8))
        let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id")!
        let (status, _) = try await request(url, body: body, type: "multipart/related; boundary=" + boundary)
        guard status == 200 || status == 201 || status == 409 else { throw Failure.unavailable }
        // 409 or success alone is not evidence of identical content, especially after timeout.
        guard let actual = try await metadata(id: expected.id) else { throw Failure.unavailable }
        guard actual.matches(expected) else { throw Failure.conflict }
    }
    private func authorized() async throws {
        try Task.checkCancellation()
        guard !drive.notes, !drive.grant.token.isEmpty, drive.grant.expires > Date().timeIntervalSince1970 * 1000,
              await drive.account.acceptsDrive(subject: drive.grant.subject, generation: drive.generation)
        else { throw CloudFailure.identity }
    }
    private func request(_ url: URL, body: Data? = nil, type: String? = nil, responseLimit: Int = DriveV2Staging.limit) async throws -> (Int, Data) {
        try await authorized()
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpShouldHandleCookies = false; req.httpMethod = body == nil ? "GET" : "POST"
        req.setValue("Bearer " + drive.grant.token, forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue(type, forHTTPHeaderField: "Content-Type") }
        // Account session rejects redirects. Endpoints are constants or validated IDs, not remote URLs.
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        let (stream, raw) = try await drive.account.session.bytes(for: req)
        defer { stream.task.cancel() }
        guard let http = raw as? HTTPURLResponse, http.expectedContentLength <= Int64(responseLimit)
        else { throw Failure.invalid }
        var data = Data()
        for try await byte in stream {
            guard data.count < responseLimit else { throw Failure.invalid }
            if data.count.isMultiple(of: 256) { try Task.checkCancellation() }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            data.append(byte)
        }
        try await authorized()
        return (http.statusCode, data)
    }
}
