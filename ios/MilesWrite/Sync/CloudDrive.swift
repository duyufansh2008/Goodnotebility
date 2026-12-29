import PencilKit
import CryptoKit
import Foundation

/// A bounded session hint. Positive matches still need the actual batch, and
/// a skip is only valid for this Drive file at this exact server digest & size.
struct DriveBatchRoutes {
    struct Key: Hashable {
        let id: String
        let bytes: Int
        let digest: String
        init?(id: String, bytes: Int, digest: String?) {
            guard !id.isEmpty, id.utf8.count <= 256, bytes > 0,
                  let digest, digest.utf8.count == 64 else { return nil }
            let hex = digest.lowercased()
            guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            self.id = id; self.bytes = bytes; self.digest = hex
        }
    }

    private let capacity: Int
    private var keys = [Key]()
    private var next = 0
    private var values = [Key:Set<String>]()
    init(capacity: Int = 512) { self.capacity = min(512, max(1, capacity)) }
    subscript(_ key: Key) -> Set<String>? { values[key] }
    mutating func record(_ ids: Set<String>, for key: Key) {
        guard ids.count <= 48 else { return }
        if values[key] == nil {
            if keys.count < capacity { keys.append(key) }
            else { values.removeValue(forKey: keys[next]); keys[next] = key; next = (next + 1) % capacity }
        }
        values[key] = ids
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

    func refreshedForImport() async throws -> CloudDrive {
        guard notes, grant.expires <= (Date().timeIntervalSince1970 + 60) * 1000 else { return self }
        try Task.checkCancellation()
        guard await account.acceptsDrive(subject: grant.subject, generation: generation, notes: true),
              let renewed = try await account.googleGrant(notes: true),
              renewed.subject == grant.subject,
              await account.acceptsDrive(subject: renewed.subject, generation: generation, notes: true)
        else { throw CloudFailure.identity }
        return CloudDrive(account: account, grant: renewed, generation: generation,
                          interactive: interactive, notes: true)
    }

    private func transfer(_ url: URL, method: String = "GET", data: Data? = nil,
                          type: String = "application/json", contentSize: Int? = nil,
                          downloadSize: Int = 0, contentRange: String? = nil) async throws -> (Data, HTTPURLResponse) {
        // A folder traversal alone can outlive the original authorization.
        let grant = try await refreshedForImport().grant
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
        case 404, 410:
            if contentRange != nil { throw ResumeError.expired }
            if http.statusCode == 410 { throw CloudFailure.conflict }
            throw CloudFailure.invalid
        case 408, 429, 500...599: throw CloudFailure.transient
        case 401, 403: throw CloudFailure.service(String(localized: "Google Drive 拒绝访问，请检查授权或可用空间。", table: "Sync"))
        default: throw CloudFailure.service(String(localized: "Google Drive 请求失败，请检查授权、存储空间或网络连接", table: "Sync"))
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
        try await archive().copies()
    }

    /// Immutable metadata, not proof of payload integrity or current account access.
    struct BatchFile {
        let id: String
        let size: Int
        let sha256Checksum: String?

        init(id: String, reportedSize: String?, sha256Checksum: String?) throws {
            guard let size = Int(reportedSize ?? ""), size > 0, size <= CloudArchive.limit,
                  id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                throw CloudFailure.exceeded
            }
            self.id = id
            self.size = size
            self.sha256Checksum = sha256Checksum
        }
    }

    /// Bounds the metadata index; payloads are fetched one at a time.
    private func batchFiles() async throws -> [BatchFile] {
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
        var files: [BatchFile] = []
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
                guard files.count < 100_000 else { throw CloudFailure.exceeded }
                files.append(try BatchFile(id: file.id, reportedSize: file.size, sha256Checksum: file.sha256Checksum))
            }
            token = page.nextPageToken
            if let token, !seen.insert(token).inserted { throw CloudFailure.invalid }
        } while token != nil
        return files
    }

    private func read(_ file: BatchFile) async throws -> Data {
        let url = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
        return try await media(url, size: file.size, hash: file.sha256Checksum)
    }

    @MainActor private func checkRouteAccess() throws {
        try Task.checkCancellation()
        guard !notes, !grant.subject.isEmpty, !grant.token.isEmpty,
              account.acceptsDrive(subject: grant.subject, generation: generation) else { throw CloudFailure.identity }
    }

    @MainActor private func knownBoards(_ key: DriveBatchRoutes.Key) throws -> Set<String>? {
        try checkRouteAccess()
        return account.driveBatchRoutes[key]
    }

    @MainActor private func rememberBoards(_ ids: Set<String>, for key: DriveBatchRoutes.Key) throws {
        try checkRouteAccess()
        account.driveBatchRoutes.record(ids, for: key)
    }

    /// Use only membership established by a prior authenticated, checksum-
    /// verified read and successful apply. Never infer a receipt or cursor from
    /// membership. Files without checksums follow the original download path.
    private func applyFile(_ file: BatchFile, only board: String?,
                           to archive: inout CloudArchive) async throws -> Bool {
        let key = DriveBatchRoutes.Key(id: file.id, bytes: file.size, digest: file.sha256Checksum)
        if let key, let board, let ids = try await knownBoards(key), !ids.contains(board) { return false }
        let batch = try await read(file)
        try Task.checkCancellation()
        let ids = try archive.applyAndIndex(batch, only: board)
        if let key { try await rememberBoards(ids, for: key) }
        return board.map { ids.contains($0) } ?? !ids.isEmpty
    }

    func archive(only board: String? = nil) async throws -> CloudArchive {
        let files = try await batchFiles()
        return try await archive(only: board, files: files, limit: CloudArchive.limit, indexed: false)
    }

    /// v1 files do not expose notebook IDs as Drive metadata. Scan the
    /// immutable packs once, retaining only references, and restore one
    /// notebook at a time. No change to the uploaded interchange format.
    func recoveryIndex() async throws -> [String: [BatchFile]] {
        var result: [String: [BatchFile]] = [:]
        let files = try await batchFiles()
        // This is a scan budget, not the much smaller per-board memory limit.
        var remaining: Int64 = 4 * 1024 * 1024 * 1024
        for file in files {
            try Task.checkCancellation()
            let size = file.size
            guard Int64(size) <= remaining else { throw CloudFailure.exceeded }
            remaining -= Int64(size)
            let key = DriveBatchRoutes.Key(id: file.id, bytes: file.size, digest: file.sha256Checksum)
            let ids: Set<String>
            if let key, let known = try await knownBoards(key) { ids = known }
            else {
                let bytes = try await read(file)
                // This lightweight discovery decoder is not a validation proof.
                // Do not seed the routing cache from recovery-only metadata.
                ids = try CloudArchive.boardIDs(inBatch: bytes)
            }
            for id in ids { result[id, default: []].append(file) }
        }
        return result
    }

    func recoveryCopy(id: String, files: [BatchFile], limit: Int = CloudArchive.limit) async throws -> CloudCopy? {
        let archive = try await archive(only: id, files: files, limit: limit, indexed: true)
        // A tombstone is authoritative irrespective of listing/order.
        guard archive.boardIDs.contains(id) else { return nil }
        return try archive.copy(id: id)
    }

    private func archive(only board: String?, files: [BatchFile],
                         limit: Int, indexed: Bool) async throws -> CloudArchive {
        var result = CloudArchive()
        var remaining = limit
        for file in files {
            try Task.checkCancellation()
            let size = file.size
            if board == nil || indexed {
                guard size <= remaining else { throw CloudFailure.exceeded }
            }
            if try await applyFile(file, only: board, to: &result) {
                guard size <= remaining else { throw CloudFailure.exceeded }
                remaining -= size
            } else if indexed {
                throw CloudFailure.invalid
            }
        }
        return result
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
            data = try await resumable(pack, metadata: description, progress: progress)
        }
        try Self.requireFileID(data)
    }

    private enum ResumeError: Error { case expired }

    private static func requireFileID(_ data: Data) throws {
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = file["id"] as? String, !id.isEmpty else { throw CloudFailure.invalid }
    }

    static func sessionURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", url.host == "www.googleapis.com",
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.path == "/upload/drive/v3/files", url.query?.isEmpty == false else { return nil }
        return url
    }

    static func received(_ range: String?, total: Int) throws -> Int {
        guard let range else { return 0 }
        guard range.hasPrefix("bytes=0-"), let last = Int(range.dropFirst(8)),
              last >= 0, last < total - 1, range == "bytes=0-\(last)" else { throw CloudFailure.invalid }
        return last + 1
    }

    // Session URLs are short-lived capabilities. Store only under file protection
    // in a non-backed-up cache, scoped by account and the exact serialized batch.
    private func resumable(_ pack: Data, metadata: Data, progress: (@MainActor (Int) -> Void)?) async throws -> Data {
        func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let dir = URL.cachesDirectory.appending(path: "DriveSessions/" + hex(Data(grant.subject.utf8)), directoryHint: .isDirectory)
        let record = dir.appending(path: hex(pack))
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let expiry = Date().addingTimeInterval(-6 * 86400)
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for file in files {
                if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   date < expiry { try? fm.removeItem(at: file) }
            }
        }
        let saved = (try? String(contentsOf: record, encoding: .utf8)).flatMap(Self.sessionURL)
        let start = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id")!
        for attempt in 0...1 {
            do {
                let destination: URL
                var offset = 0
                if attempt == 0, let saved {
                    destination = saved
                    let (body, response) = try await transfer(saved, method: "PUT", data: Data(),
                                                            contentRange: "bytes */\(pack.count)")
                    if response.statusCode != 308 {
                        try Self.requireFileID(body)
                        try? fm.removeItem(at: record)
                        return body
                    }
                    offset = try Self.received(response.value(forHTTPHeaderField: "Range"), total: pack.count)
                    await progress?(offset * 100 / pack.count)
                } else {
                    let (_, response) = try await transfer(start, method: "POST", data: metadata, contentSize: pack.count)
                    guard let value = response.value(forHTTPHeaderField: "Location"), let url = Self.sessionURL(value)
                    else { throw CloudFailure.invalid }
                    destination = url
                    try? Data(value.utf8).write(to: record, options: [.atomic, .completeFileProtection])
                }
                while offset < pack.count {
                    try Task.checkCancellation()
                    let end = min(offset + 1024 * 1024, pack.count)
                    let (reply, response) = try await transfer(destination, method: "PUT",
                        data: pack.subdata(in: offset..<end), contentRange: "bytes \(offset)-\(end - 1)/\(pack.count)")
                    if response.statusCode != 308 {
                        guard end == pack.count else { throw CloudFailure.invalid }
                        try Self.requireFileID(reply)
                        try? fm.removeItem(at: record)
                        return reply
                    }
                    let next = try Self.received(response.value(forHTTPHeaderField: "Range"), total: pack.count)
                    guard next == end else { throw CloudFailure.transient }
                    offset = next
                    await progress?(offset * 100 / pack.count)
                }
            } catch ResumeError.expired {
                try? fm.removeItem(at: record)
            } catch CloudFailure.invalid {
                try? fm.removeItem(at: record)
                throw CloudFailure.invalid
            }
        }
        throw CloudFailure.transient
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
            if uploaded > 0 { throw CloudFailure.service(String(localized: "上传中断，云端可能有未完成的副本。本机画板已保留。", table: "Sync")) }
            throw error
        }
    }
}

extension CloudAccount {
    func driveClient(interactive: Bool = true) async throws -> CloudDrive {
        guard inAccountWorkspace, drive else { throw CloudFailure.identity }
        if interactive { driveProgress(String(localized: "正在验证 Drive 授权…", table: "Sync")) }
        guard let grant = try await googleGrant(notes: false) else { throw CloudFailure.invalid }
        guard !subject.isEmpty, grant.subject == subject else { throw CloudFailure.identity }
        guard !grant.token.isEmpty, grant.expires > Date().timeIntervalSince1970 * 1000 else { throw CloudFailure.invalid }
        return CloudDrive(account: self, grant: grant, generation: generation, interactive: interactive)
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
        let (changes, cursor) = try await changes(after: checkpoint.cursor, only: checkpoint.board)
        return try changes.incoming(checkpoint, cursor: cursor)
    }

    func changes(after cursor: String?, only board: String? = nil) async throws -> (CloudArchive, String) {
        var archive = CloudArchive()
        let changes = URL(string: "https://www.googleapis.com/drive/v3/changes")!
        guard var token = cursor else {
            let (data, _) = try await transfer(changes.appending(path: "startPageToken"))
            struct Initial: Decodable { let startPageToken: String? }
            guard let start = try JSONDecoder().decode(Initial.self, from: data).startPageToken,
                  !start.isEmpty else { throw CloudFailure.invalid }
            return (archive, start)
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
                if file.name == Self.preferencesName { archive.preferencesChanged = true; continue }
                guard file.name.hasPrefix("miles-write-v1-") else { continue }
                guard file.trashed != true else { throw CloudFailure.conflict }
                let batch = try BatchFile(id: file.id, reportedSize: file.size, sha256Checksum: file.sha256Checksum)
                // A shared changes feed includes every notebook. Do not
                // accumulate other boards or charge them to this board's cap.
                if try await applyFile(batch, only: board, to: &archive) {
                    guard batch.size <= CloudArchive.limit - bytes else { throw CloudFailure.exceeded }
                    bytes += batch.size
                }
            }
            if let next = page.nextPageToken { token = next }
            else if let start = page.newStartPageToken, !start.isEmpty {
                return (archive, start)
            }
            else { throw CloudFailure.invalid }
        }
        throw CloudFailure.invalid
    }
}

extension CloudDrive {
    private static let preferencesName = "miles-write-ios-preferences-v1.json"

    func uploadPreferences(_ prefs: DrivePreferences) async throws {
        try prefs.validate()
        if interactive { await account.driveProgress(String(localized: "正在同步到 Drive", table: "Sync")) }
        try await postFile(name: Self.preferencesName, data: JSONEncoder().encode(prefs))
    }

    func preferences() async throws -> DrivePreferences? {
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
        guard let file = page.files.first else { return nil }
        guard file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
              let size = Int(file.size), (1...4096).contains(size) else { throw CloudFailure.invalid }
        let source = root.appending(path: file.id).appending(queryItems: [URLQueryItem(name: "alt", value: "media")])
        let prefs = try await media(source, size: size, hash: file.sha256Checksum)
        let result = try JSONDecoder().decode(DrivePreferences.self, from: prefs)
        try result.validate()
        return result
    }
}

extension CloudDrive {
    struct Backup: Decodable, Identifiable, Hashable {
        let id, name, mimeType: String
        let modifiedTime, size, sha256Checksum: String?
    }

    static let folderType = "application/vnd.google-apps.folder"

    func entries(in id: String, foldersOnly: Bool = false) async throws -> [Backup] {
        guard notes, id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
            throw CloudFailure.invalid
        }
        struct Page: Decodable {
            let files: [Backup]
            let nextPageToken: String?
            let incompleteSearch: Bool?
        }
        var query = "trashed = false and '\(id)' in parents"
        if foldersOnly { query += " and mimeType = '\(Self.folderType)'" }
        var files = [Backup]()
        var next: String?
        var tokens = Set<String>()
        repeat {
            var fields = [
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name,mimeType,size,modifiedTime,sha256Checksum)")
            ]
            if let next { fields.append(URLQueryItem(name: "pageToken", value: next)) }
            let (data, _) = try await transfer(root.appending(queryItems: fields))
            let page = try JSONDecoder().decode(Page.self, from: data)
            guard page.incompleteSearch != true else { throw CloudFailure.transient }
            for file in page.files {
                guard file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                    throw CloudFailure.invalid
                }
                if file.mimeType == Self.folderType || (!foldersOnly && ["pdf", "note"].contains((file.name as NSString).pathExtension.lowercased())) {
                    files.append(file)
                }
            }
            next = page.nextPageToken
            if let next, !tokens.insert(next).inserted { throw CloudFailure.invalid }
        } while next != nil
        return files
    }

    /// A traversal-local location, not persisted in the local notebook format.
    /// Folder IDs distinguish same-named folders without exposing them in the UI.
    struct LocatedBackup: Hashable {
        let file: Backup
        let folderID: String
        let relativePath: [String]
    }

    func backups(in folder: String) async throws -> [LocatedBackup] {
        try await Self.locatedBackups(in: folder) { id in try await entries(in: id) }
    }

    static func locatedBackups(in folder: String,
                               entries: (String) async throws -> [Backup]) async throws -> [LocatedBackup] {
        var folders: [(id: String, relativePath: [String])] = [(folder, [])]
        var files = [LocatedBackup]()
        var seen: Set<String> = [folder]
        while let location = folders.popLast() {
            try Task.checkCancellation()
            let children = try await entries(location.id)
            try Task.checkCancellation()
            for file in children where seen.insert(file.id).inserted {
                if file.mimeType == Self.folderType {
                    folders.append((file.id, location.relativePath + [file.name]))
                } else {
                    files.append(.init(file: file, folderID: location.id, relativePath: location.relativePath))
                }
            }
        }
        return files
    }

    func downloadNote(_ file: Backup) async throws -> Board {
        guard let size = Int(file.size ?? ""), (1...Documents.maxBytes).contains(size),
              let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media") else { throw DocumentError.large }
        let (data, _) = try await transfer(url, downloadSize: size)
        guard data.count == size else { throw CloudFailure.invalid }
        if let hash = file.sha256Checksum {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == hash else { throw CloudFailure.invalid }
        }
        return try Notability.board(data, name: file.name)
    }
}
