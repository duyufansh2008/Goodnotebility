import PDFKit
import PencilKit
import SwiftUI

extension Documents {
    static func fit(_ source: CGSize, in target: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else { return .zero }
        let scale = min(target.width / source.width, target.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    static func paired(_ mode: String) -> Bool { mode == "double" || mode == "flip" }

    static func spreadRange(_ page: Int, count: Int, mode: String) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let current = min(max(0, page), count - 1)
        let first = paired(mode) ? current - current % 2 : current
        return first..<min(count, first + (paired(mode) ? 2 : 1))
    }

    static func markupSize(_ block: BoardBlock, index: Int, pdf: PDFDocument? = nil) throws -> CGSize {
        if block.kind == .pdf {
            guard let page = pdf?.page(at: index) else { throw DocumentError.pdf }
            return pageSize(page)
        }
        if let previews = block.webPages, previews.indices.contains(index) {
            let page = previews[index]
            return fit(CGSize(width: page.width, height: page.height), in: CGSize(width: 960, height: 960))
        }
        if block.kind == .presentation { return CGSize(width: 960, height: 540) }
        return CGSize(width: 560, height: 780)
    }

    // One coordinate system for drawing, selecting, reading and PDF export.
    private static func spread(_ block: BoardBlock, pdf: PDFDocument?) -> [PDFPageStrip.Page] {
        let count = pdf?.pageCount ?? pageCount(block)
        var positions: [PDFPageStrip.Page] = []
        var x: CGFloat = 0
        for index in spreadRange(block.page, count: count, mode: block.mode) {
            guard let size = try? markupSize(block, index: index, pdf: pdf),
                  min(size.width, size.height) >= 0.01, max(size.width, size.height) <= 32768 else { return [] }
            positions.append((index, CGRect(origin: CGPoint(x: x, y: 0), size: size)))
            x += size.width + (block.mode == "flip" ? 2 : block.pdfSizes == nil ? 8 : 12)
        }
        return positions
    }

    private static func render(_ page: PDFPage, rect: CGRect, ink: Data?, scale: CGFloat) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
        if let ink, let drawing = try? PKDrawing(data: ink), !drawing.strokes.isEmpty {
            drawing.image(from: CGRect(origin: .zero, size: rect.size), scale: scale).draw(in: rect)
        }
    }

    static func preview(_ block: BoardBlock, maxSize: CGSize, cachedPDF: PDFDocument? = nil) -> UIImage? {
        guard maxSize.width.isFinite, maxSize.height.isFinite, min(maxSize.width, maxSize.height) >= 1 else { return nil }
        let limit = CGSize(width: min(maxSize.width, 4096), height: min(maxSize.height, 4096))
        guard block.supportsMarkup else { return plainPreview(block, limit: limit) }
        let pdf = block.kind == .pdf ? (cachedPDF ?? (try? document(block.data))) : nil
        if block.kind == .pdf && pdf == nil { return nil }
        let frames = spread(block, pdf: pdf)
        guard !frames.isEmpty else { return nil }
        let size = frames.reduce(CGRect.null) { $0.union($1.1) }.size
        let result = fit(size, in: limit)
        guard result.width >= 1, result.height >= 1 else { return nil }
        let scale = result.width / size.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: result, format: format).image { context in
            context.cgContext.scaleBy(x: scale, y: scale)
            for (index, rect) in frames {
                if let page = pdf?.page(at: index) {
                    render(page, rect: rect, ink: block.pageInk?[index], scale: scale)
                } else {
                    renderDocumentPage(block, index: index, rect: rect, scale: scale)
                }
            }
        }
    }

    private static func renderDocumentPage(_ block: BoardBlock, index: Int, rect: CGRect, scale: CGFloat) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        var single = block
        single.page = index
        single.mode = "single"
        let limit = CGSize(width: max(1, rect.width * scale), height: max(1, rect.height * scale))
        if let body = pageBody(single) {
            drawPageText(body, in: rect.insetBy(dx: 28, dy: 28))
        } else if let picture = plainPreview(single, limit: limit) {
            let size = fit(picture.size, in: rect.size)
            picture.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                    width: size.width, height: size.height))
        }
        if let data = block.documentInk?[index], let drawing = try? PKDrawing(data: data) {
            drawing.image(from: CGRect(origin: .zero, size: rect.size), scale: scale).draw(in: rect)
        }
    }

    private static func pageBody(_ block: BoardBlock) -> String? {
        guard block.webPages == nil, !(block.kind != .epub && block.page == 0 && block.thumbnail != nil),
              !block.text.isEmpty else { return nil }
        let pages = block.text.components(separatedBy: "\u{c}")
        guard pages.indices.contains(block.page) else { return nil }
        let body = pages[block.page]
        if block.kind == .epub { return body.hasPrefix("\u{2}") ? nil : body }
        return block.title + "\n\n" + body
    }

    // Render extracted text directly in page units, including in PDF contexts.
    // Shrink within the fixed annotation surface before resorting to a preview.
    private static func drawPageText(_ body: String, in rect: CGRect) {
        let text = String(body.prefix(16_000)) as NSString
        var fontSize: CGFloat = 20
        let layout = CGSize(width: rect.width, height: .greatestFiniteMagnitude)
        while fontSize > 6 {
            let bounds = text.boundingRect(with: layout, options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: UIFont.systemFont(ofSize: fontSize)], context: nil)
            if bounds.height <= rect.height { break }
            fontSize -= 2
        }
        text.draw(in: rect, withAttributes: [.font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor.black])
    }

    private static func plainPreview(_ block: BoardBlock, limit: CGSize) -> UIImage? {
        let dimension = Int(max(limit.width, limit.height))
        switch block.kind {
        case .recording: return nil
        case .image:
            return block.data.flatMap { thumbnail($0, maxPixel: dimension) }
        case .video, .word, .presentation:
            if let pages = block.webPages, pages.indices.contains(block.page) {
                return thumbnail(pages[block.page].image, maxPixel: dimension)
            }
            if block.page == 0, let image = block.thumbnail.flatMap({ thumbnail($0, maxPixel: dimension) }) {
                return image
            }
            // Quick Look can decline to generate a thumbnail for otherwise valid documents.
            // Keep an informative preview for the board and portable export in that case.
            var content = block.title
            if !block.text.isEmpty {
                let pages = block.text.components(separatedBy: "\u{c}")
                if pages.indices.contains(block.page) {
                    content += "\n\n" + String(pages[block.page].prefix(3000))
                }
            } else if block.kind != .video, let data = block.data, let package = try? DocumentPackage(data),
               let pages = try? package.officeText(slides: block.kind == .presentation),
               let first = pages.first, !first.isEmpty {
                content += "\n\n" + String(first.prefix(3000))
            }
            return preview(BoardBlock(kind: .text, text: content), maxSize: limit)
        case .pdf: return nil
        case .epub, .text, .sheet:
            let text: String
            if block.kind == .epub {
                let pages = block.text.components(separatedBy: "\u{c}")
                guard pages.indices.contains(block.page) else { return nil }
                text = pages[block.page]
                if text.hasPrefix("\u{2}"), let data = block.data,
                   let picture = try? DocumentPackage(data).read(String(text.dropFirst())) {
                    return thumbnail(picture, maxPixel: dimension)
                }
            } else if block.kind == .sheet {
                text = block.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            } else { text = block.text }
            guard !text.isEmpty else { return nil }
            let size = fit(CGSize(width: 560, height: 780), in: limit)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.scaleBy(x: size.width / 560, y: size.height / 780)
                context.cgContext.setFillColor(UIColor.white.cgColor)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: 560, height: 780))
                (String(text.prefix(3000)) as NSString).draw(
                    in: CGRect(x: 28, y: 28, width: 504, height: 724),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.black])
            }
        }
    }

    private struct PageLayout {
        let pdf: PDFDocument?
        let frames: [PDFPageStrip.Page]
        let strip: PDFPageStrip?
        let worldToSpread: CGAffineTransform

        init(_ block: BoardBlock) throws {
            guard block.supportsMarkup, block.frame.width > 0, block.frame.height > 0,
                  block.frame.midX.isFinite, block.frame.midY.isFinite,
                  block.rotation.isFinite else { throw DocumentError.pdf }
            pdf = block.kind == .pdf ? try Documents.document(block.data) : nil
            let count = pdf?.pageCount ?? Documents.pageCount(block)
            guard (0..<count).contains(block.page) else { throw DocumentError.pdf }
            if let sizes = block.pdfSizes {
                guard sizes.count == count, pdf != nil else { throw DocumentError.pdf }
                let layout = PDFPageStrip(block)
                strip = layout
                frames = layout.pages
                worldToSpread = block.worldToPDF
                return
            }
            strip = nil
            frames = Documents.spread(block, pdf: pdf)
            guard !frames.isEmpty else { throw DocumentError.pdf }
            let spreadSize = frames.reduce(CGRect.null) { $0.union($1.1) }.size
            let viewport = Documents.fit(spreadSize, in: block.frame.size)
            let scale = viewport.width / spreadSize.width
            guard scale.isFinite, scale > 0 else { throw DocumentError.pdf }
            worldToSpread = CGAffineTransform(translationX: spreadSize.width / 2, y: spreadSize.height / 2)
                .scaledBy(x: 1 / scale, y: 1 / scale)
                .rotated(by: -block.rotation)
                .translatedBy(x: -block.frame.midX, y: -block.frame.midY)
        }

        func worldToPage(_ index: Int, _ frame: CGRect) throws -> CGAffineTransform {
            let local = worldToSpread.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
            guard strip != nil else { return local }
            guard let page = pdf?.page(at: index) else { throw DocumentError.pdf }
            let size = Documents.pageSize(page)
            guard (0.01...32768).contains(size.width), (0.01...32768).contains(size.height),
                  frame.width > 0, frame.height > 0 else { throw DocumentError.pdf }
            return local.concatenating(CGAffineTransform(scaleX: size.width / frame.width, y: size.height / frame.height))
        }

        func owner(of stroke: PKStroke) -> Int? {
            if let strip, let start = stroke.path.first {
                let p = start.location.applying(stroke.transform).applying(worldToSpread)
                return strip.hit(p)
            }
            let bounds = stroke.renderBounds
            let center = CGPoint(x: bounds.midX, y: bounds.midY).applying(worldToSpread)
            return frames.first { $0.rect.contains(center) }?.index
        }
    }

    static func tutorTransform(page: Int, in item: BoardBlock) -> CGAffineTransform? {
        guard let layout = try? PageLayout(item), let frame = layout.frames.first(where: { $0.index == page }),
              let transform = try? layout.worldToPage(page,frame.rect) else { return nil }
        return transform.inverted()
    }

    static func annotationBounds(_ bounds: CGRect, page: Int, in item: BoardBlock) -> CGRect? {
        guard let layout = try? PageLayout(item), let frame = layout.frames.first(where: { $0.index == page }),
              let transform = try? layout.worldToPage(page, frame.rect) else { return nil }
        let rect = bounds.applying(transform.inverted())
        return rect.midX.isFinite && rect.midY.isFinite && !rect.isEmpty ? rect : nil
    }

    /// Match annotation export for rotated pages, continuous PDFs and page gutters.
    static func focusInk(_ block: BoardBlock, in drawing: PKDrawing, contains: (CGPoint) -> Bool) -> IndexSet {
        // The canvas already has an indexed PDF strip and knows which file is on top.
        let layout = block.pdfSizes == nil && block.supportsMarkup ? (try? PageLayout(block)) : nil
        var indices = IndexSet()
        for (index, stroke) in drawing.strokes.enumerated() {
            let point: CGPoint
            if block.pdfSizes != nil, let start = stroke.path.first {
                point = start.location.applying(stroke.transform)
            } else {
                let bounds = stroke.renderBounds
                point = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            if contains(point), layout == nil || layout?.owner(of: stroke) != nil { indices.insert(index) }
        }
        return indices
    }

    /// Single and double layouts differ only by translations of the individual pages.
    /// Keep the existing PencilKit paths, masks, seeds and draw order without routing
    /// thousands of visible strokes through a per-page archive and back.
    static func reflowPDF(from source: BoardBlock, to target: BoardBlock, drawing: PKDrawing,
                          above: [BoardBlock]) -> PKDrawing? {
        guard source.continuousPDF, target.continuousPDF, source.mode != target.mode,
              source.rotation == 0, target.rotation == 0, source.pdfSizes == target.pdfSizes,
              source.pageInk == nil, target.pageInk == nil else { return nil }
        let before = PDFPageStrip(source), after = PDFPageStrip(target)
        guard !before.pages.isEmpty, before.pages.count == after.pages.count else { return nil }
        let overlays = above.filter { $0.pdfSizes != nil }.map { (PDFPageStrip($0), $0.worldToPDF) }
        var strokes = drawing.strokes
        for i in strokes.indices {
            guard let start = strokes[i].path.first else { continue }
            var transform = strokes[i].transform
            let p = start.location.applying(transform)
            guard let index = before.hit(p),
                  !overlays.contains(where: { $0.0.hit(p.applying($0.1)) != nil }) else { continue }
            let old = before.pages[index].rect, new = after.pages[index].rect
            transform.tx += new.minX - old.minX
            transform.ty += new.minY - old.minY
            strokes[i].transform = transform
        }
        return PKDrawing(strokes: strokes)
    }

    /// The old iOS renderer displayed only one fitted spread. Capture that spread
    /// *before* changing geometry and keep the current page under the same camera.
    static func expandPDF(_ block: inout BoardBlock, drawing: inout PKDrawing) throws {
        guard block.kind == .pdf, block.pdfSizes == nil else { return }
        let layout = try PageLayout(block)
        guard let pdf = layout.pdf else { throw DocumentError.pdf }
        let spread = layout.frames.reduce(CGRect.null) { $0.union($1.rect) }
        let scale = fit(spread.size, in: block.frame.size).width / spread.width
        var migrated = block
        var remaining = drawing
        try collectPageInk(&migrated, drawing: &remaining)
        let sizes = try pageSizes(pdf)
        migrated.pdfSizes = sizes.map {
            CGSize(width: max(0.01, min(32768, $0.width * scale)), height: max(0.01, min(32768, $0.height * scale)))
        }
        if migrated.rotation != 0 { migrated.mode = "flip" }
        migrated.updatePDFFrame()
        let focus = migrated.focusFrame
        migrated.frame = migrated.frame.offsetBy(dx: block.frame.midX - focus.midX, dy: block.frame.midY - focus.midY)
        guard migrated.valid else { throw DocumentError.invalid }
        try restorePageInk(&migrated, drawing: &remaining)
        block = migrated
        drawing = remaining
    }

    /// As on the web, anchor a PDF stroke to its first point. Keep legacy notebooks'
    /// centre-based hit test until their current spread has been migrated.
    @discardableResult
    static func collectPageInk(_ block: inout BoardBlock, drawing: inout PKDrawing) throws -> Bool {
        guard block.supportsMarkup, !drawing.strokes.isEmpty else { return false }
        let layout = try PageLayout(block)
        var retained = [PKStroke](), moved = [Int: [PKStroke]]()
        for stroke in drawing.strokes {
            if let index = layout.owner(of: stroke) {
                moved[index, default: []].append(stroke)
            } else { retained.append(stroke) }
        }
        guard !moved.isEmpty else { return false }

        // Stage all changes before committing. A damaged second page must not consume the first.
        var pageInk = block.markupInk ?? [:]
        for (index, frame) in layout.frames {
            guard let strokes = moved[index] else { continue }
            var page = try pageInk[index].map { try PKDrawing(data: $0) } ?? PKDrawing()
            let addition = try PKDrawing(strokes: strokes).transformed(using: layout.worldToPage(index, frame))
            page.append(addition)
            pageInk[index] = page.dataRepresentation()
        }
        block.markupInk = pageInk
        drawing = PKDrawing(strokes: retained)
        return true
    }

    /// Move only the currently visible annotations back to the editable board layer.
    @discardableResult
    static func restorePageInk(_ block: inout BoardBlock, drawing: inout PKDrawing) throws -> Bool {
        guard block.supportsMarkup, var pageInk = block.markupInk, !pageInk.isEmpty else { return false }
        let layout = try PageLayout(block)
        var updated = drawing
        var changed = false
        for (index, frame) in layout.frames {
            guard let ink = pageInk.removeValue(forKey: index) else { continue }
            let page = try PKDrawing(data: ink)
            updated.append(try page.transformed(using: layout.worldToPage(index, frame).inverted()))
            changed = true
        }
        guard changed else { return false }
        block.markupInk = pageInk.isEmpty ? nil : pageInk
        drawing = updated
        return true
    }

    private static func annotatedPages(_ source: BoardBlock, drawing: PKDrawing) throws -> Data {
        guard source.supportsMarkup else { throw DocumentError.unsupported }
        var block = source
        var remaining = drawing
        try collectPageInk(&block, drawing: &remaining)
        let count = pageCount(block)
        guard (1...1000).contains(count) else { throw DocumentError.large }
        let sizes = try (0..<count).map { index -> CGSize in
            if let data = block.markupInk?[index] { _ = try PKDrawing(data: data) }
            let size = try markupSize(block, index: index)
            guard min(size.width, size.height) >= 1 else { throw DocumentError.invalid }
            return size
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: sizes[0]))
        return renderer.pdfData { context in
            for (index, size) in sizes.enumerated() {
                autoreleasepool {
                    let rect = CGRect(origin: .zero, size: size)
                    context.beginPage(withBounds: rect, pageInfo: [:])
                    renderDocumentPage(block, index: index, rect: rect, scale: 2)
                }
            }
        }
    }

    static func annotatedPDF(_ block: BoardBlock, drawing: PKDrawing) throws -> Data {
        if block.kind != .pdf { return try annotatedPages(block, drawing: drawing) }
        var staged = block
        var remaining = drawing
        try collectPageInk(&staged, drawing: &remaining)
        guard let original = staged.data else { throw DocumentError.pdf }
        let pdf = try document(original)
        var wrote = false
        let pages = staged.pageInk ?? [:]
        for index in pages.keys.sorted() {
            try Task.checkCancellation()
            guard (0..<pdf.pageCount).contains(index), let page = pdf.page(at: index),
                  let data = pages[index] else { throw DocumentError.pdf }
            let annotations = try PKDrawing(data: data)
            if try addAnnotations(annotations, to: page) { wrote = true }
        }
        guard wrote else { return original }
        // Serialize the original PDF object graph with standard Ink annotations.
        // Page text, links, form fields and existing annotations survive the export.
        guard let bytes = pdf.dataRepresentation(), let check = PDFDocument(data: bytes),
              check.pageCount == pdf.pageCount else { throw DocumentError.pdf }
        return bytes
    }

    @discardableResult
    private static func addAnnotations(_ drawing: PKDrawing, to page: PDFPage) throws -> Bool {
        guard !drawing.strokes.isEmpty else { return false }
        let size = pageSize(page)
        guard let ref = page.pageRef, min(size.width, size.height) >= 0.01, max(size.width, size.height) <= 32768
        else { throw DocumentError.pdf }
        let display = CGRect(origin: .zero, size: size)
        let transform = ref.getDrawingTransform(.cropBox, rect: display, rotate: 0, preserveAspectRatio: true).inverted()
        let pageTransform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height).concatenating(transform)
        var wrote = false
        for stroke in drawing.strokes where !stroke.path.isEmpty && stroke.renderBounds.intersects(display) {
            let last = CGFloat(stroke.path.count - 1)
            let ranges = stroke.visibleCenterline
            guard !ranges.isEmpty else { throw DocumentError.residualInk }
            let pathTransform = stroke.transform.concatenating(pageTransform)
            let strokeScale = hypot(pathTransform.a, pathTransform.b)
            let line = stroke.path.reduce(CGFloat.zero) { $0 + max($1.size.width, $1.size.height) }
            let width = min(2048, max(0.2, line * strokeScale / CGFloat(stroke.path.count)))
            let bounds = stroke.renderBounds.applying(pageTransform).standardized.insetBy(dx: -width, dy: -width)
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.minX.isFinite, bounds.minY.isFinite,
                  bounds.width <= 1_000_000, bounds.height <= 1_000_000 else { throw DocumentError.pdf }
            let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = width
            annotation.border = border
            let color = stroke.ink.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            annotation.color = stroke.ink.inkType == .marker ? color.withAlphaComponent(0.42) : color
            annotation.shouldPrint = true
            var hasPath = false
            for range in ranges {
                let first = max(0, range.lowerBound), end = min(last, range.upperBound)
                guard first.isFinite, end.isFinite, first <= end else { throw DocumentError.pdf }
                func point(_ index: CGFloat) -> CGPoint {
                    let sample = stroke.path.count == 1 ? stroke.path[0] : stroke.path.interpolatedPoint(at: index)
                    let value = sample.location.applying(pathTransform)
                    return CGPoint(x: value.x - bounds.minX, y: value.y - bounds.minY)
                }
                let line = UIBezierPath()
                let start = point(first)
                line.move(to: start)
                if first == end { line.addLine(to: CGPoint(x: start.x + 0.01, y: start.y)) }
                else {
                    var step = first + 0.5
                    while step < end { line.addLine(to: point(step)); step += 0.5 }
                    line.addLine(to: point(end))
                }
                annotation.add(line)
                hasPath = true
            }
            if hasPath { page.addAnnotation(annotation); wrote = true }
        }
        return wrote
    }
}

/// Shared page budget across document generations. A page with changed
/// annotations must miss even if its document ID and resolution are unchanged.
struct PDFRasterCache {
    private struct Entry {
        let document: UUID?
        let page: Int
        let edge: CGFloat
        let ink: Data?
        let image: UIImage
        let cost: Int
    }
    private var entries = [Entry]()
    private(set) var cost = 0
    let limit: Int

    init(limit: Int = 32 * 1024 * 1024) { self.limit = limit }

    mutating func image(page: Int, edge: CGFloat, ink: Data?, document: UUID? = nil) -> UIImage? {
        guard let index = entries.firstIndex(where: { $0.document == document && $0.page == page && $0.edge == edge && $0.ink == ink }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.image
    }

    mutating func insert(_ image: UIImage, page: Int, edge: CGFloat, ink: Data?, document: UUID? = nil) {
        guard let bitmap = image.cgImage else { return }
        let size = bitmap.bytesPerRow * bitmap.height + (ink?.count ?? 0)
        guard size <= limit else { return }
        while entries.count >= 16 || cost + size > limit { cost -= entries.removeFirst().cost }
        entries.append(Entry(document: document, page: page, edge: edge, ink: ink, image: image, cost: size))
        cost += size
    }
}

/// Avoid keeping a detached rasterization task alive for every off-screen file on a fast pan.
/// The actor limits peak bitmap memory and cancelled tasks skip decoding entirely.
actor DocumentRasterizer {
    static let shared = DocumentRasterizer()
    private struct OpenFile {
        let token = UUID()
        let id: String
        let bytes: Data
        let pdf: PDFDocument
    }
    private var documents = [OpenFile]()
    private var expiry: Task<Void, Never>?

    private var pages = PDFRasterCache()

    func releasePDF() {
        documents.removeAll()
        pages = PDFRasterCache()
        expiry?.cancel()
        expiry = nil
    }

    func image(_ block: BoardBlock, preferredEdge: CGFloat? = nil) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let edge = preferredEdge ?? min(2048, max(512, max(block.frame.width, block.frame.height) * 2.5))
        var pdf: PDFDocument?
        var generation: UUID?
        if block.kind == .pdf, let bytes = block.data {
            let file: OpenFile
            if let i = documents.firstIndex(where: { $0.id == block.id && $0.bytes == bytes }) {
                file = documents.remove(at: i)
            } else {
                guard let loaded = try? Documents.document(bytes) else { return nil }
                documents.removeAll { $0.id == block.id }
                file = OpenFile(id: block.id, bytes: bytes, pdf: loaded)
            }
            // One large active document may stand alone; bound retained neighbours.
            documents.append(file)
            while documents.count > 1 && (documents.count > 2 ||
                documents.reduce(0, { $0 + $1.bytes.count }) > 96 * 1024 * 1024) {
                documents.removeFirst()
            }
            generation = file.token
            pdf = file.pdf
            expiry?.cancel()
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.releasePDF()
            }
        }
        let eligible = pdf != nil && preferredEdge != nil && block.mode == "single"
        let ink = block.pageInk?[block.page]
        if eligible, let hit = pages.image(page: block.page, edge: edge, ink: ink, document: generation) { return hit }
        guard !Task.isCancelled else { return nil }
        let interval = BoardSignposts.begin("Render document page")
        defer { BoardSignposts.end("Render document page", interval) }
        let image = autoreleasepool {
            Documents.preview(block, maxSize: CGSize(width: edge, height: edge), cachedPDF: pdf)
        }
        if eligible, let image, !Task.isCancelled {
            pages.insert(image, page: block.page, edge: edge, ink: ink, document: generation)
        }
        return image
    }
}

/// One image per page in or immediately adjacent to the viewport. A zoom tier
/// change keeps the current image visible until the replacement is ready.
@MainActor
final class PDFPageTile: UIImageView {
    private var task: Task<Void, Never>?
    private var tier: CGFloat = 0
    private var source: Data?
    private var ink: Data?

    func cancel() { task?.cancel(); task = nil }

    func render(_ file: BoardBlock, page: Int, edge: CGFloat) {
        let next = tier >= edge && tier < 2.2 * edge ? tier
            : min(CGFloat(2048), max(128, pow(CGFloat(2), ceil(log2(max(1, edge))))))
        let sameSource = source == file.data
        guard !sameSource || tier != next || ink != file.pageInk?[page] else { return }
        let resolutionOnly = sameSource && ink == file.pageInk?[page]
        if !sameSource { image = nil; source = file.data }
        cancel()
        tier = next
        ink = file.pageInk?[page]
        var leaf = file
        leaf.mode = "single"
        leaf.page = page
        leaf.pageInk = ink.map { [page: $0] }
        backgroundColor = .white
        isAccessibilityElement = true
        accessibilityLabel = file.title + " · " + String(page + 1)
        task = Task { [weak self] in
            // Keep a visible page in place while writing. Yield only higher
            // resolution replacements; a missing page should appear right away.
            if self?.image != nil {
                do {
                    if resolutionOnly { try await Task.sleep(for: .milliseconds(100)) }
                    try await LocalWorkScheduler.shared.checkpoint(.thumbnail)
                }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            let raster = await DocumentRasterizer.shared.image(leaf, preferredEdge: next)
            guard !Task.isCancelled else { return }
            if let raster { self?.image = raster }
            else { self?.tier = 0 }
        }
    }
}

struct DocumentView: View {
    let block: BoardBlock
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if !loaded {
                ProgressView()
            } else {
                Label(block.title, systemImage: "doc.richtext").font(.headline).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.regularMaterial)
            }
            if block.kind == .video {
                Image(systemName: "play.circle.fill").font(.largeTitle)
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
        }
        .accessibilityLabel(block.title)
        .task(id: RenderKey(block)) {
            image = nil
            loaded = false
            let rendered = await DocumentRasterizer.shared.image(block)
            if !Task.isCancelled {
                image = rendered
                loaded = true
            }
        }
    }

    private struct RenderKey: Equatable {
        let id: String, page: Int, mode: String
        let original: Data?
        let pageInk: [Int: Data]?
        init(_ block: BoardBlock) {
            id = block.id
            page = block.page
            mode = block.mode
            pageInk = block.markupInk
            original = block.data
        }
    }
}
