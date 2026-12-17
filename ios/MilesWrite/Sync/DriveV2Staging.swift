#if DEBUG
import Foundation

/// Deliberately not called by the app. A developer must provision a staging anchor and pin its
/// ID and digest independently. No V1 checkpoint, mutable head, file listing, delete or UI.
struct DriveV2Staging {
    typealias Lab = DriveV2Lab
    enum Failure: Error { case incompatible, invalid, conflict, unavailable }
    struct Pin: Equatable { let id: String; let digest: Data }

    /// The envelope names the *one* create-only slot available to successors. The anchor
    /// has no descriptor. Commit IDs are Drive IDs; packet revisions hash the Lab descriptor.
    struct Link: Codable {
        let wire: Int
        let owner: Data
        let book: UUID
        let successor: String
        let descriptor: Data?
        let files: [String]  // parallel to manifest.chunks; repeated digests share one ID

        func validate(in scope: Lab.Scope, occupied: String) throws -> Lab.Manifest? {
            guard wire == 2 else { throw Failure.incompatible }
            guard owner == scope.owner, book == scope.book, DriveV2Staging.validID(occupied),
                  DriveV2Staging.validID(successor), successor != occupied, files.count <= 64,
                  files.allSatisfy({ DriveV2Staging.validID($0) && $0 != occupied && $0 != successor })
            else { throw Failure.invalid }
            guard let descriptor else {
                guard files.isEmpty else { throw Failure.invalid }; return nil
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

    /// Commit opaque, caller-supplied test bytes only. No implicit discovery of live notebooks.
    /// A successful return identifies the verified immutable remote link, not a restorable backup.
    func stage(_ packet: Lab.Packet, book: UUID, parent: Pin, privateRoot: URL) async throws -> Pin {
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
        let key = Lab.digest(Data(parent.id.utf8) + parent.digest + packet.revision)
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
                            descriptor: packet.descriptor, files: files)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let candidate = try encoder.encode(link)
            guard let chosen = try db.outbound(key: key, candidate: candidate) else { throw Failure.invalid }
            encoded = chosen
        }
        let link = try JSONDecoder().decode(Link.self, from: encoded)
        _ = try link.validate(in: scope, occupied: object.successor)
        guard link.descriptor == packet.descriptor, link.successor != parent.id,
              !link.files.contains(parent.id) else { throw Failure.invalid }

        // If another writer won, do not stage more unreferenced files on each retry.
        let linkMeta = Meta.expected(id: object.successor, kind: "link", bytes: encoded)
        if let winner = try await metadata(id: object.successor) {
            guard winner.matches(linkMeta) else { throw Failure.conflict }
        }
        var visited = Set<Data>()
        for (hash, file) in zip(next.chunks, link.files) where visited.insert(hash).inserted {
            guard let data = packet.payloads[hash], Lab.digest(data) == hash else { throw Failure.invalid }
            let expected = Meta.expected(id: file, kind: "part", bytes: data)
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

    private struct Meta: Decodable {
        let id, name, mimeType, size, sha256Checksum: String
        let spaces: [String]
        let trashed: Bool
        static func expected(id: String, kind: String, bytes: Data) -> Self {
            Self(id: id, name: "mw-staging-v2-" + kind, mimeType: "application/octet-stream",
                 size: String(bytes.count), sha256Checksum: DriveV2Staging.hex(Lab.digest(bytes)),
                 spaces: ["appDataFolder"], trashed: false)
        }
        func matches(_ other: Self) -> Bool {
            !trashed && spaces.contains("appDataFolder") && id == other.id && name == other.name &&
                mimeType == other.mimeType && size == other.size && sha256Checksum == other.sha256Checksum
        }
    }
    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private let filesURL = URL(string: "https://www.googleapis.com/drive/v3/files")!
    private func metadata(id: String) async throws -> Meta? {
        guard Self.validID(id) else { throw Failure.invalid }
        let url = filesURL.appending(path: id).appending(queryItems: [
            URLQueryItem(name: "fields", value: "id,name,mimeType,size,sha256Checksum,spaces,trashed")
        ])
        let (status, bytes) = try await request(url)
        if status == 404 { return nil }
        guard status == 200 else { throw Failure.unavailable }
        return try JSONDecoder().decode(Meta.self, from: bytes)
    }
    private func readLink(at id: String, scope: Lab.Scope, digest: Data) async throws -> Link {
        guard let m = try await metadata(id: id), m.id == id, m.name == "mw-staging-v2-link",
              m.mimeType == "application/octet-stream", m.spaces.contains("appDataFolder"), !m.trashed,
              let count = Int(m.size), (1...Self.limit).contains(count),
              m.sha256Checksum == Self.hex(digest) else { throw Failure.incompatible }
        let url = filesURL.appending(path: id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
        let (status, data) = try await request(url)
        guard status == 200, data.count == count, Lab.digest(data) == digest else { throw Failure.invalid }
        let link = try JSONDecoder().decode(Link.self, from: data)
        _ = try link.validate(in: scope, occupied: id)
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
                                   "mimeType": expected.mimeType]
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
    private func request(_ url: URL, body: Data? = nil, type: String? = nil) async throws -> (Int, Data) {
        try await authorized()
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpShouldHandleCookies = false; req.httpMethod = body == nil ? "GET" : "POST"
        req.setValue("Bearer " + drive.grant.token, forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue(type, forHTTPHeaderField: "Content-Type") }
        // Account session rejects redirects. Endpoints are constants or validated IDs, not remote URLs.
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        let (stream, raw) = try await drive.account.session.bytes(for: req)
        defer { stream.task.cancel() }
        guard let http = raw as? HTTPURLResponse, http.expectedContentLength <= Int64(Self.limit)
        else { throw Failure.invalid }
        var data = Data()
        for try await byte in stream {
            guard data.count < Self.limit else { throw Failure.invalid }
            if data.count.isMultiple(of: 256) { try Task.checkCancellation() }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            data.append(byte)
        }
        try await authorized()
        return (http.statusCode, data)
    }
}
#endif
