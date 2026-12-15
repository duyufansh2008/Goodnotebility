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

extension PKStroke {
    // A tap has no spline interval. PencilKit may return no masked ranges
    // even though the sole control point is inside the surviving mask.
    var visibleCenterline: [ClosedRange<CGFloat>] {
        guard let first = path.first else { return [] }
        guard let mask else { return [CGFloat.zero...CGFloat(path.count - 1)] }
        if path.count == 1 { return mask.contains(first.location) ? [CGFloat.zero...CGFloat.zero] : [] }
        return maskedPathRanges
    }

    // PencilKit can decode archived monoline as pen. Tag only
    // strokes whose masks describe the entire filled footprint, never imported masks.
    static let milesSolidSeed: UInt32 = 0x4D570501
    var hasMilesFootprint: Bool {
        randomSeed == Self.milesSolidSeed && mask != nil && (ink.inkType == .monoline || ink.inkType == .pen || ink.inkType == .marker)
    }
}
