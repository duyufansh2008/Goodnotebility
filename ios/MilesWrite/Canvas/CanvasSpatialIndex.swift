import Foundation
import PencilKit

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

    /// Tree traversal is spatial, not in native draw order. Consumers that
    /// remap handles to live slots sort only after applying that mapping.
    fileprivate func forEachCandidate(in rect: CGRect, _ receive: (Int) -> Void) {
        func visit(_ level: Int, _ range: Range<Int>) {
            for node in levels[level][range] where node.bounds.intersects(rect) {
                if level == 0 { receive(node.range.lowerBound) }
                else { visit(level - 1, node.range) }
            }
        }
        visit(levels.count - 1, levels[levels.count - 1].indices)
    }

    func candidates(in rect: CGRect) -> [Int] {
        var matches = [Int]()
        forEachCandidate(in: rect) { matches.append($0) }
        matches.sort()
        return matches
    }
}

/// The mutation is supplied only by a writer that knows the exact native slots.
/// No PencilKit identity is inferred from a timestamp, equal bounds or a stroke count.
enum InkSlotEdit {
    case replace(IndexSet), remove(IndexSet), append(Int)

    func fits(from old: Int, to new: Int) -> Bool {
        switch self {
        case .replace(let slots):
            return old == new && !slots.isEmpty && (slots.last ?? old) < old
        case .remove(let slots):
            return !slots.isEmpty && (slots.last ?? old) < old && old - slots.count == new
        case .append(let count):
            return count > 0 && new - old == count
        }
    }
}

/// A packed R-tree plus a bounded write overlay. A stable local handle is never
/// reused while this tree lives. Its rank among the surviving handles is the
/// current native draw-order slot. Appends therefore need no tree rebuild;
/// a deletion need not re-label every subsequent leaf. Repack lazily after
/// enough distinct edits, never on a PencilKit input callback.
final class CanvasInkSpatialIndex {
    private(set) var source: PKDrawing
    private let packed: CanvasSpatialIndex
    private var nextID: Int
    private var removed = IndexSet()
    private var overlay = [Int: CGRect]()
    private var groupMembers = [String: IndexSet]()
    static let budget = 128

    init(_ source: PKDrawing, groups: [String: String]) {
        self.source = source
        let strokes = source.strokes
        nextID = strokes.count
        packed = CanvasSpatialIndex(strokes.map(\.renderBounds))
        if !groups.isEmpty {
            for (id, stroke) in strokes.enumerated() {
                if let group = groups[stroke.groupKey] { groupMembers[group, default: []].insert(id) }
            }
        }
    }

    private func id(at slot: Int) -> Int {
        var id = slot
        for hole in removed.rangeView {
            if hole.lowerBound > id { break }
            id += hole.count
        }
        return id
    }

    private func slot(of id: Int) -> Int {
        removed.isEmpty ? id : id - removed.count(in: 0..<id)
    }

    func candidates(in box: CGRect) -> [Int] {
        if removed.isEmpty && overlay.isEmpty { return packed.candidates(in: box) }
        var result = [Int]()
        packed.forEachCandidate(in: box) { id in
            guard !removed.contains(id), overlay[id] == nil else { return }
            result.append(slot(of: id))
        }
        for (id, bounds) in overlay where bounds.intersects(box) { result.append(slot(of: id)) }
        result.sort()
        return result
    }

    func addMembers(of groups: Set<String>, to slots: inout IndexSet) {
        for group in groups {
            guard let members = groupMembers[group] else { continue }
            for id in members { slots.insert(slot(of: id)) }
        }
    }

    /// Caller published this drawing by copying the exact old native strokes and
    /// replacing only the indicated slots. Return false on any uncertainty; the
    /// caller discards this cache rather than salvaging a questionable index.
    func advance(from old: PKDrawing, to new: PKDrawing, edit: InkSlotEdit,
                 groups: [String: String]) -> Bool {
        guard source == old else { return false }
        let before = old.strokes, after = new.strokes
        guard edit.fits(from: before.count, to: after.count) else { return false }
        func updateGroup(_ id: Int, removing prior: PKStroke?, adding next: PKStroke?) {
            guard !groups.isEmpty else { return }
            let a = prior.flatMap { groups[$0.groupKey] }
            let b = next.flatMap { groups[$0.groupKey] }
            guard a != b else { return }
            if let a {
                groupMembers[a]?.remove(id)
                if groupMembers[a]?.isEmpty == true { groupMembers.removeValue(forKey: a) }
            }
            if let b { groupMembers[b, default: []].insert(id) }
        }
        // Compute the budget against the final overlay before touching it.
        // A rejected or oversized edit must never mutate the current snapshot.
        switch edit {
        case .replace(let slots):
            guard slots.count <= Self.budget else { return false }
            let ids = slots.map { id(at: $0) }
            let newEntries = ids.reduce(0) { $0 + (overlay[$1] == nil ? 1 : 0) }
            guard removed.count + overlay.count + newEntries <= Self.budget else { return false }
            for (slot, id) in zip(slots, ids) {
                overlay[id] = after[slot].renderBounds
                updateGroup(id, removing: before[slot], adding: after[slot])
            }
        case .remove(let slots):
            guard slots.count <= Self.budget - removed.count else { return false }
            let ids = slots.map { id(at: $0) }
            let removedEntries = ids.reduce(0) { $0 + (overlay[$1] == nil ? 0 : 1) }
            guard removed.count + overlay.count + slots.count - removedEntries <= Self.budget else { return false }
            for (slot, id) in zip(slots, ids) {
                removed.insert(id)
                overlay.removeValue(forKey: id)
                updateGroup(id, removing: before[slot], adding: nil)
            }
        case .append(let count):
            guard count <= Self.budget - removed.count - overlay.count,
                  count <= Int.max - nextID else { return false }
            for stroke in after.suffix(count) {
                overlay[nextID] = stroke.renderBounds
                updateGroup(nextID, removing: nil, adding: stroke)
                nextID += 1
            }
        }
        source = new
        return true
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
