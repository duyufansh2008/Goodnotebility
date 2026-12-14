import Foundation

/// Packed R-tree. Leaves are original draw-order indices. Grouping nearby rectangles
/// keeps the tree compact even for a thousand-page PDF or a very long stroke.
struct CanvasSpatialIndex {
    private struct Node {
        let bounds: CGRect
        let range: Range<Int>
    }
    private let levels: [[Node]]
    private static let fanout = 16

    init(_ bounds: [CGRect]) {
        var leaves = bounds.enumerated().compactMap { i, box -> Node? in
            guard !box.isNull, box.midX.isFinite, box.midY.isFinite else { return nil }
            return Node(bounds: box, range: i..<(i + 1))
        }
        // Sort-tile-recursive packing, then contiguous parent ranges up to the root.
        leaves.sort { $0.bounds.midX < $1.bounds.midX }
        let width = max(1, Int(ceil(sqrt(Double(leaves.count) / Double(Self.fanout))))) * Self.fanout
        for start in stride(from: 0, to: leaves.count, by: width) {
            let end = min(start + width, leaves.count)
            leaves[start..<end].sort { $0.bounds.midY < $1.bounds.midY }
        }
        var result = [leaves]
        while let children = result.last, children.count > Self.fanout {
            var parents = [Node]()
            for i in stride(from: 0, to: children.count, by: Self.fanout) {
                let range = i..<min(i + Self.fanout, children.count)
                let box = children[range].reduce(CGRect.null) { $0.union($1.bounds) }
                parents.append(Node(bounds: box, range: range))
            }
            result.append(parents)
        }
        levels = result
    }

    func candidates(in rect: CGRect) -> [Int] {
        var matches = [Int]()
        func visit(_ level: Int, _ range: Range<Int>) {
            for node in levels[level][range] where node.bounds.intersects(rect) {
                if level == 0 { matches.append(node.range.lowerBound) }
                else { visit(level - 1, node.range) }
            }
        }
        visit(levels.count - 1, levels[levels.count - 1].indices)
        matches.sort()
        return matches
    }
}

extension BoardBlock {
    /// The frame of a continuous PDF covers only its first row. The rotation
    /// pivot is still the centre of that row, even for a much wider later page.
    var canvasBounds: CGRect {
        var box = frame
        if pdfSizes != nil {
            for page in PDFPageStrip(self).pages { box = box.union(page.rect) }
        }
        return rotation == 0 ? box : box.applying(worldToPDF.inverted())
    }
}
