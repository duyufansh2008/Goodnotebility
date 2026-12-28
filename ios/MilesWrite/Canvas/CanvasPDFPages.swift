import PencilKit

/// Keep page hit testing and tile placement on the same cached PDF layout.
@MainActor
final class CanvasPDFPages {
    private var pdfStrips = [String: PDFPageStrip]()
    private var pdfViews = [String: [Int: PDFPageTile]]()
    private(set) var coveredByShelf = false

    func setCoveredByShelf(_ covered: Bool) {
        coveredByShelf = covered
        if covered {
            for tiles in pdfViews.values {
                for tile in tiles.values { tile.cancelNeighbour() }
            }
        }
    }

    var mountedIDs: Dictionary<String, [Int: PDFPageTile]>.Keys { pdfViews.keys }

    func invalidateLayout(_ id: String) {
        pdfStrips.removeValue(forKey: id)
    }

    func unload(_ id: String) {
        invalidateLayout(id)
        if let tiles = pdfViews.removeValue(forKey: id) {
            for tile in tiles.values { tile.cancel(); tile.removeFromSuperview() }
        }
    }

    func strip(for item: BoardBlock) -> PDFPageStrip {
        if let strip = pdfStrips[item.id] { return strip }
        let strip = PDFPageStrip(item)
        pdfStrips[item.id] = strip
        return strip
    }

    func position(_ item: BoardBlock, in viewport: CGRect, screen: CGRect, depth: CGFloat,
                  canvas: PKCanvasView, offset: CGPoint, objects: UIView, view: UIView,
                  moving: BoardBlock?, selected: String?) {
        // A decelerating scroll view can still deliver layout callbacks under
        // the shelf. Recompute demand from the actual viewport on return.
        guard !coveredByShelf else { return }
        let current = item.id == moving?.id ? moving! : item
        let z = canvas.zoomScale
        let scale = current.frame.width / item.frame.width
        let transform = CGAffineTransform(translationX: current.frame.midX, y: current.frame.midY)
            .rotated(by: current.rotation).scaledBy(x: scale, y: scale)
            .translatedBy(x: -item.frame.midX, y: -item.frame.midY)
        // Preserve the existing short look-ahead while the user is actually
        // navigating. A page about to scroll into view is demand, not idle work.
        let navigating = canvas.isDragging || canvas.isDecelerating || canvas.isZooming
        let demandRect = navigating ? viewport : screen
        let pages = strip(for: item).visible(in: viewport.applying(transform.inverted()))
        if pages.isEmpty && pdfViews[item.id] == nil { return }
        let indices = Set(pages.map { $0.index })
        var views = pdfViews.removeValue(forKey: item.id) ?? [:]
        for index in views.keys where !indices.contains(index) {
            let tile = views.removeValue(forKey: index)
            tile?.cancel()
            tile?.removeFromSuperview()
        }
        for (index, rect) in pages {
            let tile: PDFPageTile
            if let existing = views[index] { tile = existing }
            else {
                tile = PDFPageTile(frame: .zero)
                views[index] = tile
                objects.addSubview(tile)
            }
            let center = CGPoint(x: rect.midX, y: rect.midY).applying(transform)
            tile.bounds = CGRect(origin: .zero, size: rect.size)
            tile.center = CGPoint(x: center.x * z - offset.x, y: center.y * z - offset.y)
            tile.transform = CGAffineTransform(rotationAngle: current.rotation).scaledBy(x: z * scale, y: z * scale)
            tile.layer.zPosition = depth
            tile.layer.borderColor = view.tintColor.cgColor
            tile.layer.borderWidth = selected == item.id && index == item.page ? 2 / (z * scale) : 0
            // The outer viewport includes an overscan band. The transformed
            // bounding box is deliberately conservative for rotated PDFs:
            // prefer rendering a possibly visible corner to a false deferral.
            let demanded = rect.applying(transform).intersects(demandRect)
            tile.render(item, page: index, edge: max(rect.width, rect.height) * z * scale * view.traitCollection.displayScale,
                        demanded: demanded)
        }
        if !views.isEmpty { pdfViews[item.id] = views }
    }
}
