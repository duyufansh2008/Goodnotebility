import PencilKit
import os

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
        // Short eraser sweeps usually hit a single cell, already in paint order.
        if overflow.isEmpty, !rect.isNull, !rect.isInfinite, rect.width >= 0, rect.height >= 0,
           abs(rect.minX) < 1e9, abs(rect.minY) < 1e9,
           floor(rect.minX / 384) == floor(rect.maxX / 384),
           floor(rect.minY / 384) == floor(rect.maxY / 384) {
            let key = Cell(x: Int(floor(rect.minX / 384)), y: Int(floor(rect.minY / 384)))
            return cells[key]?.filter { bounds[$0].intersects(rect) } ?? []
        }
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
    private final class Bitmap {
        let layer = CALayer()
        var resolution: CGFloat = 0
        var image: CGImage? { didSet { layer.contents = image } }
    }
    private var cache = [InkGrid.Cell: Bitmap]()
    // A cached bitmap already contains the prefix in paint order. Only
    // append touches can reuse it. A mask edit, undo or paper change cannot.
    private var appends = [InkGrid.Cell: [Int]]()
    private(set) var lastPaintCount = 0
    private var empty = Set<InkGrid.Cell>()
    private var viewport = CGRect.null
    var needsLayout: Bool { viewport.isNull && !strokes.isEmpty }
    private var dirty = CGRect.null
    private var bucket: CGFloat = 0
    private var pixels: CGFloat = 0
    private(set) var underPressure = false
    private weak var currentCanvas: PKCanvasView?
    private var recovery: Task<Void, Never>?
    var pinching = false
    var focus: CGPoint?
    var busy: (() -> Bool)?
    private var upgrading: InkGrid.Cell?

    // Retain the current, editable tier while zoom is in flight. Keep the
    // number of tiles bounded even across a very large pinch.
    static func tier(_ z: CGFloat, previous: CGFloat, moving: Bool) -> CGFloat {
        // Settle on the same display edge as the live stroke, including a
        // pinch from 25% to the exact 12.5% minimum.
        if !moving && z <= InkLayout.overviewLimit { return InkLayout.overviewTier(z) }
        if moving && previous > 0 && previous < z * 2.2 && z <= previous * 2 { return previous }
        return previous >= z && previous < z * 2.2 ? previous : pow(CGFloat(2), ceil(log2(z)))
    }

    private func restoreOne() -> Bool {
        guard let canvas = currentCanvas, !strokes.isEmpty else { underPressure = false; return true }
        guard !pinching, !canvas.isZooming, !canvas.isDragging, busy?() != true,
              canvas.window != nil, !viewport.isNull, bucket > 0 else { return false }
        let target = Self.tilePixels(for: viewport.size, side: 384 / bucket,
                                     scale: canvas.window?.screen.scale ?? 2, pressure: false)
        underPressure = false
        if let key = cache.keys.first(where: { (cache[$0]?.resolution ?? target) < target && tile($0).intersects(viewport) }) {
            upgrading = key
            dirty = dirty.union(tile(key))
            position(canvas)
            upgrading = nil
            return false
        }
        pixels = target
        return true
    }
    var darkPaper = false {
        didSet {
            guard oldValue != darkPaper else { return }
            // Invalidate even while the view has empty bounds or is off-screen.
            // Preserve the editable strokes, grid and any active eraser preview.
            clearBitmaps()
        }
    }
    private(set) var strokes: [PKStroke] = []

    func attach(_ canvas: UIView) {
        layer.anchorPoint = .zero
        canvas.layer.addSublayer(layer)
    }

    private func tile(_ cell: InkGrid.Cell) -> CGRect {
        let side = 384 / bucket
        return CGRect(x: CGFloat(cell.x) * side, y: CGFloat(cell.y) * side, width: side, height: side)
    }

    private func invalidate(_ changed: CGRect, appending index: Int? = nil) {
        let padding = bucket > 0 ? InkLayout.outlineWidth(at: bucket) / 2 : 0
        let region = changed.insetBy(dx: -padding, dy: -padding)
        dirty = dirty.union(region)
        empty = empty.filter { !tile($0).intersects(region) }
        for key in Array(cache.keys) where tile(key).intersects(region) {
            if let index, preview.isEmpty {
                appends[key, default: []].append(index)
            } else {
                appends[key] = nil
                cache.removeValue(forKey: key)?.layer.removeFromSuperlayer()
            }
        }
    }

    // A drag previews changes to the same masks the user sees. Only the final
    // contact samples commit a drawing, so cancellation cannot erase ink.
    private var preview = [Int: CGPath]()
    private var processed = 0

    func cancelErase() {
        for i in preview.keys where strokes.indices.contains(i) {
            if let mask = strokes[i].mask { invalidate(mask.bounds.applying(strokes[i].transform)) }
        }
        preview.removeAll()
        processed = 0
    }

    func erase(_ trace: StrokeTrace, width: CGFloat, whole: Bool) {
        let samples = trace.samples
        if samples.isEmpty || (trace.dirtyIndex ?? processed) < processed { cancelErase() }
        guard samples.count > processed, !strokes.isEmpty else { return }
        let start = max(0, processed - 1)
        processed = samples.count
        let radius = width / 2
        let first = samples[start].point
        let line = CGMutablePath()
        line.move(to: first)
        for p in samples.dropFirst(start + 1) { line.addLine(to: p.point) }
        let sweep = line.boundingBoxOfPath.size == .zero
            ? CGPath(ellipseIn: CGRect(x: first.x - radius, y: first.y - radius, width: width, height: width), transform: nil)
            : line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        for i in grid.visible(sweep.boundingBoxOfPath) {
            let stroke = strokes[i]
            var inverse = stroke.transform.inverted()
            guard let mask = preview[i] ?? stroke.mask?.cgPath else { continue }
            guard !mask.isEmpty, let cut = sweep.copy(using: &inverse), mask.intersects(cut) else { continue }
            preview[i] = whole ? CGMutablePath() : mask.subtracting(cut)
            invalidate(whole ? mask.boundingBoxOfPath.applying(stroke.transform) : sweep.boundingBoxOfPath)
        }
    }

    // Subtracting a mask only shrinks the footprint, so the original grid is
    // still conservative. Removing a whole stroke would renumber later slots.
    var canCommitMasks: Bool { !preview.isEmpty && preview.values.allSatisfy { !$0.isEmpty } }

    func commitMasks() {
        precondition(canCommitMasks)
        for (i, path) in preview { strokes[i].mask = UIBezierPath(cgPath: path) }
        preview.removeAll(keepingCapacity: true)
        processed = 0
    }

    func erasedStrokes() -> [PKStroke]? {
        guard !preview.isEmpty else { return nil }
        return strokes.enumerated().compactMap { i, original in
            guard let path = preview[i] else { return original }
            guard !path.isEmpty else { return nil }
            var stroke = original
            stroke.mask = UIBezierPath(cgPath: path)
            return stroke
        }
    }

    func trim() {
        recovery?.cancel()
        underPressure = true
        recovery = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(20))
                while !Task.isCancelled && self != nil {
                    try await LocalWorkScheduler.shared.checkpoint(.thumbnail)
                    try Task.checkCancellation()
                    if (self?.strokes.isEmpty ?? true) || os_proc_available_memory() > 128 * 1024 * 1024 {
                        if self?.restoreOne() != false { return }
                        try await Task.sleep(for: .milliseconds(120))
                    } else { try await Task.sleep(for: .seconds(5)) }
                }
            } catch { return }
        }
        empty.removeAll()
        for key in Array(cache.keys) where !tile(key).intersects(viewport) {
            cache.removeValue(forKey: key)?.layer.removeFromSuperlayer()
            appends[key] = nil
        }
        viewport = .null
    }

    private func clearBitmaps() {
        viewport = .null
        empty.removeAll(keepingCapacity: true)
        cache.values.forEach { $0.layer.removeFromSuperlayer() }
        cache.removeAll(keepingCapacity: true)
        appends.removeAll(keepingCapacity: true)
    }

    func reset() {
        clearBitmaps()
        dirty = .null
        preview.removeAll()
        processed = 0
        grid = InkGrid()
        strokes.removeAll()
    }

    func push(_ stroke: PKStroke) {
        guard stroke.hasMilesFootprint, let mask = stroke.mask else { return }
        let rect = mask.bounds.applying(stroke.transform).insetBy(dx: -0.5, dy: -0.5)
        grid.insert(rect)
        strokes.append(stroke)
        invalidate(rect, appending: strokes.count - 1)
    }

    func pop() -> PKStroke? {
        // Undo can run while the eraser still has a preview. Its indices
        // belong to the old stack and must never follow a reused slot.
        cancelErase()
        guard let stroke = strokes.popLast() else { return nil }
        grid.pop()
        if let mask = stroke.mask { invalidate(mask.bounds.applying(stroke.transform).insetBy(dx: -0.5, dy: -0.5)) }
        return stroke
    }

    // Include the one-tile retention halo and partially visible edges. A
    // power-of-two tier can have over four times as many tiles at its low end.
    static func tilePixels(for size: CGSize, side: CGFloat, scale: CGFloat, pressure: Bool) -> CGFloat {
        let count = (ceil(size.width / side) + 3) * (ceil(size.height / side) + 3)
        let budget: CGFloat = (pressure ? 24 : 72) * 1024 * 1024
        let limit = floor(sqrt(budget / (4 * count)) / 32) * 32
        return max(32, min(384 * min(2, scale), limit))
    }

    func position(_ canvas: PKCanvasView) {
        currentCanvas = canvas
        lastPaintCount = 0
        guard !strokes.isEmpty, !canvas.bounds.isEmpty else { return }
        let z = canvas.zoomScale
        guard Board.magnification.contains(z), canvas.bounds.width <= 16384, canvas.bounds.height <= 16384 else { return }
        let rect = canvas.bounds.applying(.init(scaleX: 1 / z, y: 1 / z))
        guard abs(rect.midX) < 1e9, abs(rect.midY) < 1e9 else { return }
        let stationary = viewport == rect
        viewport = rect
        // Hysteresis on zoom-out avoids rebuilding every tile when a pinch
        // oscillates across a power of two. Zoom-in never shows a coarser tier.
        let level = Self.tier(z, previous: bucket, moving: pinching || canvas.isZooming)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let side = 384 / level
        let edge = InkLayout.outlineWidth(at: level)
        let limit = Self.tilePixels(for: rect.size, side: side, scale: canvas.window?.screen.scale ?? 2,
                                    pressure: underPressure)
        // Only increase resolution at a tier change to avoid oscillating
        // between two full tile sets near the budget threshold.
        var refresh = rect
        if bucket != level || pixels > limit || cache.values.contains(where: { $0.resolution > limit }) {
            clearBitmaps()
            viewport = rect
            pixels = limit
            bucket = level
        } else if stationary {
            // The viewport did not move. Only visit cells intersecting the
            // changed ink; do not walk every visible tile after each short mark.
            // A stroke just outside the viewport can invalidate a partly
            // visible edge tile. Include that tile when rebuilding its bitmap.
            refresh = dirty.isNull ? .null : rect.intersection(dirty.insetBy(dx: -side, dy: -side))
        }
        dirty = .null
        guard !refresh.isNull else { return }
        let interval = BoardSignposts.begin("Ink tiles")
        defer { BoardSignposts.end("Ink tiles", interval) }
        InkLayout.position(layer, in: canvas.bounds, zoom: z)
        let retained = rect.insetBy(dx: -side, dy: -side)
        empty = empty.filter { retained.intersects(tile($0)) }
        for key in Array(cache.keys) where !retained.intersects(tile(key)) {
            cache.removeValue(forKey: key)?.layer.removeFromSuperlayer()
            appends[key] = nil
        }
        let center = focus.flatMap { rect.contains($0) ? $0 : nil } ?? CGPoint(x: rect.midX, y: rect.midY)
        var work = [InkGrid.Cell]()
        for y in Int(floor(refresh.minY / side))...Int(floor(refresh.maxY / side)) {
            for x in Int(floor(refresh.minX / side))...Int(floor(refresh.maxX / side)) {
                work.append(InkGrid.Cell(x: x, y: y))
            }
        }
        func distance(_ key: InkGrid.Cell) -> CGFloat {
            let f = tile(key)
            return abs(f.midX - center.x) + abs(f.midY - center.y)
        }
        if work.count > 1 { work.sort { distance($0) < distance($1) } }
        for key in work {
                let existing = cache[key]
                let upgrade = upgrading == key || (existing?.resolution ?? pixels) < pixels
                let pending = appends.removeValue(forKey: key)
                let extra = upgrade ? nil : pending
                guard existing == nil || extra != nil || upgrade, !empty.contains(key) else { continue }
                let frame = tile(key)
                // A new level or style always goes through a complete repaint.
                let indices = extra ?? grid.visible(frame.insetBy(dx: -edge / 2, dy: -edge / 2))
                guard !indices.isEmpty else { empty.insert(key); continue }
                lastPaintCount += indices.count
                let piece = existing ?? Bitmap()
                piece.layer.frame = frame
                let format = UIGraphicsImageRendererFormat()
                piece.resolution = upgrading == key ? limit : max(piece.resolution, pixels)
                // Allocate whole pixels. At 12.5% one tile covers 3072 board
                // units, yet the renderer may only have a few hundred pixels.
                let bitmap = CGSize(width: piece.resolution, height: piece.resolution)
                let density = piece.resolution / side
                format.scale = 1
                format.preferredRange = .standard
                autoreleasepool {
                    let prior = upgrade ? nil : piece.image
                    piece.image = UIGraphicsImageRenderer(size: bitmap, format: format).image { output in
                        let g = output.cgContext
                        if let prior {
                            g.interpolationQuality = .none
                            UIImage(cgImage: prior).draw(in: CGRect(origin: .zero, size: bitmap),
                                                        blendMode: .copy, alpha: 1)
                        }
                        g.scaleBy(x: density, y: density)
                        g.translateBy(x: -frame.minX, y: -frame.minY)
                        for i in indices {
                            let stroke = strokes[i]
                            guard let mask = stroke.mask else { continue }
                            let color = Paper.displayInk(stroke.ink.color, dark: darkPaper)
                            InkLayout.paint(preview[i] ?? mask.cgPath, in: g, transform: stroke.transform,
                                            color: color.cgColor, marker: stroke.ink.inkType == .marker,
                                            evenOdd: mask.usesEvenOddFillRule, outline: edge)
                        }
                    }.cgImage
                }
                if existing == nil {
                    cache[key] = piece
                    layer.addSublayer(piece.layer)
                }
        }
    }
}

extension PKStroke {
    // PencilKit can decode archived monoline as pen. Tag only
    // strokes whose masks describe the entire filled footprint, never imported masks.
    static let milesSolidSeed: UInt32 = 0x4D570501
    var supportsMilesFootprint: Bool {
        ink.inkType == .monoline || ink.inkType == .pen || ink.inkType == .marker || ink.inkType == .fountainPen
    }
    var hasMilesFootprint: Bool {
        randomSeed == Self.milesSolidSeed && mask != nil && supportsMilesFootprint
    }
}
