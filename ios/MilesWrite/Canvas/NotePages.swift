import os
import PDFKit
import PencilKit
import SwiftUI

// Only the isolated Debug simulator fixture can suspend the progress callback.
#if DEBUG && targetEnvironment(simulator)
typealias NotebookPDFPageCompletion = @MainActor (Int) async throws -> Void
#else
typealias NotebookPDFPageCompletion = (Int) -> Void
#endif

extension Board {
    static func notebook() -> Board {
        Board(center: .zero, paper: .plain, pages: NotePages())
    }

    static func noteTitle() -> String {
        let date = Date.now.formatted(.dateTime.year().month().day())
        return String(localized: "笔记") + " " + date
    }
}

/// Positions are in paper units, independent of device size and zoom. The
/// trailing writing surface is virtual until the first edit on that sheet.
struct NotePages: Codable, Equatable {
    struct Sheet: Codable, Equatable, Identifiable {
        var id = UUID()
        var pattern = Paper.Pattern.blank
    }
    static let size = CGSize(width: 768, height: 1086)
    static let pitch = size.height + 18
    static let limit = 10_000
    var sheets = [Sheet()]
    var count: Int { min(Self.limit, sheets.count + 1) }
    var valid: Bool {
        (1...Self.limit).contains(sheets.count) && Set(sheets.map(\.id)).count == sheets.count
    }

    func frame(_ i: Int) -> CGRect {
        CGRect(origin: CGPoint(x: 0, y: CGFloat(i) * Self.pitch), size: Self.size)
    }

    func index(_ y: CGFloat) -> Int {
        guard y.isFinite else { return 0 }
        return Int(max(0, min(CGFloat(count - 1), floor((y + 9) / Self.pitch))))
    }

    func pattern(_ i: Int) -> Paper.Pattern {
        sheets.indices.contains(i) ? sheets[i].pattern : sheets.last?.pattern ?? .blank
    }

    func visible(_ rect: CGRect) -> ClosedRange<Int> { index(rect.minY)...index(rect.maxY) }

    /// Physical ownership, not nearest centre: a stroke/object that crosses a
    /// gutter, hangs outside the sheet, or belongs to the reserved blank
    /// writing area must stay in the complete editor.
    func ownedSheetIndex(for rect: CGRect) -> Int? {
        guard !rect.isNull, !rect.isInfinite, !rect.isEmpty,
              rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite else { return nil }
        let sheet = index(rect.midY)
        guard sheets.indices.contains(sheet), frame(sheet).contains(rect) else { return nil }
        return sheet
    }

    /// Partial windows may paint only when they cover every actual sheet in
    /// the viewport. Never paint a missing cold sheet as blank paper or reveal
    /// a neighbour under a new geometry after rotation/Split View.
    func coveredOpeningSheets(in viewport: CGRect, resident: ClosedRange<Int>) -> [Int]? {
        guard !viewport.isNull, !viewport.isInfinite, !viewport.isEmpty,
              viewport.minX.isFinite, viewport.maxX.isFinite, viewport.minY.isFinite, viewport.maxY.isFinite,
              sheets.indices.contains(resident.lowerBound), sheets.indices.contains(resident.upperBound)
        else { return nil }
        let intersecting = visible(viewport).filter { i in
            sheets.indices.contains(i) && frame(i).intersects(viewport)
        }
        guard !intersecting.isEmpty, intersecting.allSatisfy(resident.contains) else { return nil }
        return intersecting
    }

    static func fit(_ size: CGSize) -> CGFloat {
        let landscape = size.width > size.height && size.width >= 820
        let side: CGFloat = size.width > 700 ? 84 : 20
        let width = min(size.width - side * 2, landscape ? size.width * 0.65 : size.width)
        return min(8, max(0.125, width / Self.size.width))
    }

    // An interruption may persist the native stroke before bounded(_:)
    // runs. Use the same starting sheet for an unfinished stroke crossing
    // the reserve boundary. Never reconstruct its path, pressure or mask.
    func inkSheet(_ stroke: PKStroke) -> Int {
        let bounds = stroke.renderBounds
        let fallback = index(bounds.midY)
        // The same stroke can still straddle the edge after the reserve
        // becomes a stored sheet. Keep its owner stable on the next edit.
        let sheet = frame(fallback)
        guard bounds.minY < sheet.minY || bounds.maxY > sheet.maxY,
              stroke.mask == nil, let first = stroke.path.first else { return fallback }
        let start = first.location.applying(stroke.transform)
        let origin = index(start.y)
        return frame(origin).contains(start) ? origin : fallback
    }

    // Count the extra sheet only when the same buckets used by the
    // renderer contain content. Avoid enumerating normal in-bounds ink.
    func pdfPageCount(drawing: PKDrawing, blocks: [BoardBlock], blockIndex: CanvasSpatialIndex? = nil) -> Int {
        let saved = sheets.count
        guard count > saved else { return saved }
        // The mounted editor already has a spatial index for large boards.
        // A detached export always evaluates its own immutable snapshot.
        if let blockIndex {
            if blockIndex.candidates(in: frame(saved)).contains(where: { index(blocks[$0].frame.midY) == saved }) {
                return count
            }
        } else if blocks.contains(where: { index($0.frame.midY) == saved }) { return count }
        let bounds = drawing.bounds
        guard !bounds.isNull, index(bounds.maxY) == saved else { return saved }
        return drawing.strokes.contains(where: { inkSheet($0) == saved }) ? count : saved
    }

    /// Move a whole page in one undo transaction. Resolve ownership before
    /// changing any positions, so drawings cannot move twice on a swap.
    func reordered(_ scene: Board, into updated: [Sheet]) -> Board? {
        var result = scene
        var occupiedReserve = false
        let positions = Dictionary(uniqueKeysWithValues: updated.enumerated().map { ($1.id, $0) })
        func displacement(_ i: Int) -> CGFloat? {
            // A checkpoint can capture ink before PencilKit ends contact and
            // promotes the reserve. It has no ID that a page edit could delete.
            if i == sheets.count {
                occupiedReserve = true
                return CGFloat(updated.count - i) * Self.pitch
            }
            guard sheets.indices.contains(i), let to = positions[sheets[i].id] else { return nil }
            return CGFloat(to - i) * Self.pitch
        }
        result.blocks = scene.blocks.compactMap { item in
            guard let dy = displacement(index(item.frame.midY)) else { return nil }
            var copy = item
            copy.frame = item.frame.offsetBy(dx: 0, dy: dy)
            return copy
        }
        let strokes: [PKStroke] = scene.drawing.strokes.compactMap { stroke in
            guard let dy = displacement(inkSheet(stroke)) else { return nil }
            var copy = stroke
            if dy != 0 { copy.transform = stroke.transform.concatenating(CGAffineTransform(translationX: 0, y: dy)) }
            return copy
        }
        var next = NotePages(sheets: updated)
        if occupiedReserve {
            guard updated.count < Self.limit else { return nil }
            next.sheets.append(Sheet(pattern: pattern(sheets.count)))
        }
        result.pages = next
        result.drawing = PKDrawing(strokes: strokes)
        return result
    }

    /// Map the paper edge into PencilKit's local path before intersecting an
    /// existing eraser mask. Preserve pressure, timestamps, ink and random seed.
    func bounded(_ stroke: PKStroke) -> PKStroke? {
        guard let first = stroke.path.first else { return nil }
        let start = first.location.applying(stroke.transform)
        let page = frame(index(start.y))
        guard page.contains(start) else { return nil }
        if page.contains(stroke.renderBounds) { return stroke }
        var inverse = stroke.transform.inverted()
        let edge = CGPath(rect: page, transform: &inverse)
        let cut = stroke.mask?.cgPath.intersection(edge) ?? edge
        guard !cut.isEmpty else { return nil }
        var result = stroke
        result.mask = UIBezierPath(cgPath: cut)
        return result
    }

    func fitted(_ item: BoardBlock) -> BoardBlock {
        var copy = item
        let page = frame(index(item.frame.midY))
        let rotation = CGAffineTransform(rotationAngle: item.rotation)
        // PDFPageStrip adds a fixed gutter after scaling individual leaves.
        // Subtract its projections before computing a uniform page scale.
        let sizes = item.pdfSizes
        if sizes != nil { copy.updatePDFFrame() }
        let hasPair = item.mode != "single" && item.page - item.page % 2 + 1 < (sizes?.count ?? 0)
        let gap: CGFloat = hasPair ? (item.mode == "flip" ? 2 : 12) : 0
        let flexible = CGRect(x: 0, y: 0, width: max(0, copy.frame.width - gap), height: copy.frame.height)
            .applying(rotation).standardized.size
        let availableWidth = page.width - abs(rotation.a) * gap
        let availableHeight = page.height - abs(rotation.b) * gap
        let ratio = min(1, availableWidth / max(0.01, flexible.width), availableHeight / max(0.01, flexible.height))
        if ratio < 1, let sizes {
            copy.pdfSizes = sizes.map { CGSize(width: $0.width * ratio, height: $0.height * ratio) }
            copy.updatePDFFrame()
        } else if ratio < 1 {
            copy.frame.size = CGSize(width: item.frame.width * ratio, height: item.frame.height * ratio)
            if item.kind == .text { copy.size = max(1, item.size * ratio) }
        }
        let rotated = CGRect(origin: .zero, size: copy.frame.size).applying(rotation).standardized.size
        let x = rotated.width / 2, y = rotated.height / 2
        copy.center(at: CGPoint(x: min(page.maxX - x, max(page.minX + x, item.frame.midX)),
                                y: min(page.maxY - y, max(page.minY + y, item.frame.midY))))
        return copy
    }

    // Preserve the original bytes even when a one-page import is sized to match the note.
    static func singleImportPage(_ item: BoardBlock) -> BoardBlock {
        var copy = item
        let size = Documents.fit(item.frame.size, in: Self.size)
        copy.frame = CGRect(origin: .zero, size: size)
        copy.pdfSizes = [size]
        return copy
    }

    /// Split source pages off the main thread. Each block keeps PDF bytes so
    /// the existing tile renderer, reader, search and document tools still work.
    static func splitPDF(_ item: BoardBlock) throws -> [BoardBlock] {
        let pdf = try Documents.document(item.data)
        // Never copy protected content or silently insert the complete
        // handout when a caller explicitly requests separate pages.
        guard Documents.permitsPDFPageInsertion(pdf) else { throw DocumentError.pdfPageInsertion }
        var total = 0
        return try (0..<pdf.pageCount).map { index -> BoardBlock in
            try Task.checkCancellation()
            return try autoreleasepool {
                guard let page = pdf.page(at: index), let leaf = page.copy() as? PDFPage else { throw DocumentError.pdf }
                let one = PDFDocument()
                one.insert(leaf, at: 0)
                let size = Documents.fit(Documents.pageSize(page), in: Self.size)
                guard let bytes = one.dataRepresentation(), !bytes.isEmpty else { throw DocumentError.pdf }
                total += bytes.count
                guard total <= 256 * 1024 * 1024 else { throw DocumentError.large }
                let block = BoardBlock(kind: .pdf, title: item.title + " · " + String(index + 1),
                                       frame: CGRect(origin: .zero, size: size), data: bytes, pdfSizes: [size])
                guard block.valid else { throw DocumentError.pdf }
                return block
            }
        }
    }

    // All notebook sheets share the same paper dimensions. Keep the dot path
    // in page coordinates, never a bitmap or a cache keyed by page/zoom/tone.
    // The editor, export, and background shelf renderers share it. CGPath is
    // not Sendable in the SDK; borrow it only while appending to a local context.
    private static let dotPath: OSAllocatedUnfairLock<CGPath> = {
        let path = CGMutablePath()
        for y in stride(from: CGFloat(24), to: size.height, by: 24) {
            for x in stride(from: CGFloat(24), to: size.width, by: 24) {
                path.addEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
            }
        }
        return OSAllocatedUnfairLock(uncheckedState: path)
    }()

    // A sheet's ruling is fixed in paper units, not screen pixels. Keep just
    // two lazily initialized paths shared by all sheets, zooms and appearances.
    private static let ruledPath = makeLinePath(grid: false)
    private static let gridPath = makeLinePath(grid: true)

    private static func makeLinePath(grid: Bool) -> OSAllocatedUnfairLock<CGPath> {
        let path = CGMutablePath()
        for y in stride(from: CGFloat(24), to: size.height, by: 24) {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        if grid {
            for x in stride(from: CGFloat(24), to: size.width, by: 24) {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
        }
        return OSAllocatedUnfairLock(uncheckedState: path)
    }

    static func paint(_ paper: Paper, in rect: CGRect, context g: CGContext, traits: UITraitCollection) {
        g.saveGState()
        defer { g.restoreGState() }
        g.setFillColor(paper.background.resolvedColor(with: traits).cgColor)
        g.fill(rect)
        guard paper.pattern != .blank else { return }
        g.clip(to: rect)
        g.translateBy(x: rect.minX, y: rect.minY)
        let scale = rect.width / size.width
        g.scaleBy(x: scale, y: scale)
        let mark = paper.marks.resolvedColor(with: traits).cgColor
        g.setFillColor(mark)
        g.setStrokeColor(mark)
        g.setLineWidth(0.85)
        if paper.pattern == .dots {
            dotPath.withLockUnchecked { g.addPath($0) }
            g.fillPath()
            return
        }
        let linePath = paper.pattern == .grid ? gridPath : ruledPath
        linePath.withLockUnchecked { g.addPath($0) }
        g.strokePath()
    }
}

/// Page previews and PDF export share the same coordinate transform. Only a
/// single page image and its visible objects need to be resident at a time.
@MainActor
struct NoteRenderer {
    let scene: Board
    let pages: NotePages
    private let strokes: [Int: [PKStroke]]
    private let objects: [Int: [BoardBlock]]

    init(_ scene: Board, pages: NotePages) {
        self.scene = scene
        self.pages = pages
        strokes = Dictionary(grouping: scene.drawing.strokes) { pages.inkSheet($0) }
        objects = Dictionary(grouping: scene.blocks) { pages.index($0.frame.midY) }
    }

    var pdfPageCount: Int {
        let saved = pages.sheets.count
        return strokes[saved] != nil || objects[saved] != nil ? pages.count : saved
    }

    /// Read-only reference excerpts share the renderer’s existing per-sheet bucket.
    /// A detached reader must not retain unrelated attachments or rescan the book.
    func referenceBlocks(on page: Int) -> [BoardBlock] { objects[page] ?? [] }

    private static let pdfBounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    func pdf() -> Data {
        UIGraphicsPDFRenderer(bounds: Self.pdfBounds).pdfData { drawPDF($0) }
    }

    // The share path can write directly to a staging URL instead of keeping
    // the complete encoded PDF in RAM in addition to its page render buffers.
    // Both paths intentionally use the same UIKit renderer for visual fidelity.
    func writePDF(to url: URL) throws {
        try Task.checkCancellation()
        var invalidInk = false
        try UIGraphicsPDFRenderer(bounds: Self.pdfBounds).writePDF(to: url) { context in
            drawPDF(context, cancellable: true, onInvalidInk: { invalidInk = true })
        }
        try Task.checkCancellation()
        // The share caller owns a protected staging file and discards it on error.
        if invalidInk { throw DocumentError.invalid }
    }

    static func yieldPDFEventTurn() async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform(inModes: [.common]) { turn.resume() }
        }
    }

    /// The share job owns the protected output URL until the entire document
    /// is finalized. Never await a drawing closure or keep UIKit's context
    /// stack pushed between pages.
    func writePDFPages(to url: URL, check: () throws -> Void, completed: NotebookPDFPageCompletion) async throws {
        try Task.checkCancellation()
        try check()
        var mediaBox = Self.pdfBounds
        guard let output = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw DocumentError.invalid
        }
        defer { output.closePDF() }
        for index in 0..<pdfPageCount {
            // Return to the UI event loop, not a timer and not a detached renderer.
            await Self.yieldPDFEventTurn()
            try Task.checkCancellation()
            try check()
            var invalidInk = false
            autoreleasepool {
                output.beginPDFPage(nil)
                output.saveGState()
                defer {
                    output.restoreGState()
                    output.endPDFPage()
                }
                // Match UIGraphicsPDFRenderer's top-left page coordinates.
                output.translateBy(x: 0, y: Self.pdfBounds.height)
                output.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(output)
                defer { UIGraphicsPopContext() }
                draw(index, in: output, width: Self.pdfBounds.width, raster: 2,
                     onInvalidInk: { invalidInk = true })
            }
            if invalidInk { throw DocumentError.invalid }
            #if DEBUG && targetEnvironment(simulator)
            try await completed(index + 1)
            #else
            completed(index + 1)
            #endif
        }
        try Task.checkCancellation()
        try check()
    }

    private func drawPDF(_ output: UIGraphicsPDFRendererContext, cancellable: Bool = false, onInvalidInk: () -> Void = {}) {
        for i in 0..<pdfPageCount {
            if cancellable && Task.isCancelled { break }
            autoreleasepool {
                output.beginPage()
                draw(i, in: output.cgContext, width: Self.pdfBounds.width, raster: 2, onInvalidInk: onInvalidInk)
            }
        }
    }

    func preview(_ i: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 192, height: 272), format: format).image {
            draw(i, in: $0.cgContext, width: 192, raster: 0.25)
        }
    }

    /// Keep only the visible page bitmap, not a PDF of the entire notebook.
    func referencePage(_ i: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let width: CGFloat = 1024
        let raster = width / NotePages.size.width
        let size = CGSize(width: width, height: ceil(NotePages.size.height * raster))
        return UIGraphicsImageRenderer(size: size, format: format).image {
            draw(i, in: $0.cgContext, width: width, raster: raster, reading: true)
        }
    }

    func liveImage(in area: CGRect, sheet: Int?) throws -> UIImage {
        let scale = 1500 / max(area.width,area.height)
        let size = CGSize(width:area.width*scale,height:area.height*scale)
        guard scale.isFinite, scale > 0, min(size.width,size.height) >= 8 else { throw TutorError() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        var failed = false
        let image = UIGraphicsImageRenderer(size:size,format:format).image { context in
            draw(sheet ?? 0,in:context.cgContext,width:size.width,raster:scale,reading:true,
                 region:area,onInvalidInk:{ failed = true })
        }
        guard !failed else { throw TutorError() }
        return image
    }

    fileprivate func draw(_ i: Int, in g: CGContext, width: CGFloat, raster: CGFloat, reading: Bool = false,
                          region: CGRect? = nil,
                          traits: UITraitCollection = UITraitCollection(userInterfaceStyle: .light),
                          onInvalidInk: () -> Void = {}) {
        let rect = region ?? pages.frame(i)
        g.saveGState()
        defer { g.restoreGState() }
        let scale = width / rect.width
        g.scaleBy(x: scale, y: scale)
        g.translateBy(x: -rect.minX, y: -rect.minY)
        g.clip(to: rect)
        let paper = Paper(pattern: pages.pattern(i), tone: scene.paper.tone)
        NotePages.paint(paper, in: rect, context: g, traits: traits)
        for item in (region == nil ? (objects[i] ?? []) : scene.blocks) {
            if let tag = item.liveMemo, let id = tag.document, let page = tag.page,
               let file = scene.blocks.first(where:{ $0.id == id && $0.kind == .pdf && !$0.continuousPDF }),
               !Documents.spreadRange(file.page,count:Documents.pageCount(file),mode:file.mode).contains(page) { continue }
            g.saveGState()
            defer { g.restoreGState() }
            let box = item.frame
            g.translateBy(x: box.midX, y: box.midY)
            g.rotate(by: item.rotation)
            g.translateBy(x: -box.midX, y: -box.midY)
            g.clip(to: box)
            if item.kind == .pdf, let pdf = try? Documents.document(item.data) {
                if region != nil && item.pdfSizes == nil {
                    guard let preview = Documents.preview(item,maxSize:CGSize(width:box.width*raster,height:box.height*raster),
                                                          cachedPDF:pdf) else { onInvalidInk(); continue }
                    preview.draw(in:box)
                    continue
                }
                let visible = region != nil && item.rotation == 0 ? rect.intersection(box) : box
                for leaf in PDFPageStrip(item).visible(in: visible) {
                    guard let page = pdf.page(at: leaf.index) else { continue }
                    let natural = Documents.pageSize(page)
                    g.saveGState()
                    g.clip(to: leaf.rect)
                    // Annotated reference pages previously used Documents.preview,
                    // which gives transparent PDF content a white reading surface.
                    if reading, item.pageInk?[leaf.index] != nil {
                        g.setFillColor(UIColor.white.cgColor)
                        g.fill(leaf.rect)
                    }
                    g.translateBy(x: leaf.rect.minX, y: leaf.rect.maxY)
                    g.scaleBy(x: leaf.rect.width / max(0.01, natural.width),
                              y: -leaf.rect.height / max(0.01, natural.height))
                    page.draw(with: .cropBox, to: g)
                    g.restoreGState()
                    // The PDF page does not contain MilesWrite's stored PencilKit
                    // layer. Draw the vector source first (its text stays searchable)
                    // and composite only ink belonging to this visible attachment leaf.
                    if let data = item.pageInk?[leaf.index] {
                        guard let saved = try? PKDrawing(data: data) else { onInvalidInk(); continue }
                        let local = saved.bounds.intersection(CGRect(origin: .zero, size: natural))
                        if !local.isNull, !local.isEmpty, natural.width > 0, natural.height > 0 {
                            let sx = leaf.rect.width / natural.width, sy = leaf.rect.height / natural.height
                            let dest = CGRect(x: leaf.rect.minX + local.minX * sx, y: leaf.rect.minY + local.minY * sy,
                                              width: local.width * sx, height: local.height * sy)
                            let density = min(raster * max(sx, sy), 2048 / max(local.width, local.height))
                            if density.isFinite, density > 0 {
                                traits.performAsCurrent { saved.image(from: local, scale: density).draw(in: dest) }
                            }
                        }
                    }
                }
            } else if item.liveMemo != nil {
                let tab = LiveMemoTab(item:item).frame(width:box.width,height:box.height)
                let renderer = ImageRenderer(content:tab)
                renderer.scale = min(raster,1536 / max(box.width,box.height))
                renderer.uiImage?.draw(in:box)
            } else if item.kind == .text || item.kind == .sheet {
                let view = BlockContent(block: item).frame(width: box.width, height: box.height).environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = reading ? min(raster, 1536 / max(box.width, box.height)) : raster
                renderer.uiImage?.draw(in: box)
            } else if let image = Documents.preview(item, maxSize: CGSize(width: box.width * raster, height: box.height * raster)) {
                image.draw(in: box)
            } else {
                item.title.draw(in: box, withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.label])
            }
        }
        let ink = region == nil ? (strokes[i] ?? []) : scene.drawing.strokes
        if !ink.isEmpty {
            let layer = Paper.displayDrawing(PKDrawing(strokes: ink), dark: paper.isDark(in: traits))
            traits.performAsCurrent { layer.image(from: rect, scale: raster).draw(in: rect) }
        }
    }
}

// Temporary read-only view, not a PKCanvasView and never a save/undo source.
@MainActor
final class OpeningPaperView: UIView {
    private var renderer: NoteRenderer?
    private var resident: ClosedRange<Int>?
    private var savedCenter = CGPoint.zero
    private var savedZoom: CGFloat = 1
    private let indicator = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemGroupedBackground
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "正在读取当前画面")
        addSubview(indicator)
        indicator.startAnimating()
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        indicator.center = CGPoint(x: bounds.midX, y: max(24, bounds.maxY - 42))
    }

    func clearPreview() {
        renderer = nil
        resident = nil
        accessibilityLabel = String(localized: "正在读取当前画面")
        setNeedsDisplay()
    }

    func show(_ window: PagedOpening.ProjectedPages) {
        accessibilityLabel = String(localized: "只读快照")
        renderer = window.renderer()
        resident = window.range
        savedCenter = window.center
        savedZoom = window.zoom
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let renderer, let resident, let g = UIGraphicsGetCurrentContext(), !bounds.isEmpty else { return }
        let pages = renderer.pages
        let fit = NotePages.fit(bounds.size)
        let z = savedCenter == .zero ? fit : max(fit, savedZoom)
        let top = max(112, min(142, bounds.height * 0.132))
        let center = savedCenter == .zero
            ? CGPoint(x: NotePages.size.width / 2, y: (bounds.height / 2 - top) / z) : savedCenter
        let width = NotePages.size.width * z, side = max(0, (bounds.width - width) / 2)
        let x = min(max(-side, center.x*z - bounds.width/2), width - bounds.width + side)
        let y = max(-top, min(center.y*z - bounds.height/2, pages.frame(pages.count - 1).maxY*z - bounds.height + 96))
        let world = CGRect(x: x/z, y: y/z, width: bounds.width/z, height: bounds.height/z)
        guard let visible = pages.coveredOpeningSheets(in: world, resident: resident) else { return }
        for i in visible {
            let f = pages.frame(i)
            g.saveGState()
            g.translateBy(x: f.minX*z-x, y: f.minY*z-y)
            renderer.draw(i, in: g, width: width, raster: min(1.25, z), reading: true, traits: traitCollection)
            g.restoreGState()
        }
    }
}
