import CryptoKit
import Foundation

/// An immutable import, never a write to a board in use by another device.
struct CloudCopy: Identifiable {
    let id: String
    let title: String
    let data: Data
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
        guard board.count <= limit else { throw CloudFailure.exceeded }
        guard let file = try JSONSerialization.jsonObject(with: board) as? Object,
              file["format"] as? String == "miles-write", (1...4).contains(file["version"] as? Int ?? 0),
              let items = file["strokes"] as? [Object], items.count <= 100_000 else {
            throw CloudFailure.invalid
        }
        let id = UUID().uuidString.lowercased()
        var clipped = String(title.prefix(100))
        while clipped.utf16.count > 100 { clipped.removeLast() }
        let header: Object = ["title": clipped, "uuid": id, "manual": true]
        let stamp: Object = ["n": 1, "writer": UUID().uuidString.lowercased()]
        var changes: [Object] = [["key": [id, ""], "stamp": stamp, "value": header]]
        var ids = Set<String>()
        var result: [Data] = []
        func flush() throws {
            let pack: Object = ["format": "miles-write-drive", "version": 1, "changes": changes]
            let data = try JSONSerialization.data(withJSONObject: pack, options: .withoutEscapingSlashes)
            guard data.count <= limit else { throw CloudFailure.exceeded }
            result.append(data)
            changes.removeAll(keepingCapacity: true)
        }
        for item in items {
            guard let key = item["id"] as? String, validKey(key), ids.insert(key).inserted else {
                throw CloudFailure.invalid
            }
            let isDocument = item["tool"] as? String == "document"
            if !changes.isEmpty && (changes.count == 48 || isDocument) { try flush() }
            changes.append(["key": [id, key], "stamp": stamp, "value": item])
            if isDocument { try flush() }
        }
        if !changes.isEmpty { try flush() }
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

    func copies() throws -> [CloudCopy] {
        try values.keys.sorted().map { id in
            let entries = values[id] ?? [:]
            let strokes = entries.keys.filter { !$0.isEmpty }.sorted().compactMap { entries[$0]?.value }
            let file: Object = ["format": "miles-write", "version": 4, "strokes": strokes]
            let data = try JSONSerialization.data(withJSONObject: file, options: .withoutEscapingSlashes)
            guard data.count <= Self.limit else { throw CloudFailure.exceeded }
            let fallback = id == "home" ? "主页" : "云端画板"
            let title = entries[""]?.value?["title"] as? String ?? ""
            return CloudCopy(id: id, title: title.isEmpty ? fallback : title, data: data)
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
    private let root = URL(string: "https://www.googleapis.com/drive/v3/files")!

    private func transfer(_ url: URL, method: String = "GET", data: Data? = nil,
                          contentSize: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        guard url.scheme == "https", url.host == "www.googleapis.com", url.port == nil,
              url.user == nil, url.password == nil, !grant.token.isEmpty,
              grant.expires > Date().timeIntervalSince1970 * 1000, await account.subject == grant.subject else {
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
        guard await account.subject == grant.subject else { throw CloudFailure.identity }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CloudFailure.service("Google Drive 请求失败，请检查授权、存储空间或网络连接")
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
        }
        var token: String?
        var seen = Set<String>()
        var archive = CloudArchive()
        var bytes = 0
        repeat {
            var fields = [
                URLQueryItem(name: "spaces", value: "appDataFolder"),
                URLQueryItem(name: "q", value: "trashed = false and name contains 'miles-write-v1-'"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,size,sha256Checksum)"),
                URLQueryItem(name: "pageSize", value: "1000")
            ]
            if let token { fields.append(URLQueryItem(name: "pageToken", value: token)) }
            let (body, _) = try await transfer(root.appending(queryItems: fields))
            let page = try JSONDecoder().decode(Page.self, from: body)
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
        let packs = try CloudArchive.packs(title: title, board: board)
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
        let data = try await request("drive-token", method: "POST")
        let grant = try JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        guard !subject.isEmpty, grant.subject == subject else { throw CloudFailure.identity }
        return CloudDrive(account: self, grant: grant)
    }
}
