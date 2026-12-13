import Foundation
import PencilKit

struct Board {
    // Keep the original origin for 0.1 notebooks. Expand to the right and down as needed.
    static let size = CGSize(width: 8192, height: 8192)
    static let magnification: ClosedRange<CGFloat> = 0.125...8

    var drawing = PKDrawing()
    var zoom: CGFloat = 1
    var center = CGPoint(x: size.width / 2, y: size.height / 2)
    var blocks: [BoardBlock] = []
    var paper = Paper.dots
    var tools: ToolSettings = ToolSettings()

    func offset(in viewport: CGSize) -> CGPoint {
        func axis(_ point: CGFloat, _ available: CGFloat, _ extent: CGFloat) -> CGFloat {
            min(max(0, extent * zoom - available), max(0, point * zoom - available / 2))
        }
        return CGPoint(x: axis(center.x, viewport.width, Self.size.width),
                       y: axis(center.y, viewport.height, Self.size.height))
    }
}

struct BoardStore {
    let url: URL

    private struct File: Codable {
        let version: Int
        let strokes: Data
        let zoom: CGFloat
        let center: CGPoint
        var blocks: [BoardBlock]?
        var paper: Paper?
        var tools: ToolSettings?
    }

    func load() throws -> Board {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch CocoaError.fileReadNoSuchFile { return Board() }
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> Board {
        let file = try PropertyListDecoder().decode(File.self, from: data)
        guard (1...2).contains(file.version), Board.magnification.contains(file.zoom),
              file.center.x.isFinite, file.center.y.isFinite,
              abs(file.center.x) < 1e8, abs(file.center.y) < 1e8 else { throw CocoaError(.fileReadCorruptFile) }
        let blocks = file.blocks ?? []
        guard Set(blocks.map(\.id)).count == blocks.count, blocks.count <= 10000,
              blocks.allSatisfy(\.valid), file.tools?.valid != false else { throw CocoaError(.fileReadCorruptFile) }
        return Board(drawing: try PKDrawing(data: file.strokes), zoom: file.zoom, center: file.center,
                     blocks: blocks, paper: file.paper ?? .plain, tools: file.tools ?? ToolSettings())
    }

    static func encode(_ board: Board) throws -> Data {
        let file = File(version: 2, strokes: board.drawing.dataRepresentation(), zoom: board.zoom,
                        center: board.center, blocks: board.blocks, paper: board.paper, tools: board.tools)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(file)
    }

    func save(_ board: Board) throws {
        let data = try Self.encode(board)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

struct Notebook: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var filename: String
    var archived = false
    var store: BoardStore {
        BoardStore(url: URL.applicationSupportDirectory.appending(path: filename))
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var books: [Notebook]
    @Published private(set) var current: Notebook
    @Published var problem: String?
    private static let index = URL.applicationSupportDirectory.appending(path: "Library.json")
    private var locked = false

    init() {
        let first = Notebook(id: UUID(), name: String(localized: "画板") + " 1", filename: "Notebook.mwpk")
        current = first
        books = [first]
        do {
            let data = try Data(contentsOf: Self.index)
            let saved = try JSONDecoder().decode([Notebook].self, from: data)
            guard let active = saved.first(where: { !$0.archived }),
                  Set(saved.map(\.id)).count == saved.count,
                  saved.allSatisfy({ $0.filename == "Notebook.mwpk" || $0.filename == $0.id.uuidString + ".mwpk" })
            else { throw CocoaError(.fileReadCorruptFile) }
            books = saved
            current = active
        } catch CocoaError.fileReadNoSuchFile {
            do { try persist(books) } catch { problem = error.localizedDescription }
        } catch {
            problem = "无法读取画板目录，已保留文件。请检查可用空间和文件权限。"
            locked = true
        }
    }

    private func persist(_ next: [Notebook]) throws {
        guard !locked, let active = next.first(where: { !$0.archived }) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: Self.index.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: Self.index, options: [.atomic, .completeFileProtectionUnlessOpen])
        books = next
        current = active
    }

    @discardableResult
    func appendRemote(_ board: Board, title: String) throws -> Notebook {
        try add(board, title: title, activate: false)
    }

    func create(_ board: Board, title: String) throws {
        _ = try add(board, title: title, activate: true)
    }

    private func add(_ board: Board, title: String, activate: Bool) throws -> Notebook {
        let id = UUID()
        let book = Notebook(id: id, name: title.isEmpty ? String(localized: "画板") + " \(books.count + 1)" : String(title.prefix(100)),
                            filename: id.uuidString + ".mwpk")
        try book.store.save(board)
        do { try persist(activate ? [book] + books : books + [book]) }
        catch {
            try? FileManager.default.removeItem(at: book.store.url)
            throw error
        }
        return book
    }

    func open(_ item: Notebook) throws {
        var book = item
        book.archived = false
        try persist([book] + books.filter { $0.id != item.id })
    }

    func archive(_ item: Notebook) throws {
        if books.filter({ !$0.archived }).count == 1 && !item.archived { try create(Board(), title: "") }
        var next = books
        if let i = next.firstIndex(where: { $0.id == item.id }) { next[i].archived.toggle() }
        try persist(next)
    }

    func rename(_ name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var next = books
        if let i = next.firstIndex(where: { $0.id == current.id }) { next[i].name = String(title.prefix(100)) }
        try persist(next)
    }
}
