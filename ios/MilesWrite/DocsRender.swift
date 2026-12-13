import PDFKit
import PencilKit
import SwiftUI

extension Documents {
    static func fit(_ source: CGSize, in target: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else { return .zero }
        let scale = min(target.width / source.width, target.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    // Use the same spread geometry for thumbnails and world-to-page ink export.
    private static func spread(_ block: BoardBlock, pdf: PDFDocument) -> [(Int, CGRect)] {
        let current = min(max(0, block.page), pdf.pageCount - 1)
        let paired = block.mode == "double"
        let first = paired ? current - current % 2 : current
        var positions: [(Int, CGRect)] = []
        var x: CGFloat = 0
        for index in first..<min(pdf.pageCount, first + (paired ? 2 : 1)) {
            guard let page = pdf.page(at: index) else { return [] }
            let size = pageSize(page)
            guard size.width >= 0.01, size.height >= 0.01, max(size.width, size.height) <= 32768 else { return [] }
            positions.append((index, CGRect(origin: CGPoint(x: x, y: 0), size: size)))
            x += size.width + 8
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

    static func preview(_ block: BoardBlock, maxSize: CGSize) -> UIImage? {
        guard maxSize.width.isFinite, maxSize.height.isFinite, min(maxSize.width, maxSize.height) >= 1 else { return nil }
        let limit = CGSize(width: min(maxSize.width, 4096), height: min(maxSize.height, 4096))
        let dimension = Int(max(limit.width, limit.height))
        switch block.kind {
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
        case .pdf:
            guard let pdf = try? document(block.data) else { return nil }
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
                    if let page = pdf.page(at: index) {
                        render(page, rect: rect, ink: block.pageInk?[index], scale: scale)
                    }
                }
            }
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

    private struct PDFLayout {
        let pdf: PDFDocument
        let frames: [(Int, CGRect)]
        let spreadSize: CGSize
        let worldToSpread: CGAffineTransform

        init(_ block: BoardBlock) throws {
            guard block.kind == .pdf, block.frame.width > 0, block.frame.height > 0,
                  block.frame.midX.isFinite, block.frame.midY.isFinite,
                  block.rotation.isFinite else { throw DocumentError.pdf }
            pdf = try Documents.document(block.data)
            guard (0..<pdf.pageCount).contains(block.page) else { throw DocumentError.pdf }
            frames = Documents.spread(block, pdf: pdf)
            guard !frames.isEmpty else { throw DocumentError.pdf }
            spreadSize = frames.reduce(CGRect.null) { $0.union($1.1) }.size
            let viewport = Documents.fit(spreadSize, in: block.frame.size)
            let scale = viewport.width / spreadSize.width
            guard scale.isFinite, scale > 0 else { throw DocumentError.pdf }
            worldToSpread = CGAffineTransform(translationX: spreadSize.width / 2, y: spreadSize.height / 2)
                .scaledBy(x: 1 / scale, y: 1 / scale)
                .rotated(by: -block.rotation)
                .translatedBy(x: -block.frame.midX, y: -block.frame.midY)
        }

        func worldToPage(_ frame: CGRect) -> CGAffineTransform {
            worldToSpread.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
        }
    }

    /// Classify a complete pen stroke by its centre. A stroke crossing a page edge stays editable
    /// as one stroke. Never duplicate it across the two pages or claim ink in the centre gutter.
    @discardableResult
    static func collectPageInk(_ block: inout BoardBlock, drawing: inout PKDrawing) throws -> Bool {
        guard block.kind == .pdf, !drawing.strokes.isEmpty else { return false }
        let layout = try PDFLayout(block)
        var retained = [PKStroke](), moved = [Int: [PKStroke]]()
        for stroke in drawing.strokes {
            let bounds = stroke.renderBounds
            let center = CGPoint(x: bounds.midX, y: bounds.midY).applying(layout.worldToSpread)
            if let index = layout.frames.first(where: { $0.1.contains(center) })?.0 {
                moved[index, default: []].append(stroke)
            } else { retained.append(stroke) }
        }
        guard !moved.isEmpty else { return false }

        // Stage all changes before committing. A damaged second page must not consume the first.
        var pageInk = block.pageInk ?? [:]
        for (index, frame) in layout.frames {
            guard let strokes = moved[index] else { continue }
            var page = try pageInk[index].map { try PKDrawing(data: $0) } ?? PKDrawing()
            let addition = PKDrawing(strokes: strokes).transformed(using: layout.worldToPage(frame))
            page.append(addition)
            pageInk[index] = page.dataRepresentation()
        }
        block.pageInk = pageInk
        drawing = PKDrawing(strokes: retained)
        return true
    }

    /// Move only the currently visible annotations back to the editable board layer.
    @discardableResult
    static func restorePageInk(_ block: inout BoardBlock, drawing: inout PKDrawing) throws -> Bool {
        guard block.kind == .pdf, var pageInk = block.pageInk, !pageInk.isEmpty else { return false }
        let layout = try PDFLayout(block)
        var updated = drawing
        var changed = false
        for (index, frame) in layout.frames {
            guard let ink = pageInk.removeValue(forKey: index) else { continue }
            let page = try PKDrawing(data: ink)
            updated.append(page.transformed(using: layout.worldToPage(frame).inverted()))
            changed = true
        }
        guard changed else { return false }
        block.pageInk = pageInk.isEmpty ? nil : pageInk
        drawing = updated
        return true
    }

    static func annotatedPDF(_ block: BoardBlock, drawing: PKDrawing) throws -> Data {
        guard let original = block.data else { throw DocumentError.pdf }
        let layout = try PDFLayout(block)
        let pdf = layout.pdf
        let frames = layout.frames
        let spreadSize = layout.spreadSize
        let worldToPage = layout.worldToSpread
        let layer = drawing.transformed(using: worldToPage)
        if layer.strokes.isEmpty && block.pageInk?.isEmpty != false { return original }
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { throw DocumentError.pdf }
            let size = pageSize(page)
            guard size.width >= 0.01, size.height >= 0.01, max(size.width, size.height) <= 32768 else {
                throw DocumentError.pdf
            }
            if let ink = block.pageInk?[index] { _ = try PKDrawing(data: ink) }
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: spreadSize))
        return renderer.pdfData { context in
            for index in 0..<pdf.pageCount {
                autoreleasepool {
                    guard let page = pdf.page(at: index) else { return }
                    let rect = CGRect(origin: .zero, size: pageSize(page))
                    let density = min(3, 4096 / max(rect.width, rect.height))
                    context.beginPage(withBounds: rect, pageInfo: [:])
                    render(page, rect: rect, ink: block.pageInk?[index], scale: density)
                    if let frame = frames.first(where: { $0.0 == index })?.1, layer.bounds.intersects(frame) {
                        layer.image(from: frame, scale: density).draw(in: rect)
                    }
                }
            }
        }
    }
}

/// Avoid keeping a detached rasterization task alive for every off-screen file on a fast pan.
/// The actor limits peak bitmap memory and cancelled tasks skip decoding entirely.
private actor DocumentRasterizer {
    static let shared = DocumentRasterizer()

    func image(_ block: BoardBlock) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let edge = min(2048, max(512, max(block.frame.width, block.frame.height) * 2.5))
        return autoreleasepool { Documents.preview(block, maxSize: CGSize(width: edge, height: edge)) }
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
            pageInk = block.pageInk
            original = block.data
        }
    }
}
