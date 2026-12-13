import Foundation
import PencilKit
import SwiftUI

struct JournalReleases: Decodable {
    struct Entry: Decodable {
        let id: String
        let text: String
        let traditional: String
        let english: String
        let x, y, width, size: CGFloat
        let color: String
    }
    let newestRelease: String
    let items: [Entry]

    static func read() throws -> JournalReleases {
        guard let url = Bundle.main.url(forResource: "JournalReleases", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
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
            let catalog = try JournalReleases.read()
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

    func activate(_ account: CloudAccount) async {
        if owner != account.subject {
            owner = account.subject
            online = false
            writable = false
            tool = .move
            resetEdits()
            do { try present(JournalReleases.read().local) }
            catch { failure = error.localizedDescription }
            status = "本机更新日志 · 只读"
        }
        guard !owner.isEmpty else { return }
        while !Task.isCancelled && owner == account.subject {
            await refresh(account)
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
        }
    }

    func refresh(_ account: CloudAccount) async {
        let subject = account.subject
        guard !subject.isEmpty, owner == subject, !fetching, !saving,
              past.isEmpty, editing == nil, reading == nil, !marking else { return }
        fetching = true
        defer { fetching = false }
        do {
            let base = online ? content : JournalContent()
            let data = try await account.request("journal?since=\(base.revision)")
            guard !Task.isCancelled, owner == subject, account.subject == subject,
                  past.isEmpty, !saving, editing == nil, reading == nil, !marking else { return }
            let next = try base.applying(data)
            if !online || next.revision != base.revision {
                try present(next)
                resetEdits()
            }
            online = true
            writable = account.isAdmin
            status = writable ? "共享日志 · 管理员可编辑" : "共享日志 · 只读"
        } catch {
            guard owner == subject, account.subject == subject, !Task.isCancelled else { return }
            if past.isEmpty { writable = false }
            status = online ? "同步暂停 · 下次联网重试" : "本机更新日志 · 只读"
        }
    }

    func save(_ account: CloudAccount) async {
        guard writable, account.isAdmin, owner == account.subject,
              !past.isEmpty, !saving, !marking else { return }
        saving = true
        do {
            status = "正在保存"
            let keys = Set(past.map(\.id))
            let data = try await account.request("journal", method: "PATCH", payload: content.patch(keys))
            guard account.subject == owner, account.isAdmin,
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
