import Foundation
import PencilKit
import SwiftUI

struct JournalReleases: Decodable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        let tool: String
        let id: String
        let text: String
        let traditional: String
        let english: String
        let x, y, width, size: CGFloat
        let color: String
    }
    let newestRelease: String
    let items: [Entry]
    let format: String?
    let version: Int?
    let publishedAt: Int64?
    static let byteLimit = 2 * 1024 * 1024
    static let cache = URL.applicationSupportDirectory.appending(path: "journal-v1.json")

    static func read() throws -> JournalReleases {
        guard let url = Bundle.main.url(forResource: "JournalReleases", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try validated(Data(contentsOf: url), remote: false)
    }

    // Mirror the public text-only schema and coordinate calculations from shared/releases.ts.
    static func validated(_ data: Data, remote: Bool = true) throws -> Self {
        let fields: Set<String> = ["tool", "id", "x", "y", "width", "text", "size", "color", "traditional", "english"]
        let keys: Set<String> = remote ? ["format", "version", "publishedAt", "newestRelease", "items"] : ["newestRelease", "items"]
        guard data.count <= byteLimit,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], Set(root.keys) == keys,
              let rows = root["items"] as? [[String: Any]], (4...2048).contains(rows.count),
              rows.count.isMultiple(of: 2), rows.allSatisfy({ Set($0.keys) == fields }) else { throw CloudFailure.invalid }
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        if remote {
            guard catalog.format == "miles-write-journal", catalog.version == 1,
                  let stamp = catalog.publishedAt, stamp > 0,
                  stamp <= Int64((Date().timeIntervalSince1970 + 86400) * 1000) else { throw CloudFailure.invalid }
        }
        let prefix = "000000000000000-release-"
        let items = catalog.items
        guard items.count == rows.count, items[0].id == prefix + "title", items[1].id == prefix + "date",
              items[2].id == catalog.newestRelease else { throw CloudFailure.invalid }
        var ids = Set<String>()
        var y: CGFloat = 40
        for (i, item) in items.enumerated() {
            let title = i.isMultiple(of: 2)
            if i >= 2 && title {
                guard item.id.hasPrefix(prefix), item.id.hasSuffix("-title"), item.id.count <= 96,
                      item.id.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil,
                      items[i+1].id == String(item.id.dropLast(5)) + "body" else { throw CloudFailure.invalid }
                y += 16
            }
            let size: CGFloat = i == 0 ? 32 : i == 1 ? 15 : title ? 23 : 17
            guard ids.insert(item.id).inserted, item.tool == "text",
                  item.color == (i == 1 ? "#506580" : "#252831"), item.size == size,
                  item.x == 40, item.width == 544, item.y == y, y < 250_000 else { throw CloudFailure.invalid }
            for value in [item.text, item.traditional, item.english] {
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf16.count <= 4096,
                      !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 }) else { throw CloudFailure.invalid }
            }
            let lines = item.text.components(separatedBy: "\n").reduce(0) {
                $0 + max(1, Int(ceil(CGFloat($1.unicodeScalars.count) * size / 544)))
            }
            y += CGFloat(lines) * size * 1.5 + 10
        }
        return catalog
    }

    func succeeds(_ previous: Self) -> Bool {
        guard (publishedAt ?? 0) > (previous.publishedAt ?? 0), items.count >= previous.items.count else { return false }
        return items.suffix(previous.items.count - 2).map(\.id) == previous.items.dropFirst(2).map(\.id)
    }

    static func best(at file: URL = JournalReleases.cache) throws -> Self {
        let bundle = try read()
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= byteLimit,
              let data = try? Data(contentsOf: file), let disk = try? validated(data), disk.succeeds(bundle) else { return bundle }
        return disk
    }

    func replacingLocal(_ content: JournalContent, shared: Bool) -> JournalContent {
        shared || content.revision != 0 ? content : local
    }

    var translations: [String: Entry] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    var local: JournalContent {
        var content = JournalContent()
        for entry in items {
            content.rows[entry.id] = [
                "id": entry.id, "tool": "text", "x": entry.x, "y": entry.y, "width": entry.width,
                "size": entry.size, "color": entry.color, "text": entry.text
            ]
        }
        return content
    }
}

/// A single strong validator for the fixed, public JSON resource. No identity or payload is sent.
struct JournalPublicTag: Equatable, Sendable {
    let value: String

    init?(_ response: HTTPURLResponse) {
        func directives(_ name: String) -> [String] {
            (response.value(forHTTPHeaderField: name) ?? "").lowercased().split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard !directives("Cache-Control").contains("no-store"),
              directives("Vary").allSatisfy({ $0 == "accept-encoding" }),
              let tag = response.value(forHTTPHeaderField: "ETag") else { return nil }
        let bytes = tag.utf8
        guard (2...256).contains(bytes.count), bytes.first == 34, bytes.last == 34,
              bytes.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) }) else { return nil }
        self.value = tag
    }
}

final class JournalDownload: NSObject, URLSessionTaskDelegate, Sendable {
    private static let endpoint = URL(string: "https://miles.bar/write/journal-v1.json")!

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    enum Reply: Sendable {
        case unchanged(JournalPublicTag)
        case body(JournalReleases, Data, JournalPublicTag?)
    }

    private enum Retry: Error { case unconditional }
    typealias Configuration = @Sendable () -> URLSessionConfiguration

    @MainActor static func fetch(ifCurrent tag: JournalPublicTag?,
                                 configuration: Configuration = { .ephemeral },
                                 canRetry: () -> Bool = { true }) async throws -> Reply {
        let start = ProcessInfo.processInfo.systemUptime
        do { return try await attempt(tag, configuration: configuration(), lifetime: 18) }
        catch Retry.unconditional {
            try Task.checkCancellation()
            guard canRetry() else { throw CancellationError() }
            // Only an ambiguous conditional 304/redirect can reach this path. Retry the
            // original endpoint once, with no tag, within the first check's time allowance.
            let remaining = 18 - (ProcessInfo.processInfo.systemUptime - start)
            guard remaining > 0 else { throw URLError(.timedOut) }
            return try await attempt(nil, configuration: configuration(), lifetime: remaining)
        }
    }

    private static func attempt(_ tag: JournalPublicTag?, configuration config: URLSessionConfiguration,
                                lifetime: TimeInterval) async throws -> Reply {
        try Task.checkCancellation()
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = lifetime
        let session = URLSession(configuration: config, delegate: JournalDownload(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        if let tag {
            request.setValue(tag.value, forHTTPHeaderField: "If-None-Match")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        }
        let (stream, response) = try await session.bytes(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        guard http.url == endpoint else {
            if tag != nil { throw Retry.unconditional }
            throw CloudFailure.invalid
        }
        if http.statusCode == 304, let tag, JournalPublicTag(http) == tag { return .unchanged(tag) }
        if tag != nil, (300..<400).contains(http.statusCode) { throw Retry.unconditional }
        guard http.statusCode == 200,
              http.mimeType?.lowercased() == "application/json",
              http.expectedContentLength <= Int64(JournalReleases.byteLimit) else { throw CloudFailure.invalid }
        var data = Data()
        for try await byte in stream {
            guard data.count < JournalReleases.byteLimit else { throw CloudFailure.invalid }
            data.append(byte)
        }
        try Task.checkCancellation()
        return .body(try JournalReleases.validated(data), data, JournalPublicTag(http))
    }
}

enum JournalLanguage: String, CaseIterable {
    case system = "跟随系统"
    case simplified = "简体中文"
    case traditional = "繁體中文"
    case english = "English"

    var effective: Self {
        guard self == .system else { return self }
        for language in Locale.preferredLanguages {
            let tag = language.lowercased()
            if tag.hasPrefix("en") { return .english }
            if tag.hasPrefix("zh") {
                return ["hant", "-hk", "-mo", "-tw"].contains(where: { tag.contains($0) }) ? .traditional : .simplified
            }
        }
        return .english
    }
}

struct JournalContent {
    typealias Object = [String: Any]
    var rows: [String: Object] = [:]
    private(set) var versions: [String: Int] = [:]
    private(set) var revision = 0

    /// The shared feed includes tombstones. Never re-seed deleted entries by
    /// overlaying a server snapshot on top of the bundled offline edition.
    func applying(_ data: Data) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
              let rev = object["rev"] as? Int, rev >= revision,
              let changes = object["changes"] as? [[Any]], changes.count <= 100_000 else {
            throw CloudFailure.invalid
        }
        var result = self
        var seen = Set<String>()
        for tuple in changes {
            guard tuple.count == 3, let id = tuple[0] as? String,
                  id.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil,
                  seen.insert(id).inserted, let version = tuple[2] as? Int,
                  version > revision, version <= rev else { throw CloudFailure.invalid }
            if tuple[1] is NSNull {
                result.rows[id] = nil
            } else {
                guard let item = tuple[1] as? Object, item["id"] as? String == id,
                      let tool = item["tool"] as? String, ["text", "eraser", "pencil", "marker", "document"].contains(tool)
                else { throw CloudFailure.invalid }
                result.rows[id] = item
            }
            result.versions[id] = version
        }
        result.revision = rev
        return result
    }

    func patch(_ keys: Set<String>) throws -> Data {
        let changes: [[Any]] = keys.sorted().map { id in
            let value: Any = rows[id].map { $0 as Any } ?? NSNull()
            return [id, value, versions[id] ?? 0]
        }
        return try JSONSerialization.data(withJSONObject: ["changes": changes])
    }

    func board(translations: [String: JournalReleases.Entry], language: JournalLanguage) throws -> Board {
        let file: Object = ["format": "miles-write", "version": 4, "strokes": Array(rows.values)]
        let data = try JSONSerialization.data(withJSONObject: file)
        var scene = try WebBoard.read(data, viewport: .zero)
        let selected = language.effective
        for index in scene.blocks.indices {
            let item = scene.blocks[index]
            guard let original = translations[item.id], original.text == item.text else { continue }
            switch selected {
            case .english: scene.blocks[index].text = original.english
            case .traditional: scene.blocks[index].text = original.traditional
            default: break
            }
        }
        scene.blocks.sort { ($0.frame.minY, $0.id) < ($1.frame.minY, $1.id) }
        return scene
    }
}

enum JournalTool: String, CaseIterable {
    case pencil = "铅笔", eraser = "橡皮擦", marker = "荧光笔", text = "文字", move = "平移"
    var instrument: Instrument {
        switch self {
        case .move: return .move
        case .pencil: return .pen
        case .marker: return .marker
        case .eraser: return .eraser
        case .text: return .text
        }
    }
    var webIcon: String {
        switch self {
        case .move: return "select"
        case .pencil: return "pencil"
        case .marker: return "marker"
        case .eraser: return "eraser"
        case .text: return "text"
        }
    }
}

@MainActor
final class JournalModel: ObservableObject {
    private typealias Object = JournalContent.Object
    private struct Edit {
        let id: String
        let before, after: Object?
    }
    private var past = [Edit]()
    private var future = [Edit]()
    private var content = JournalContent()
    private var translations: [String: JournalReleases.Entry] = [:]
    private var owner = ""
    private var online = false
    private var fetching = false
    private var catalog: JournalReleases?
    private struct ProbeScope: Equatable {
        let workspace: String
        let generation: UInt64

        @MainActor init(_ account: CloudAccount) {
            workspace = account.intendedWorkspaceKey
            generation = account.generation
        }
    }
    // Only valid for this open journal and the catalog already accepted below. Never on disk.
    private var publicValidator: (scope: ProbeScope, tag: JournalPublicTag)?
    @Published private(set) var updatingSnapshot = false
    private var lastKey: Int64 = 0
    @Published private(set) var edition = ""
    @Published private(set) var generation = 0
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var writable = false
    @Published private(set) var saving = false
    @Published private(set) var status = "正在读取更新日志"
    @Published var failure: String?
    @Published var tool = JournalTool.move
    @Published var editing: BoardBlock?
    @Published var reading: BoardBlock?
    @Published var language = JournalLanguage.system {
        didSet {
            do { try present(content) } catch { failure = error.localizedDescription }
        }
    }
    @Published var settings = ToolSettings()
    private(set) var board = Board()
    var marking = false

    init() {
        do {
            let catalog = try JournalReleases.best()
            self.catalog = catalog
            edition = catalog.newestRelease
            translations = catalog.translations
            try present(catalog.local)
            status = "本机更新日志 · 只读"
        } catch { failure = error.localizedDescription }
    }

    private func present(_ replacement: JournalContent) throws {
        let rendered = try replacement.board(translations: translations, language: language)
        content = replacement
        board = rendered
        generation += 1
    }

    private func resetEdits() {
        past.removeAll()
        future.removeAll()
        canUndo = false
        canRedo = false
        editing = nil
        reading = nil
    }

    private var canReplaceSnapshot: Bool {
        !saving && past.isEmpty && future.isEmpty && editing == nil && reading == nil && !marking
    }

    func updateSnapshot(_ account: CloudAccount, manual: Bool = false) async {
        guard canReplaceSnapshot, !updatingSnapshot else { return }
        updatingSnapshot = true
        defer { updatingSnapshot = false }
        let scope = ProbeScope(account)
        let previous = publicValidator
        let sent = !manual && previous?.scope == scope ? previous?.tag : nil
        publicValidator = nil // cancellation, failure, or a new scope makes the next attempt unconditional
        do {
            let reply = try await JournalDownload.fetch(ifCurrent: sent, canRetry: {
                self.canReplaceSnapshot && ProbeScope(account) == scope
            })
            try Task.checkCancellation()
            guard canReplaceSnapshot, let catalog, ProbeScope(account) == scope else { return }
            let next: JournalReleases, data: Data, tag: JournalPublicTag?
            switch reply {
            case .unchanged(let matched):
                publicValidator = (scope, matched)
                return
            case .body(let parsed, let bytes, let received):
                (next, data, tag) = (parsed, bytes, received)
            }
            // The first network response may equal the verified disk edition. Never associate a
            // tag with a rollback, edited/malformed feed, or a newer catalog we couldn't install.
            if next.publishedAt == catalog.publishedAt && next.newestRelease == catalog.newestRelease &&
               next.items == catalog.items {
                publicValidator = tag.map { (scope, $0) }
                return
            }
            guard next.succeeds(catalog) else { return }
            // Other windows may have installed a more recent edition during the request.
            let file = JournalReleases.cache
            let disk = try JournalReleases.best(at: file)
            guard next.succeeds(disk) || next.publishedAt == disk.publishedAt && next.items == disk.items else { return }
            let updated = next.items != catalog.items
            let translations = next.translations
            // Shared rows, revision numbers and tombstones always remain authoritative.
            let replacement = next.replacingLocal(content, shared: online)
            let rendered = updated ? try replacement.board(translations: translations, language: language) : nil
            if next.succeeds(disk) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            }
            self.catalog = next
            publicValidator = tag.map { (scope, $0) }
            guard let rendered else { return }
            self.translations = translations
            if !online { edition = next.newestRelease }
            content = replacement
            board = rendered
            generation += 1
        } catch {
            // A malformed or unavailable feed leaves the last validated snapshot intact.
        }
    }

    func activate(_ account: CloudAccount) async {
        if owner != account.journalSubject {
            owner = account.journalSubject
            online = false
            writable = false
            tool = .move
            resetEdits()
            do {
                let local = try catalog ?? JournalReleases.best()
                edition = local.newestRelease
                try present(local.local)
            }
            catch { failure = error.localizedDescription }
            status = "本机更新日志 · 只读"
        }
        guard !owner.isEmpty else { return }
        while !Task.isCancelled && owner == account.journalSubject {
            await refresh(account)
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
        }
    }

    func refresh(_ account: CloudAccount) async {
        let subject = account.journalSubject
        guard !subject.isEmpty, owner == subject, !fetching, canReplaceSnapshot else { return }
        fetching = true
        defer { fetching = false }
        do {
            let base = online ? content : JournalContent()
            let data = try await account.request("journal?since=\(base.revision)")
            guard !Task.isCancelled, owner == subject, account.journalSubject == subject,
                  canReplaceSnapshot else { return }
            let next = try base.applying(data)
            if !online || next.revision != base.revision {
                try present(next)
                resetEdits()
            }
            online = true
            writable = account.isAdmin
            status = writable ? "共享日志 · 管理员可编辑" : "共享日志 · 只读"
        } catch {
            guard owner == subject, account.journalSubject == subject, !Task.isCancelled else { return }
            if past.isEmpty { writable = false }
            status = online ? "同步暂停 · 下次联网重试" : "本机更新日志 · 只读"
        }
    }

    func save(_ account: CloudAccount) async {
        guard writable, account.isAdmin, owner == account.journalSubject,
              !past.isEmpty, !saving, !marking else { return }
        saving = true
        do {
            status = "正在保存"
            let keys = Set(past.map(\.id))
            let data = try await account.request("journal", method: "PATCH", payload: content.patch(keys))
            guard account.journalSubject == owner, account.isAdmin,
                  let result = try JSONSerialization.jsonObject(with: data) as? Object,
                  let changed = result["versions"] as? [[Any]], changed.count == keys.count else {
                throw CloudFailure.invalid
            }
            resetEdits()
            writable = false
            online = false
            saving = false
            await refresh(account)
        } catch {
            saving = false
            failure = error.localizedDescription
            status = "未保存 · 可撤销或重试"
        }
    }

    private func newID() -> String {
        lastKey = max(lastKey + 1, Int64(Date().timeIntervalSince1970 * 1000))
        return String(format: "%015lld-", lastKey) + UUID().uuidString.lowercased()
    }

    func openDocument(at point: CGPoint) {
        guard !saving else { return }
        reading = board.blocks.last(where: { $0.frame.contains(point) && content.rows[$0.id]?["tool"] as? String == "document" })
    }

    func editText(at point: CGPoint) {
        guard writable, !saving else { return }
        if var item = board.blocks.last(where: { $0.frame.contains(point) && content.rows[$0.id]?["tool"] as? String == "text" }),
           let original = content.rows[item.id]?["text"] as? String {
            // Only the authoring string is persisted, never a localized presentation.
            item.text = original
            editing = item
        } else {
            editing = BoardBlock(id: newID(), kind: .text, frame: CGRect(origin: point, size: CGSize(width: 420, height: 80)),
                                 color: settings.textColor ?? "#282828", size: settings.textSize ?? 20)
        }
    }

    func put(_ text: BoardBlock) {
        var value = content.rows[text.id] ?? ["tool": "text", "id": text.id]
        value["text"] = text.text
        value["size"] = text.size
        value["color"] = text.color
        value["width"] = text.frame.width
        value["x"] = text.frame.minX
        value["y"] = text.frame.minY
        if change(text.id, text.text.isEmpty ? nil : value) { editing = nil }
    }

    func add(_ points: [InkSample], tool: JournalTool) {
        guard !points.isEmpty, tool != .text && tool != .move else { return }
        let id = newID()
        let mode = tool == .pencil ? "pencil" : tool == .marker ? "marker" : "eraser"
        let width = tool == .pencil ? settings.pen : tool == .marker ? settings.marker : settings.eraser
        let data: [Object] = points.map { p in
            ["x": p.point.x, "y": p.point.y, "p": min(1, max(0, p.force)), "t": p.time * 1000,
             "alt": min(CGFloat.pi / 2, max(0, p.altitude)), "az": p.azimuth.truncatingRemainder(dividingBy: 2 * .pi),
             "roll": (p.roll + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)]
        }
        var item: Object = ["tool": mode, "id": id, "points": data, "size": width, "angle": settings.angle * .pi / 180]
        if tool != .eraser { item["color"] = tool == .marker ? settings.markerColor : settings.penColor }
        _ = change(id, item)
    }

    private func change(_ id: String, _ value: Object?) -> Bool {
        guard writable, !saving, value != nil || content.rows[id] != nil else { return false }
        let edit = Edit(id: id, before: content.rows[id], after: value)
        if apply(edit, forward: true) {
            past.append(edit)
            future.removeAll()
            canUndo = true
            canRedo = false
            return true
        }
        return false
    }

    private func apply(_ edit: Edit, forward: Bool) -> Bool {
        var next = content
        next.rows[edit.id] = forward ? edit.after : edit.before
        do {
            try present(next)
            status = "共享日志 · 尚未发布"
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    func undo() {
        guard !saving, writable, let edit = past.last, apply(edit, forward: false) else { return }
        future.append(past.removeLast())
        canUndo = !past.isEmpty
        canRedo = true
        if !canUndo { status = "共享日志 · 管理员可编辑" }
    }

    func redo() {
        guard !saving, writable, let edit = future.last, apply(edit, forward: true) else { return }
        past.append(future.removeLast())
        canUndo = true
        canRedo = !future.isEmpty
    }
}
