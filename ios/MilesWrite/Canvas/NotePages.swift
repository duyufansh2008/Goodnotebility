import os
import PDFKit
import PencilKit
import SwiftUI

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

    /// Move a whole page in one undo transaction. Resolve ownership before
    /// changing any positions, so drawings cannot move twice on a swap.
    func reordered(_ scene: Board, into updated: [Sheet]) -> Board {
        var result = scene
        var next = self
        next.sheets = updated
        let positions = Dictionary(uniqueKeysWithValues: updated.enumerated().map { ($1.id, $0) })
        func displacement(_ y: CGFloat) -> CGFloat? {
            let i = index(y)
            guard sheets.indices.contains(i), let to = positions[sheets[i].id] else { return nil }
            return CGFloat(to - i) * Self.pitch
        }
        result.pages = next
        result.blocks = scene.blocks.compactMap { item in
            guard let dy = displacement(item.frame.midY) else { return nil }
            var copy = item
            copy.frame = item.frame.offsetBy(dx: 0, dy: dy)
            return copy
        }
        let strokes: [PKStroke] = scene.drawing.strokes.compactMap { stroke in
            guard let dy = displacement(stroke.renderBounds.midY) else { return nil }
            var copy = stroke
            if dy != 0 { copy.transform = stroke.transform.concatenating(CGAffineTransform(translationX: 0, y: dy)) }
            return copy
        }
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
        // Preserve author permissions and original bytes rather than copying
        // protected content into a new, unrestricted PDF. It remains readable.
        if !Documents.permitsPDFExtraction(pdf) || !pdf.allowsDocumentAssembly { return [item] }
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

/// Dry-run splitting of a complete native snapshot. Slots are absolute ranks
/// in the source drawing/object array, not editable stroke IDs. Never persist a
/// window, or reuse its ranks after the source revision changes.
struct PagedOwnership: Equatable {
    struct InkItem {
        let bounds: CGRect
        let key: String
    }

    struct Sheet: Equatable {
        let id: UUID
        var ink = [Int]()
        var blocks = [Int]()
    }

    let sheets: [Sheet]

    static func plan(_ pages: NotePages, ink: [InkItem], groups: [String: String],
                     blocks: [CGRect]) -> PagedOwnership? {
        guard (1...1_024).contains(pages.sheets.count), pages.valid, ink.count <= 32_768,
              blocks.count <= 2_048, groups.count <= ink.count else { return nil }
        var shards = pages.sheets.map { Sheet(id: $0.id) }
        // Do not split an existing lasso group, guess ownership from its
        // centroid, or quietly discard stale or ambiguous group mappings.
        var groupOwners = [String: UUID]()
        var seenGroupKeys = Set<String>()
        for (slot, item) in ink.enumerated() {
            guard let page = pages.ownedSheetIndex(for: item.bounds) else { return nil }
            if let group = groups[item.key] {
                guard seenGroupKeys.insert(item.key).inserted,
                      groupOwners[group].map({ $0 == shards[page].id }) != false else { return nil }
                groupOwners[group] = shards[page].id
            }
            shards[page].ink.append(slot)
        }
        guard seenGroupKeys.count == groups.count else { return nil }
        for (slot, bounds) in blocks.enumerated() {
            guard let page = pages.ownedSheetIndex(for: bounds) else { return nil }
            shards[page].blocks.append(slot)
        }
        return PagedOwnership(sheets: shards)
    }

    struct Slice<Item> {
        let ranks: [Int]
        let items: [Item]
    }

    /// Assemble worker results arriving in any page order. Duplicate and
    /// missing ranks fail closed: grouping by page does not define draw order.
    static func restoreOrder<Item>(_ slices: [Slice<Item>], count: Int) -> [Item]? {
        guard (0...32_768).contains(count) else { return nil }
        var slots = [Item?](repeating: nil, count: count)
        var received = 0
        for slice in slices {
            guard slice.ranks.count == slice.items.count,
                  slice.items.count <= count - received else { return nil }
            for (rank, item) in zip(slice.ranks, slice.items) {
                guard slots.indices.contains(rank), slots[rank] == nil else { return nil }
                slots[rank] = item
                received += 1
            }
        }
        guard received == count else { return nil }
        return slots.compactMap { $0 }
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
        strokes = Dictionary(grouping: scene.drawing.strokes) { pages.index($0.renderBounds.midY) }
        objects = Dictionary(grouping: scene.blocks) { pages.index($0.frame.midY) }
    }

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

    private func drawPDF(_ output: UIGraphicsPDFRendererContext, cancellable: Bool = false, onInvalidInk: () -> Void = {}) {
        for i in pages.sheets.indices {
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

    fileprivate func draw(_ i: Int, in g: CGContext, width: CGFloat, raster: CGFloat, reading: Bool = false,
                          traits: UITraitCollection = UITraitCollection(userInterfaceStyle: .light),
                          onInvalidInk: () -> Void = {}) {
        let rect = pages.frame(i)
        g.saveGState()
        defer { g.restoreGState() }
        let scale = width / rect.width
        g.scaleBy(x: scale, y: scale)
        g.translateBy(x: 0, y: -rect.minY)
        g.clip(to: rect)
        let paper = Paper(pattern: pages.pattern(i), tone: scene.paper.tone)
        NotePages.paint(paper, in: rect, context: g, traits: traits)
        for item in objects[i] ?? [] {
            g.saveGState()
            defer { g.restoreGState() }
            let box = item.frame
            g.translateBy(x: box.midX, y: box.midY)
            g.rotate(by: item.rotation)
            g.translateBy(x: -box.midX, y: -box.midY)
            g.clip(to: box)
            if item.kind == .pdf, let pdf = try? Documents.document(item.data) {
                for leaf in PDFPageStrip(item).visible(in: box) {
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
        if let ink = strokes[i], !ink.isEmpty {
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
        accessibilityLabel = String(localized: "只读快照")
        addSubview(indicator)
        indicator.startAnimating()
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        indicator.center = CGPoint(x: bounds.midX, y: max(24, bounds.maxY - 42))
    }

    func show(_ window: PagedOpening.ProjectedPages) {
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
