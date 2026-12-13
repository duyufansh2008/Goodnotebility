import PencilKit

/// Grid entries contain indices into the original stroke order. Large bounds are
/// kept once instead of expanding an untrusted interchange file into millions of cells.
struct InkGrid {
    struct Cell: Hashable { let x, y: Int }
    private var cells = [Cell: [Int]]()
    private var overflow = [Int]()
    private var bounds = [CGRect]()

    private static func visit(_ rect: CGRect, _ body: (Cell) -> Void) -> Bool {
        guard !rect.isNull, !rect.isInfinite, rect.width.isFinite, rect.height.isFinite,
              abs(rect.minX) < 1e9, abs(rect.minY) < 1e9, rect.width < 131072, rect.height < 131072 else { return false }
        let x = Int(floor(rect.minX / 384))...Int(floor(rect.maxX / 384))
        let y = Int(floor(rect.minY / 384))...Int(floor(rect.maxY / 384))
        guard x.count * y.count <= 4096 else { return false }
        for i in x { for j in y { body(Cell(x: i, y: j)) } }
        return true
    }

    mutating func insert(_ rect: CGRect) {
        let index = bounds.count
        bounds.append(rect)
        if !Self.visit(rect, { cells[$0, default: []].append(index) }) { overflow.append(index) }
    }

    mutating func pop() {
        guard let rect = bounds.popLast() else { return }
        if !Self.visit(rect, { key in
            cells[key]?.removeLast()
            if cells[key]?.isEmpty == true { cells.removeValue(forKey: key) }
        }) { overflow.removeLast() }
    }

    func visible(_ rect: CGRect) -> [Int] {
        var indices = Set(overflow)
        guard Self.visit(rect, { if let items = cells[$0] { indices.formUnion(items) } })
        else { return bounds.indices.filter { bounds[$0].intersects(rect) } }
        return indices.filter { bounds[$0].intersects(rect) }.sorted()
    }
}

/// The original PKDrawing remains the persistence and native editing format.
/// While writing, the contiguous Miles suffix reuses its exact filled silhouettes.
/// PencilKit displays everything before the suffix in original stacking order.
@MainActor
final class InkTiles {
    private let layer = CALayer()
    private var grid = InkGrid()
    private var cache = [InkGrid.Cell: CALayer]()
    private var bucket: CGFloat = 0
    private var style: UIUserInterfaceStyle?
    private(set) var strokes: [PKStroke] = []

    func attach(_ canvas: PKCanvasView) {
        layer.anchorPoint = .zero
        canvas.layer.addSublayer(layer)
    }

    private func tile(_ cell: InkGrid.Cell) -> CGRect {
        let side = 384 / bucket
        return CGRect(x: CGFloat(cell.x) * side, y: CGFloat(cell.y) * side, width: side, height: side)
    }

    private func invalidate(_ region: CGRect) {
        for key in Array(cache.keys) where tile(key).intersects(region) {
            cache.removeValue(forKey: key)?.removeFromSuperlayer()
        }
    }

    func reset() {
        cache.values.forEach { $0.removeFromSuperlayer() }
        cache.removeAll()
        grid = InkGrid()
        strokes.removeAll()
    }

    func push(_ stroke: PKStroke) {
        precondition(stroke.hasMilesFootprint)
        let rect = stroke.mask!.bounds.applying(stroke.transform).insetBy(dx: -0.5, dy: -0.5)
        grid.insert(rect)
        strokes.append(stroke)
        invalidate(rect)
    }

    func pop() -> PKStroke? {
        guard let stroke = strokes.popLast() else { return nil }
        grid.pop()
        invalidate(stroke.mask!.bounds.applying(stroke.transform).insetBy(dx: -0.5, dy: -0.5))
        return stroke
    }

    func position(_ canvas: PKCanvasView) {
        guard !strokes.isEmpty, !canvas.bounds.isEmpty else { return }
        let z = canvas.zoomScale
        let rect = canvas.bounds.applying(.init(scaleX: 1 / z, y: 1 / z))
        guard z > 0, z.isFinite, abs(rect.midX) < 1e9, abs(rect.midY) < 1e9 else { return }
        let level: CGFloat = pow(CGFloat(2), ceil(log2(z)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if bucket != level || style != canvas.traitCollection.userInterfaceStyle {
            cache.values.forEach { $0.removeFromSuperlayer() }
            cache.removeAll(keepingCapacity: true)
            bucket = level
            style = canvas.traitCollection.userInterfaceStyle
        }
        layer.setAffineTransform(CGAffineTransform(scaleX: z, y: z))
        let side = 384 / bucket
        let retained = rect.insetBy(dx: -side, dy: -side)
        for key in Array(cache.keys) where !retained.intersects(tile(key)) {
            cache.removeValue(forKey: key)?.removeFromSuperlayer()
        }
        for y in Int(floor(rect.minY / side))...Int(floor(rect.maxY / side)) {
            for x in Int(floor(rect.minX / side))...Int(floor(rect.maxX / side)) {
                let key = InkGrid.Cell(x: x, y: y)
                guard cache[key] == nil else { continue }
                let frame = tile(key)
                let indices = grid.visible(frame)
                guard !indices.isEmpty else { continue }
                let piece = CALayer()
                piece.frame = frame
                let format = UIGraphicsImageRendererFormat()
                format.scale = bucket * min(2, canvas.window?.screen.scale ?? 2)
                format.preferredRange = .standard
                piece.contents = UIGraphicsImageRenderer(size: frame.size, format: format).image { output in
                    let g = output.cgContext
                    g.translateBy(x: -frame.minX, y: -frame.minY)
                    for i in indices {
                        let stroke = strokes[i]
                        guard let mask = stroke.mask else { continue }
                        g.saveGState()
                        g.concatenate(stroke.transform)
                        let color = stroke.ink.color.resolvedColor(with: canvas.traitCollection)
                        g.setFillColor(color.cgColor)
                        if stroke.ink.inkType == .marker { g.setAlpha(0.46) }
                        g.addPath(mask.cgPath)
                        g.fillPath(using: mask.usesEvenOddFillRule ? .evenOdd : .winding)
                        g.restoreGState()
                    }
                }.cgImage
                cache[key] = piece
                layer.addSublayer(piece)
            }
        }
    }
}

extension PKStroke {
    // PencilKit can decode archived monoline as pen. Tag only
    // strokes whose masks describe the entire filled footprint, never imported masks.
    static let milesSolidSeed: UInt32 = 0x4D570501
    var hasMilesFootprint: Bool {
        randomSeed == Self.milesSolidSeed && mask != nil && (ink.inkType == .monoline || ink.inkType == .pen || ink.inkType == .marker)
    }
}
