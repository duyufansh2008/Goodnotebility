import Foundation
import CryptoKit
import PencilKit

// Opt-in, bounded opening projection. The canonical archive still contains
// every original stroke and every object; no save API accepts ProjectedPages.
enum PagedOpening {
    static let flag = "PagedNotebookOpeningWindow"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: flag) }
    static let budget = 2 * 1024 * 1024
    private static let inkLimit = 768 * 1024
    private struct Slot: Codable { let i: Int; let id: String }
    private struct Manifest: Codable {
        let version: Int
        let first: Int
        let sheets: [UUID]
        let slots: [Slot]
        let ink: Data
    }

    private static func supported(_ item: BoardBlock) -> Bool {
        guard item.webPages == nil, item.recording == nil, item.milesPaper == nil,
              item.documentInk?.isEmpty != false, item.rows.isEmpty else { return false }
        switch item.kind {
        case .text: return item.text.utf8.count <= 8192 && item.data == nil
        case .image: return item.milesPaper == nil && item.mathArchive == nil && item.diagram == nil
        case .pdf: return item.pdfSizes?.count == 1 && item.page == 0 && item.mode == "single"
            && item.pageInk?.isEmpty != false && item.notes.isEmpty
        default: return false
        }
    }

    static func capture(_ board: Board) throws -> Data? {
        guard let pages = board.pages, (24...1024).contains(pages.sheets.count),
              pages.valid, board.blocks.count <= 2048 else { return nil }
        let strokes = board.drawing.strokes
        guard strokes.count <= 32768, strokes.count >= 128 || board.blocks.count >= 24 else { return nil }
        let page = pages.index(board.center.y)
        guard pages.sheets.indices.contains(page) else { return nil } // virtual trailing sheet
        let range = max(0, page-1)...min(pages.sheets.count-1, page+1)
        let area = pages.frame(range.lowerBound).union(pages.frame(range.upperBound))
        var ink = [PKStroke](), points = 0
        for stroke in strokes where stroke.renderBounds.intersects(area) {
            let box = stroke.renderBounds
            guard let sheet = pages.ownedSheetIndex(for: box), range.contains(sheet),
                  ink.count < 384, stroke.path.count <= 8192 - points else { return nil }
            ink.append(stroke)
            points += stroke.path.count
        }
        var slots = [Slot](), bytes = 0
        for (i, b) in board.blocks.enumerated() {
            // Legacy multi-leaf strips can grow far beyond their stored frame.
            // Never enumerate thousands of PDF pages just to create a fast-open hint.
            guard (b.pdfSizes?.count ?? 0) <= 1 else { return nil }
            guard b.canvasBounds.intersects(area) else { continue }
            let cost = (b.data?.count ?? 0) + (b.thumbnail?.count ?? 0)
            guard let sheet = pages.ownedSheetIndex(for: b.canvasBounds), range.contains(sheet),
                  pages.index(b.frame.midY) == sheet,
                  supported(b), slots.count < 16, cost <= budget - bytes else { return nil }
            slots.append(Slot(i: i, id: b.id))
            bytes += cost
        }
        // Empty paper would not tell the reader anything while opening.
        guard !slots.isEmpty || !ink.isEmpty else { return nil }
        let bytesOfInk = try BoardStore.encode(Board(drawing: PKDrawing(strokes: ink)))
        guard bytesOfInk.count <= inkLimit else { return nil }
        let value = Manifest(version: 1, first: range.lowerBound, sheets: pages.sheets[range].map(\.id),
                             slots: slots, ink: bytesOfInk)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        return data.count <= inkLimit + 8192 ? data : nil
    }

    // Just a bounded admission hint. It contains no titles, paths or notebook
    // content. Never probe a legacy archive or a whiteboard on a cache miss.
    struct Ticket: Codable {
        let owner: String
        let checkpoint: UUID
        let file: BoardFileVersion.File
    }
    private static func identity(_ store: BoardStore) -> (key: String, owner: String)? {
        guard let id = store.bookID, !store.practiceLayout else { return nil }
        let owner = SHA256.hash(data: Data((store.url.standardizedFileURL.path + "/" + id.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return ("MWPagedOpeningHint1." + String(id.uuid.0 % 8), owner)
    }
    static func remember(store: BoardStore, checkpoint: UUID, files: BoardStore.JournalFiles) {
        guard let id = identity(store), files.suffix == nil, let file = files.base,
              let data = try? PropertyListEncoder().encode(Ticket(owner: id.owner, checkpoint: checkpoint, file: file))
        else { return }
        UserDefaults.standard.set(data, forKey: id.key)
    }
    static func ticket(store: BoardStore, files: BoardStore.JournalFiles) -> Ticket? {
        guard enabled, let id = identity(store), files.suffix == nil, let file = files.base,
              file.size <= 512 * 1024 * 1024,
              let data = UserDefaults.standard.data(forKey: id.key), data.count <= 2048,
              let ticket = try? PropertyListDecoder().decode(Ticket.self, from: data),
              ticket.owner == id.owner, ticket.file == file else { return nil }
        return ticket
    }

    private struct Envelope: Decodable {
        let version: Int
        let baseline: UUID
        let center: CGPoint
        let zoom: CGFloat
        let pages: NotePages
        let paper: Paper
        let openingPageWindow: Data
    }
    private static let checkpointKey = CodingUserInfoKey(rawValue: "MWPagedOpeningCheckpoint.v1")!

    // Decode the header and selected slots from the SAME root decoder. Asking
    // PropertyListDecoder to decode the entire mapped plist twice creates two
    // independent parser passes even if only a few blocks are instantiated.
    private struct OpeningArchive: Decodable {
        let header: Envelope
        let range: ClosedRange<Int>
        let window: Manifest
        let assets: [String: String]?
        var blocks = [BoardBlock]()
        enum Key: String, CodingKey { case blocks, assets }

        init(from decoder: Decoder) throws {
            let head = try Envelope(from: decoder)
            guard let expected = decoder.userInfo[PagedOpening.checkpointKey] as? UUID,
                  [4, 5].contains(head.version), head.baseline == expected,
                  Board.magnification.contains(head.zoom), head.center.x.isFinite, head.center.y.isFinite,
                  abs(head.center.x) < 1e8, abs(head.center.y) < 1e8,
                  (24...1024).contains(head.pages.sheets.count), head.pages.valid,
                  head.openingPageWindow.count <= PagedOpening.inkLimit + 8192 else { throw DocumentError.invalid }
            let m = try PropertyListDecoder().decode(Manifest.self, from: head.openingPageWindow)
            guard m.version == 1, m.ink.count <= PagedOpening.inkLimit, m.slots.count <= 16,
                  (1...3).contains(m.sheets.count), m.first >= 0,
                  m.first <= head.pages.sheets.count - m.sheets.count else { throw DocumentError.invalid }
            let selected = m.first...(m.first + m.sheets.count - 1)
            guard selected.contains(head.pages.index(head.center.y)),
                  head.pages.sheets[selected].map(\.id) == m.sheets else { throw DocumentError.invalid }
            header = head
            range = selected
            window = m
            let c = try decoder.container(keyedBy: Key.self)
            assets = try c.decodeIfPresent([String: String].self, forKey: .assets)
            guard (assets?.count ?? 0) <= 2048 else { throw DocumentError.invalid }
            if m.slots.isEmpty { return }
            var list = try c.nestedUnkeyedContainer(forKey: .blocks)
            guard let count = list.count, count <= 2048 else { throw DocumentError.invalid }
            for slot in m.slots {
                try Task.checkCancellation()
                guard slot.i >= list.currentIndex, slot.i < count else { throw DocumentError.invalid }
                while list.currentIndex < slot.i { _ = try list.superDecoder() }
                let b = try BoardBlock(from: list.superDecoder())
                guard b.id == slot.id, PagedOpening.supported(b) else { throw DocumentError.invalid }
                blocks.append(b)
            }
        }
    }

    struct CompleteReadBudget {
        private var retries = 2
        mutating func retry(after error: Error) -> Bool {
            guard error is BoardStore.SaveConflict, retries > 0 else { return false }
            retries -= 1
            return true
        }
    }

    /// A revision that moved during decode is not evidence of corruption. But
    /// any error from a stable revision, including missing/corrupt content, is
    /// returned unchanged. The caller still rechecks the receipt at admission.
    static func stableSnapshot<Revision: Equatable, Snapshot>(
        initial: Revision? = nil, observe: () throws -> Revision, read: () throws -> Snapshot
    ) throws -> (Snapshot, Revision) {
        try Task.checkCancellation()
        let revision = try initial ?? observe()
        let candidate = Result(catching: read)
        try Task.checkCancellation()
        guard try observe() == revision else { throw BoardStore.SaveConflict() }
        return (try candidate.get(), revision)
    }

    static func complete(_ store: BoardStore, initial: BoardStore.JournalFiles? = nil) throws -> (Board, BoardStore.JournalFiles) {
        try stableSnapshot(initial: initial, observe: store.journalFiles, read: store.load)
    }

    struct ProjectedPages {
        fileprivate let content: Board
        let range: ClosedRange<Int>
        @MainActor func renderer() -> NoteRenderer? {
            content.pages.map { NoteRenderer(content, pages: $0) }
        }
        var zoom: CGFloat { content.zoom }
        var center: CGPoint { content.center }
    }

    static func read(store: BoardStore, ticket: Ticket, files: BoardStore.JournalFiles) throws -> ProjectedPages {
        // Inode/mtime/size are content provenance, not workspace authority:
        // account copies or migrated notebooks can be hard-linked on disk.
        guard identity(store)?.owner == ticket.owner,
              files.base == ticket.file, files.suffix == nil, try store.journalFiles() == files else {
            throw BoardStore.SaveConflict()
        }
        try Task.checkCancellation()
        let source = try Data(contentsOf: store.url, options: .mappedIfSafe)
        let d = PropertyListDecoder()
        d.userInfo[checkpointKey] = ticket.checkpoint
        let selected = try d.decode(OpeningArchive.self, from: source)
        let head = selected.header, window = selected.window
        var blocks = selected.blocks, remaining = budget
        for i in blocks.indices {
            try Task.checkCancellation()
            if let key = selected.assets?[blocks[i].id] {
                guard blocks[i].kind == .pdf, blocks[i].data == nil else { throw DocumentError.invalid }
                blocks[i].data = try BoardStore.readShared(store.assetFolder, key: key, limit: remaining)
            }
            let cost = (blocks[i].data?.count ?? 0) + (blocks[i].thumbnail?.count ?? 0)
            guard cost <= remaining, blocks[i].valid,
                  let sheet = head.pages.ownedSheetIndex(for: blocks[i].canvasBounds),
                  selected.range.contains(sheet), head.pages.index(blocks[i].frame.midY) == sheet else { throw DocumentError.invalid }
            remaining -= cost
        }
        let ink = try BoardStore.readBackup(window.ink)
        let strokes = ink.drawing.strokes
        guard ink.pages == nil, ink.blocks.isEmpty, strokes.count <= 384,
              !strokes.isEmpty || !blocks.isEmpty else { throw DocumentError.invalid }
        var points = 8192
        for stroke in strokes {
            guard let sheet = head.pages.ownedSheetIndex(for: stroke.renderBounds),
                  selected.range.contains(sheet), stroke.path.count <= points else { throw DocumentError.invalid }
            points -= stroke.path.count
        }
        guard try store.journalFiles() == files else { throw DocumentError.invalid }
        return ProjectedPages(content: Board(drawing: ink.drawing, zoom: head.zoom, center: head.center,
                                             blocks: blocks, paper: head.paper, pages: head.pages), range: selected.range)
    }
}
