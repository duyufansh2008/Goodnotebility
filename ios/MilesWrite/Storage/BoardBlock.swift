import Foundation

enum BlockKind: String, Codable {
    case text, sheet, image, pdf, word, presentation, epub, video, recording
}

/// Original browser thumbnails are often the only copy of a rendered office page.
struct DocumentPreviewPage: Codable, Equatable {
    var width: CGFloat
    var height: CGFloat
    var image: Data
    var png: Bool
}

/// The text block owns the complete readable fallback. Folding is window-local.
struct LiveMemoTag: Codable, Equatable {
    var document: String?
    var page: Int?
    var equation: String?
    var table: [[String]]?

    var valid: Bool {
        guard (document == nil) == (page == nil), (document?.utf8.count ?? 0) <= 96,
              (0..<100000).contains(page ?? 0), (equation?.utf8.count ?? 0) <= 2048 else { return false }
        guard let table else { return true }
        return table.count <= 60 && table.allSatisfy { $0.count <= 24 && $0.allSatisfy { $0.utf8.count <= 1024 } }
            && table.joined().reduce(0, { $0 + $1.utf8.count }) <= 12000
    }
}

struct BoardBlock: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var kind: BlockKind
    var title: String = ""
    var frame: CGRect = CGRect(x: 0, y: 0, width: 380, height: 180)
    var rotation: CGFloat = 0
    var text: String = ""
    var rows: [[String]] = []
    var color: String = "#151716"
    var size: CGFloat = 22
    var data: Data? = nil
    var page: Int = 0
    var mode: String = "single"
    var notes: [Int: String] = [:]
    var pageInk: [Int: Data]?
    // Only PDF has a web book anchor. Keep native document markup separate
    // so older PDF import/export code never mistakes office pages for PDFs.
    var documentInk: [Int: Data]?
    var webPages: [DocumentPreviewPage]?
    var webTextDocument: Bool?
    var videoType: String?
    var recording: Recording?
    var numberCells: [Int: Double]? = nil
    var thumbnail: Data? = nil
    // XLSX formulas use the same stable 12-column address space as numberCells.
    // rows always contains the last displayed value for older readers.
    var formulaCells: [Int: String]? = nil
    var chapterNames: [Int: String]? = nil
    var bookmarks: Set<Int>? = nil
    // World sizes, independent of the original PDF crop boxes. Optional for old notebooks.
    var pdfSizes: [CGSize]? = nil
    var exerciseCode: String? = nil
    // Keep the PNG in data for older readers and portable image exports.
    var diagram: TutorDiagram? = nil
    // Keep the portable raster in data. Only PaperKit interprets the optional editable layer.
    var milesPaper: Data?
    var mathArchive: GraphArchive? = nil
    var liveMemo: LiveMemoTag? = nil
    var mathGraph: MathGraph? { mathArchive?.graph }
}

extension BoardBlock {
    var needsNativeArchive: Bool {
        (rotation != 0 && [.sheet, .word, .presentation].contains(kind)) ||
        documentInk?.isEmpty == false || formulaCells?.isEmpty == false || bookmarks?.isEmpty == false
    }

    var supportsMarkup: Bool {
        switch kind {
        case .pdf, .word, .presentation, .epub: return true
        default: return false
        }
    }

    var markupInk: [Int: Data]? {
        get { kind == .pdf ? pageInk : documentInk }
        set {
            if kind == .pdf { pageInk = newValue }
            else if supportsMarkup { documentInk = newValue }
        }
    }

    var valid: Bool {
        guard kind == .recording ? recording?.valid == true && data == nil : recording == nil else { return false }
        if let milesPaper, kind != .image || mathArchive != nil || diagram != nil || data?.isEmpty != false ||
            milesPaper.isEmpty || milesPaper.count > 16 * 1024 * 1024 { return false }
        if mathArchive != nil && (kind != .image || diagram != nil || data?.isEmpty != false) { return false }
        if let diagram, kind != .image || data?.isEmpty != false || !diagram.valid { return false }
        if let liveMemo, kind != .text || !liveMemo.valid || exerciseCode != nil || text.utf16.count > 16000 { return false }
        if let code = exerciseCode, kind != .text || code.utf8.count >= 16_000 { return false }
        if let sizes = pdfSizes {
            guard kind == .pdf, ["single", "double", "flip"].contains(mode),
                  (1...1000).contains(sizes.count), sizes.indices.contains(page),
                  sizes.allSatisfy({ (0.01...32768).contains($0.width) && (0.01...32768).contains($0.height) })
            else { return false }
        }
        let maxWidth: CGFloat = pdfSizes != nil && mode != "single" ? 65548 : 32768
        return id.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil &&
        abs(frame.midX) <= 1e8 && abs(frame.midY) <= 1e8 &&
        (0.01...maxWidth).contains(frame.width) && (0.01...32768).contains(frame.height) &&
        rotation.isFinite && (1...512).contains(size) && page >= 0 && page < 100000 &&
        rows.count <= 10000 && rows.allSatisfy { $0.count <= 256 } &&
        (formulaCells?.allSatisfy { (0..<720).contains($0.key) && $0.value.utf16.count <= 240 } ?? true) &&
        (webPages?.count ?? 0) <= 120 && (numberCells?.count ?? 0) <= 720 &&
        (webPages?.allSatisfy { (0.01...32768).contains($0.width) && (0.01...32768).contains($0.height) &&
            !$0.image.isEmpty && $0.image.count <= 54 * 1024 * 1024 } ?? true) &&
        (data?.count ?? 0) <= 128 * 1024 * 1024
    }
    mutating func center(at point: CGPoint) {
        frame.origin = CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)
    }
}

/// Same top-aligned rows as src/documents/documents.ts pageFrames. Never size a view to the
/// entire document. A page strip is cheap to cache and independent of PDFKit.
struct PDFPageStrip {
    typealias Page = (index: Int, rect: CGRect)
    let pages: [Page]
    private let columns: Int

    init(_ item: BoardBlock) {
        self.init(item, currentRowOnly: false)
    }

    /// A known-page jump needs its own leaf and the surrounding spread, not every
    /// later leaf. Keep the same row geometry and floating-point accumulation as
    /// the full strip, but retain only this row. No cross-document state is cached.
    static func currentPlacement(in item: BoardBlock) -> (page: CGRect, row: CGRect)? {
        let strip = Self(item, currentRowOnly: true)
        guard let leaf = strip.pages.first(where: { $0.index == item.page }),
              let row = strip.row(at: item.page) else { return nil }
        return (leaf.rect, row)
    }

    private init(_ item: BoardBlock, currentRowOnly: Bool) {
        columns = item.mode == "single" ? 1 : 2
        guard item.kind == .pdf, let sizes = item.pdfSizes, sizes.indices.contains(item.page)
        else { pages = []; return }
        let flip = item.mode == "flip"
        let targetRow = item.page - item.page % columns
        let start = flip ? targetRow : 0
        let retainFrom = currentRowOnly ? targetRow : start
        let end = flip || currentRowOnly ? min(sizes.count, targetRow + columns) : sizes.count
        var result = [Page]()
        result.reserveCapacity(end - retainFrom)
        var y = item.frame.minY
        for index in stride(from: start, to: end, by: columns) {
            let left = CGRect(origin: CGPoint(x: item.frame.minX, y: y), size: sizes[index])
            if index >= retainFrom { result.append((index, left)) }
            var height = left.height
            if columns == 2, index + 1 < end {
                let origin = CGPoint(x: left.maxX + (flip ? 2 : 12), y: y)
                let right = CGRect(origin: origin, size: sizes[index + 1])
                if index >= retainFrom { result.append((index + 1, right)) }
                height = max(height, right.height)
            }
            y += height + 16
        }
        pages = result
    }

    func row(at page: Int) -> CGRect? {
        guard let first = pages.first else { return nil }
        let i = page - page % columns - first.index
        guard pages.indices.contains(i) else { return nil }
        if columns == 2, i + 1 < pages.count { return pages[i].rect.union(pages[i + 1].rect) }
        return pages[i].rect
    }

    // Binary search by row start, not page bottom. Heights within a row may differ.
    private func start(_ y: CGFloat) -> Int {
        var low = 0, high = (pages.count + columns - 1) / columns
        while low < high {
            let mid = (low + high) / 2
            if pages[mid * columns].rect.minY > y { high = mid }
            else { low = mid + 1 }
        }
        return max(0, low - 1) * columns
    }

    func visible(in viewport: CGRect) -> [Page] {
        var result = [Page]()
        for page in pages[start(viewport.minY)...] {
            if page.rect.minY > viewport.maxY { break }
            if page.rect.intersects(viewport) { result.append(page) }
        }
        return result
    }

    func hit(_ point: CGPoint) -> Int? {
        pages[start(point.y)...].prefix(columns).first { $0.rect.contains(point) }?.index
    }

    /// A fitted two-page row often puts the exact viewport centre in the gutter.
    /// Count it for reading progress and dwell, never for ink ownership or a tap.
    func readingPage(at point: CGPoint) -> Int? {
        if let owner = hit(point) { return owner }
        let i = start(point.y)
        guard columns == 2, pages.indices.contains(i + 1),
              point.x >= pages[i].rect.maxX, point.x < pages[i + 1].rect.minX,
              point.y >= pages[i].rect.minY, point.y <= max(pages[i].rect.maxY, pages[i + 1].rect.maxY)
        else { return nil }
        return pages[i].index
    }

    func nearest(_ point: CGPoint) -> Int? {
        hit(point) ?? pages.min { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }?.index
    }
}

extension BoardBlock {
    var continuousPDF: Bool { kind == .pdf && pdfSizes != nil && mode != "flip" }
    var focusFrame: CGRect { PDFPageStrip.currentPlacement(in: self)?.row ?? frame }
    var focusCenter: CGPoint {
        let box = focusFrame
        return CGPoint(x: box.midX, y: box.midY)
    }

    var worldToPDF: CGAffineTransform {
        guard rotation != 0 else { return .identity }
        return CGAffineTransform(translationX: frame.midX, y: frame.midY)
            .rotated(by: -rotation).translatedBy(x: -frame.midX, y: -frame.midY)
    }

    func isVisible(in viewport: CGRect?) -> Bool {
        guard let viewport else { return false }
        let local = viewport.applying(worldToPDF)
        if pdfSizes == nil { return frame.intersects(local) }
        return !PDFPageStrip(self).visible(in: local).isEmpty
    }

    mutating func updatePDFFrame() {
        guard let sizes = pdfSizes, sizes.indices.contains(page) else { return }
        let i = mode == "flip" ? page - page % 2 : 0
        var size = sizes[i]
        if mode != "single", i + 1 < sizes.count {
            size.width += sizes[i + 1].width + (mode == "flip" ? 2 : 12)
            size.height = max(size.height, sizes[i + 1].height)
        }
        frame.size = size
    }
}
