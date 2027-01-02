import CryptoKit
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
            // PDF paper stays white even when the surrounding interface is dark.
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                drawing.image(from: CGRect(origin: .zero, size: rect.size), scale: scale).draw(in: rect)
            }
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

        func owner(at worldPoint: CGPoint) -> Int? {
            let point = worldPoint.applying(worldToSpread)
            if let strip { return strip.hit(point) }
            return frames.first { $0.rect.contains(point) }?.index
        }
    }

    /// The tutor reads the native page and projects its boxes within one reviewed block.
    /// Do not reopen the bytes for the geometry or retain this document between steps.
    static func tutorPDFLayout(page: Int, in item: BoardBlock) -> (document: PDFDocument, toWorld: CGAffineTransform)? {
        guard item.kind == .pdf, let layout = try? PageLayout(item), let document = layout.pdf,
              let frame = layout.frames.first(where: { $0.index == page }),
              let transform = try? layout.worldToPage(page, frame.rect) else { return nil }
        return (document, transform.inverted())
    }

    static func annotationBounds(_ bounds: CGRect, page: Int, in item: BoardBlock) -> CGRect? {
        guard let layout = try? PageLayout(item), let frame = layout.frames.first(where: { $0.index == page }),
              let transform = try? layout.worldToPage(page, frame.rect) else { return nil }
        let rect = bounds.applying(transform.inverted())
        return rect.midX.isFinite && rect.midY.isFinite && !rect.isEmpty ? rect : nil
    }

    static func blocksAbove(_ id: String, in blocks: [BoardBlock]) -> [BoardBlock] {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return [] }
        return Array(blocks.dropFirst(index + 1))
    }

    private static func inkAnchor(_ stroke: PKStroke, useStart: Bool) -> CGPoint {
        if useStart, let start = stroke.path.first {
            return start.location.applying(stroke.transform)
        }
        let bounds = stroke.renderBounds
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private struct InkOccluder {
        let block: BoardBlock
        let strip: PDFPageStrip?
        let extent: CGRect
        let worldToPDF: CGAffineTransform

        init(_ block: BoardBlock) {
            self.block = block
            let filter = block.pdfSizes != nil ? PDFPageStrip(block) : nil
            let transform = block.worldToPDF
            strip = filter
            worldToPDF = transform
            let local = filter?.pages.reduce(block.frame) { $0.union($1.rect) } ?? block.frame
            extent = local.applying(transform.inverted())
        }

        private func contains(_ point: CGPoint) -> Bool {
            guard extent.contains(point) else { return false }
            if let strip { return strip.hit(point.applying(worldToPDF)) != nil }
            let center = CGPoint(x: point.x - block.frame.midX, y: point.y - block.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -block.rotation))
            return abs(center.x) <= block.frame.width / 2 && abs(center.y) <= block.frame.height / 2
        }

        static func obscures(_ stroke: PKStroke, at targetAnchor: CGPoint, useStart: Bool,
                             in overlays: [InkOccluder]) -> Bool {
            // Same-kind overlays already checked their own anchor at targetAnchor.
            // Only a mixed legacy/strip stack needs the other PencilKit coordinate.
            lazy var otherAnchor = Documents.inkAnchor(stroke, useStart: !useStart)
            return overlays.contains { overlay in
                if overlay.contains(targetAnchor) { return true }
                guard (overlay.strip != nil) != useStart else { return false }
                return otherAnchor != targetAnchor && overlay.contains(otherAnchor)
            }
        }
    }

    /// Persist a page anchor only for a selection wholly owned by one visible PDF page.
    /// Mixed/free ink keeps its world bounds; overlapping blocks obey the export ownership rule.
    static func questionPDFAnchor(_ drawing: PKDrawing, in blocks: [BoardBlock]) -> (block: String, page: Int, bounds: CGRect)? {
        let strokes = drawing.strokes
        guard let first = strokes.first else { return nil }
        let extent = drawing.bounds
        var above = [InkOccluder]()
        for block in blocks.reversed() {
            let overlay = InkOccluder(block)
            defer { above.append(overlay) }
            guard block.kind == .pdf, block.supportsMarkup, overlay.extent.intersects(extent),
                  let layout = try? PageLayout(block) else { continue }
            let useStart = layout.strip != nil
            let firstPoint = inkAnchor(first, useStart: useStart)
            guard let page = layout.owner(at: firstPoint),
                  let frame = layout.frames.first(where: { $0.index == page }),
                  !InkOccluder.obscures(first, at: firstPoint, useStart: useStart, in: above),
                  strokes.dropFirst().allSatisfy({ stroke in
                      let point = inkAnchor(stroke, useStart: useStart)
                      return layout.owner(at: point) == page &&
                          !InkOccluder.obscures(stroke, at: point, useStart: useStart, in: above)
                  }), let transform = try? layout.worldToPage(page, frame.rect) else { continue }
            let local = drawing.transformed(using: transform).bounds
            guard !local.isNull, !local.isEmpty, local.midX.isFinite, local.midY.isFinite else { return nil }
            return (block.id, page, local)
        }
        return nil
    }

    /// Match annotation export for rotated pages, continuous PDFs and page gutters.
    static func focusInk(_ block: BoardBlock, in drawing: PKDrawing, above: [BoardBlock] = [],
                         contains: (CGPoint) -> Bool = { _ in true }) -> IndexSet {
        let strip = block.pdfSizes != nil ? PDFPageStrip(block) : nil
        let transform = block.worldToPDF
        let layout = block.supportsMarkup && strip == nil ? (try? PageLayout(block)) : nil
        guard !block.supportsMarkup || strip != nil || layout != nil else { return [] }
        let occluders = above.map(InkOccluder.init)
        var indices = IndexSet()
        let useStart = strip != nil
        for (index, stroke) in drawing.strokes.enumerated() {
            let point = inkAnchor(stroke, useStart: useStart)
            if let strip, strip.hit(point.applying(transform)) == nil { continue }
            if let layout, layout.owner(at: point) == nil { continue }
            if contains(point), !InkOccluder.obscures(stroke, at: point, useStart: useStart, in: occluders) {
                indices.insert(index)
            }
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
        let overlays = above.map(InkOccluder.init)
        var strokes = drawing.strokes
        for i in strokes.indices {
            guard let start = strokes[i].path.first else { continue }
            var transform = strokes[i].transform
            let p = start.location.applying(transform)
            guard let index = before.hit(p),
                  !InkOccluder.obscures(strokes[i], at: p, useStart: true, in: overlays) else { continue }
            let old = before.pages[index].rect, new = after.pages[index].rect
            transform.tx += new.minX - old.minX
            transform.ty += new.minY - old.minY
            strokes[i].transform = transform
        }
        return PKDrawing(strokes: strokes)
    }

    /// The old iOS renderer displayed only one fitted spread. Capture that spread
    /// *before* changing geometry and keep the current page under the same camera.
    static func expandPDF(_ block: inout BoardBlock, drawing: inout PKDrawing, above: [BoardBlock] = []) throws {
        guard block.kind == .pdf, block.pdfSizes == nil else { return }
        let layout = try PageLayout(block)
        guard let pdf = layout.pdf else { throw DocumentError.pdf }
        let spread = layout.frames.reduce(CGRect.null) { $0.union($1.rect) }
        let scale = fit(spread.size, in: block.frame.size).width / spread.width
        var migrated = block
        var remaining = drawing
        try collectPageInk(&migrated, drawing: &remaining, above: above)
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
    static func collectPageInk(_ block: inout BoardBlock, drawing: inout PKDrawing,
                               above: [BoardBlock] = []) throws -> Bool {
        guard block.supportsMarkup, !drawing.strokes.isEmpty else { return false }
        let layout = try PageLayout(block)
        let occluders = above.map(InkOccluder.init)
        var retained = [PKStroke](), moved = [Int: [PKStroke]]()
        let useStart = layout.strip != nil
        for stroke in drawing.strokes {
            let point = inkAnchor(stroke, useStart: useStart)
            if let index = layout.owner(at: point),
               !InkOccluder.obscures(stroke, at: point, useStart: useStart, in: occluders) {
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

    private static func annotatedPages(_ source: BoardBlock, drawing: PKDrawing, above: [BoardBlock]) throws -> Data {
        guard source.supportsMarkup else { throw DocumentError.unsupported }
        var block = source
        var remaining = drawing
        try collectPageInk(&block, drawing: &remaining, above: above)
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

    static func annotatedPDF(_ block: BoardBlock, drawing: PKDrawing, above: [BoardBlock] = []) throws -> Data {
        if block.kind != .pdf { return try annotatedPages(block, drawing: drawing, above: above) }
        var staged = block
        var remaining = drawing
        try collectPageInk(&staged, drawing: &remaining, above: above)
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
        // Serialize the original PDF object graph with vector Ink and native appearance stamps.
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
        var lastNib: (key: PDFNib, diameter: CGFloat)?
        for stroke in drawing.strokes where !stroke.path.isEmpty && stroke.renderBounds.intersects(display) {
            try Task.checkCancellation()
            if usesInkAppearance(stroke) {
                let visible = stroke.renderBounds.insetBy(dx: -1, dy: -1).intersection(display).integral
                let bounds = visible.applying(pageTransform).standardized
                guard !visible.isEmpty, bounds.width.isFinite, bounds.height.isFinite,
                      bounds.midX.isFinite, bounds.midY.isFinite else { throw DocumentError.pdf }
                let annotation = PencilAppearance(bounds: bounds, forType: .stamp, withProperties: nil)
                annotation.ink = PKDrawing(strokes: [stroke])
                annotation.viewport = visible
                annotation.pageTransform = pageTransform
                annotation.shouldPrint = true
                page.addAnnotation(annotation)
                wrote = true
                continue
            }
            let last = CGFloat(stroke.path.count - 1)
            let ranges = stroke.visibleCenterline
            let pathTransform = stroke.transform.concatenating(pageTransform)
            let strokeScale = hypot(pathTransform.a, pathTransform.b)
            let diameter: CGFloat
            if let nib = PDFNib(stroke, transform: pathTransform) {
                if let lastNib, lastNib.key == nib {
                    diameter = lastNib.diameter
                } else {
                    diameter = autoreleasepool { nib.diameter(ink: stroke.ink) }
                    lastNib = (nib, diameter)
                }
            } else {
                let line = stroke.path.reduce(CGFloat.zero) { $0 + max($1.size.width, $1.size.height) }
                diameter = line / CGFloat(stroke.path.count)
            }
            let width = min(2048, max(0.2, diameter * strokeScale))
            let bounds = stroke.renderBounds.applying(pageTransform).standardized.insetBy(dx: -width, dy: -width)
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.minX.isFinite, bounds.minY.isFinite,
                  bounds.width <= 1_000_000, bounds.height <= 1_000_000 else { throw DocumentError.pdf }
            let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = width
            annotation.border = border
            let color = stroke.ink.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            annotation.color = color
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

    // A point's size is a brush input. Neither it nor the padded render bounds
    // reliably gives PDF /Ink the visible diameter of a round pen.
    private struct PDFNib: Equatable {
        let monoline: Bool
        let size, force, altitude, azimuth: CGFloat

        init?(_ stroke: PKStroke, transform t: CGAffineTransform) {
            // Restrict measurement to the brush sizes covered by the export
            // comparison. Some old synthetic points at size 2 render no ink.
            // usesInkAppearance already checked point opacity before this.
            guard let first = stroke.path.first, first.size.width == first.size.height,
                  first.size.width > 2, first.size.width <= 16,
                  stroke.ink.color.cgColor.alpha == 1,
                  abs(hypot(t.a, t.b) - hypot(t.c, t.d)) < 0.0001, abs(t.a * t.c + t.b * t.d) < 0.0001,
                  stroke.path.allSatisfy({ $0.size == first.size && $0.opacity == first.opacity &&
                      $0.force == first.force && $0.altitude == first.altitude && $0.azimuth == first.azimuth })
            else { return nil }
            monoline = stroke.ink.inkType == .monoline
            size = first.size.width
            force = first.force
            altitude = first.altitude
            azimuth = first.azimuth
        }

        func diameter(ink: PKInk) -> CGFloat {
            // Sample a one-point strip through the middle of a straight probe.
            // Only the probe is rendered here. The original remains a vector
            // annotation and its page transform is applied exactly once.
            let radius = ceil(size * 2)
            let points = (0...8).map { i in
                PKStrokePoint(location: CGPoint(x: CGFloat(i) * radius, y: radius), timeOffset: Double(i) / 60,
                              size: CGSize(width: size, height: size), opacity: 1, force: force,
                              azimuth: azimuth, altitude: altitude)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))
            let probe = PKDrawing(strokes: [PKStroke(ink: ink, path: path, mask: nil, randomSeed: 42)])
            let strip = CGRect(x: 4 * radius, y: 0, width: 1, height: 2 * radius)
            let scale: CGFloat = 4
            let height = Int(strip.height * scale)
            guard let image = probe.image(from: strip, scale: scale).cgImage, image.height == height,
                  let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue),
                  let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return size }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: CGFloat(height)))
            // Integrate alpha, including anti-aliased edges. Never use an
            // empty or clipped sample to hide or expand a legacy stroke.
            guard bytes[3] == 0, bytes[height * 4 - 1] == 0 else { return size }
            let coverage = (0..<height).reduce(0) { $0 + Int(bytes[$1 * 4 + 3]) }
            return coverage > 0 ? CGFloat(coverage) / (255 * scale) : size
        }
    }

    private static func usesInkAppearance(_ stroke: PKStroke) -> Bool {
        // A PDF /Ink annotation has one width and opacity. Keep simple pens
        // editable, but preserve the real PencilKit appearance of other ink.
        if stroke.mask != nil || (stroke.ink.inkType != .pen && stroke.ink.inkType != .monoline) { return true }
        guard let first = stroke.path.first else { return false }
        let width = max(first.size.width, first.size.height)
        return stroke.path.contains {
            abs(max($0.size.width, $0.size.height) - width) > max(0.1, width * 0.08) ||
                abs($0.opacity - first.opacity) > 0.02
        } || first.opacity < 0.98
    }
}

// PDFKit records this draw override as the stamp's standard appearance stream.
// The original source page, text, links and existing annotations stay intact.
private final class PencilAppearance: PDFAnnotation {
    var ink = PKDrawing()
    var viewport = CGRect.zero
    var pageTransform = CGAffineTransform.identity

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard !viewport.isEmpty else { return }
        let scale = min(3, 2048 / max(viewport.width, viewport.height))
        guard scale.isFinite, scale > 0,
              let raster = ink.image(from: viewport, scale: scale).cgImage else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(pageTransform)
        context.translateBy(x: viewport.minX, y: viewport.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(raster, in: CGRect(origin: .zero, size: viewport.size))
    }
}

/// Shared page budget across document generations. A page with changed
/// annotations must miss even if its document ID and resolution are unchanged.
struct PDFRasterCache {
    /// The PDF parser's lifetime is not the same as the immutable source's.
    /// Keep only a small descriptor in each bitmap entry, not its PDF bytes.
    struct Source: Equatable {
        let block: String
        let digest: SHA256.Digest

        init(block: String, bytes: Data) {
            self.block = block
            self.digest = SHA256.hash(data: bytes)
        }
    }

    private struct Entry {
        let document: Source?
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

    mutating func image(page: Int, edge: CGFloat, ink: Data?, document: Source? = nil) -> UIImage? {
        guard let index = entries.firstIndex(where: { $0.document == document && $0.page == page && $0.edge == edge && $0.ink == ink }) else { return nil }
        return touch(index).image
    }

    struct Level {
        let edge: CGFloat
        let image: UIImage
    }

    /// A transient image for a newly visible tile. An exact hit is already final;
    /// otherwise borrow the sharpest lower level without decoding or allocating.
    mutating func visibleLevel(page: Int, edge: CGFloat, ink: Data?, document: Source) -> Level? {
        var best: Int?
        for index in entries.indices {
            let entry = entries[index]
            guard entry.page == page, entry.edge <= edge, entry.document == document,
                  entry.ink == ink else { continue }
            if entry.edge == edge { best = index; break }
            if let best, entry.edge <= entries[best].edge { continue }
            best = index
        }
        guard let best else { return nil }
        let entry = touch(best)
        return Level(edge: entry.edge, image: entry.image)
    }

    private mutating func touch(_ index: Int) -> Entry {
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry
    }

    mutating func insert(_ image: UIImage, page: Int, edge: CGFloat, ink: Data?, document: Source? = nil) {
        guard let bitmap = image.cgImage else { return }
        let size = bitmap.bytesPerRow * bitmap.height + (ink?.count ?? 0)
        guard size <= limit else { return }
        while entries.count >= 16 || cost + size > limit { cost -= entries.removeFirst().cost }
        entries.append(Entry(document: document, page: page, edge: edge, ink: ink, image: image, cost: size))
        cost += size
    }
}

/// One worker per cache lifetime. Access moves the monotonic deadline; only an
/// explicit trim or actual expiry ends the lifetime and permits a new worker.
struct PDFRasterIdleWindow {
    enum Wake: Equatable { case stale, wait(ContinuousClock.Instant), release }

    private var generation: UInt64 = 0
    private var deadline: ContinuousClock.Instant?

    mutating func touch(at now: ContinuousClock.Instant) -> (ticket: UInt64, first: ContinuousClock.Instant)? {
        let start = deadline == nil
        let next = now + .seconds(20)
        deadline = next
        guard start else { return nil }
        generation &+= 1
        return (generation, next)
    }

    func wake(_ ticket: UInt64, at now: ContinuousClock.Instant) -> Wake {
        guard generation == ticket, let deadline else { return .stale }
        return now < deadline ? .wait(deadline) : .release
    }

    mutating func clear() { deadline = nil }
}

/// Avoid keeping a detached rasterization task alive for every off-screen file on a fast pan.
/// The actor limits peak bitmap memory and cancelled tasks skip decoding entirely.
actor DocumentRasterizer {
    static let shared = DocumentRasterizer()
    #if DEBUG
    private let onRasterStart: (@Sendable (Int) -> Void)?
    init(onRasterStart: (@Sendable (Int) -> Void)? = nil) {
        self.onRasterStart = onRasterStart
    }
    #endif
    private struct OpenFile {
        let id: String
        let bytes: Data
        let pdf: PDFDocument
        var source: PDFRasterCache.Source?
    }
    private var documents = [OpenFile]()
    private var expiry: Task<Void, Never>?
    private var idle = PDFRasterIdleWindow()

    private var pages = PDFRasterCache()

    deinit { expiry?.cancel() }

    func releasePDF() {
        idle.clear()
        expiry?.cancel()
        expiry = nil
        documents.removeAll()
        pages = PDFRasterCache()
    }

    private func extendLifetime() {
        guard let start = idle.touch(at: .now) else { return }
        expiry = Task { [weak self] in
            var next = start.first
            while !Task.isCancelled {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                // Do not hold the actor or its PDF resources across the sleep.
                guard let later = await self?.expireOrReschedule(start.ticket) else { return }
                next = later
            }
        }
    }

    private func expireOrReschedule(_ ticket: UInt64) -> ContinuousClock.Instant? {
        switch idle.wake(ticket, at: .now) {
        case .stale: return nil
        case .wait(let deadline): return deadline
        case .release: releasePDF(); return nil
        }
    }

    /// Fast path only for an already identified source. A cold miss must not hash
    /// or open a potentially large PDF just to look for a temporary placeholder.
    func visibleLevel(_ block: BoardBlock, edge: CGFloat) -> PDFRasterCache.Level? {
        guard !Task.isCancelled, block.kind == .pdf, block.mode == "single",
              let bytes = block.data,
              let source = documents.first(where: { $0.id == block.id && $0.bytes == bytes })?.source,
              let level = pages.visibleLevel(page: block.page, edge: edge,
                                             ink: block.pageInk?[block.page], document: source) else { return nil }
        extendLifetime()
        return level
    }

    func image(_ block: BoardBlock, preferredEdge: CGFloat? = nil) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let edge = preferredEdge ?? min(2048, max(512, max(block.frame.width, block.frame.height) * 2.5))
        let ink = block.pageInk?[block.page]
        var pdf: PDFDocument?
        var source: PDFRasterCache.Source?
        if block.kind == .pdf, let bytes = block.data {
            let index = documents.firstIndex { $0.id == block.id && $0.bytes == bytes }
            let cached = index.map { documents[$0] }
            if preferredEdge != nil && block.mode == "single" {
                source = cached?.source ?? PDFRasterCache.Source(block: block.id, bytes: bytes)
                guard !Task.isCancelled else { return nil }
                if let hit = pages.image(page: block.page, edge: edge, ink: ink, document: source) {
                    extendLifetime()
                    return hit
                }
            }
            let file: OpenFile
            if let index {
                var existing = documents.remove(at: index)
                if let source { existing.source = source }
                file = existing
            } else {
                guard !Task.isCancelled, let loaded = try? Documents.document(bytes) else { return nil }
                documents.removeAll { $0.id == block.id }
                file = OpenFile(id: block.id, bytes: bytes, pdf: loaded, source: source)
            }
            // One large active document may stand alone; bound retained neighbours.
            documents.append(file)
            while documents.count > 1 && (documents.count > 2 ||
                documents.reduce(0, { $0 + $1.bytes.count }) > 96 * 1024 * 1024) {
                documents.removeFirst()
            }
            pdf = file.pdf
            extendLifetime()
        }
        guard !Task.isCancelled else { return nil }
        let interval = BoardSignposts.begin("Render document page")
        defer { BoardSignposts.end("Render document page", interval) }
        #if DEBUG
        onRasterStart?(block.page)
        #endif
        let image = autoreleasepool {
            Documents.preview(block, maxSize: CGSize(width: edge, height: edge), cachedPDF: pdf)
        }
        // A corrupt/stale requested page can be clamped by the renderer. Never
        // store the result under a different page and annotation identity.
        if let source, let pdf, (0..<pdf.pageCount).contains(block.page), let image, !Task.isCancelled {
            pages.insert(image, page: block.page, edge: edge, ink: ink, document: source)
        }
        return image
    }
}

/// Admission for replaceable quality refinements of one already-displayed tile.
/// A late completion from an unmounted or replaced tile cannot drain a new generation.
struct PDFTileRefinementSlot<Request> {
    struct Work {
        let ticket: UInt64
        let request: Request
    }
    private var serial: UInt64 = 0
    private var active: UInt64?
    private var pending: Request?

    mutating func offer(_ request: Request) -> Work? {
        guard active == nil else { pending = request; return nil }
        serial &+= 1
        active = serial
        return Work(ticket: serial, request: request)
    }

    mutating func finish(_ ticket: UInt64) -> Work? {
        guard active == ticket else { return nil }
        active = nil
        guard let next = pending else { return nil }
        pending = nil
        return offer(next)
    }

    mutating func clear() { active = nil; pending = nil }
}

/// One image per page in or immediately adjacent to the viewport. A zoom tier
/// change keeps the current image visible until the replacement is ready.
@MainActor
final class PDFPageTile: UIImageView {
    private typealias Render = @MainActor () async -> Void
    private var refinements = PDFTileRefinementSlot<Render>()
    private var task: Task<Void, Never>?
    private var tier: CGFloat = 0
    private var source: Data?
    private var ink: Data?
    private var displayedInk: Data?
    private enum Neighbour { case waiting, admitted }
    private var neighbour: Neighbour?
    #if DEBUG
    var renderFixture: (scheduler: LocalWorkScheduler, worker: DocumentRasterizer)?
    var renderTask: Task<Void, Never>? { task }
    #endif

    deinit { task?.cancel() }

    func cancel() {
        refinements.clear()
        task?.cancel()
        task = nil
        neighbour = nil
    }

    func cancelNeighbour() {
        // An admitted task can still be queued on the raster actor. Leave
        // completed pixels in place and retry only the cancelled request.
        guard neighbour != nil else { return }
        cancel()
        tier = 0
    }

    private func startRefinement(_ work: PDFTileRefinementSlot<Render>.Work) {
        task = Task(priority: .userInitiated) { [weak self] in
            if !Task.isCancelled { await work.request() }
            guard let self, let next = self.refinements.finish(work.ticket) else { return }
            self.startRefinement(next)
        }
    }

    func render(_ file: BoardBlock, page: Int, edge: CGFloat, demanded: Bool) {
        let next = tier >= edge && tier < 2.2 * edge ? tier
            : min(CGFloat(2048), max(128, pow(CGFloat(2), ceil(log2(max(1, edge))))))
        let sameSource = source == file.data
        let pageInk = file.pageInk?[page]
        let promoted = demanded && neighbour == .waiting
        guard promoted || !sameSource || tier != next || ink != pageInk else { return }
        let refinementOnly = sameSource && image != nil && displayedInk == pageInk
        if !sameSource { image = nil; displayedInk = nil; source = file.data }
        // First pixels, changed content and neighbour promotions never queue
        // behind an obsolete render. Only same-content quality changes coalesce.
        let replaceable = demanded && refinementOnly && !promoted
        if replaceable { task?.cancel() } else { cancel() }
        let refineAfter = demanded && refinementOnly ? ContinuousClock.now + .milliseconds(100) : nil
        tier = next
        ink = pageInk
        neighbour = demanded ? nil : .waiting
        var leaf = file
        leaf.mode = "single"
        leaf.page = page
        leaf.pageInk = ink.map { [page: $0] }
        backgroundColor = .white
        isAccessibilityElement = true
        accessibilityLabel = file.title + " · " + String(page + 1)
        let render: Render = { [weak self] in
            #if DEBUG
            let scheduler = self?.renderFixture?.scheduler ?? LocalWorkScheduler.shared
            let worker = self?.renderFixture?.worker ?? DocumentRasterizer.shared
            #else
            let scheduler = LocalWorkScheduler.shared
            let worker = DocumentRasterizer.shared
            #endif
            var hasPermit = false
            defer { if hasPermit { scheduler.endNeighbourPDF() } }
            do {
                if !demanded {
                    try await scheduler.beginNeighbourPDF()
                    hasPermit = true
                    try Task.checkCancellation()
                    self?.neighbour = .admitted
                } else if let refineAfter {
                    // Keep the original visible while strokes are active. New
                    // visible content (including changed ink) must not wait.
                    try await Task.sleep(until: refineAfter, clock: .continuous)
                    try await scheduler.checkpoint(.thumbnail)
                }
                try Task.checkCancellation()
            } catch { return }
            if demanded, next > 128, !refinementOnly,
               let level = await worker.visibleLevel(leaf, edge: next) {
                // Awaiting the actor can span a pan, a source swap, or an ink edit.
                guard !Task.isCancelled else { return }
                self?.image = level.image
                self?.displayedInk = pageInk
                if level.edge == next { return }
            }
            guard !Task.isCancelled else { return }
            let raster = await worker.image(leaf, preferredEdge: next)
            guard !Task.isCancelled else { return }
            self?.neighbour = nil
            if let raster {
                self?.image = raster
                self?.displayedInk = pageInk
            } else { self?.tier = 0 }
        }
        if replaceable {
            if let work = refinements.offer(render) { startRefinement(work) }
        } else {
            task = Task(priority: demanded ? .userInitiated : .utility) { await render() }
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
