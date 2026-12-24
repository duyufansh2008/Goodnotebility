import Foundation
import PencilKit

// Immutable snapshots cross from the canvas to background save/backup work.
struct Board: Sendable {
    // Keep the original origin for 0.1 notebooks. Expand to the right and down as needed.
    static let size = CGSize(width: 8192, height: 8192)
    static let magnification: ClosedRange<CGFloat> = 0.125...8

    var drawing = PKDrawing()
    var zoom: CGFloat = 1
    var center = CGPoint(x: size.width / 2, y: size.height / 2)
    var blocks: [BoardBlock] = []
    var paper = Paper.dots
    var pages: NotePages?
    var tools: ToolSettings = ToolSettings()
    var inkGroups: [String: String] = [:]

    // Used only by local autosave. Portable exports always contain a complete board.
    var baseline: UUID?
    // Runtime dependency only, never serialized by the native or portable codec.
    var hasSharedAssets = false
    // A local v1 checkpoint can be self-contained but cannot be imported.
    var sourceSupportsBackup = false
    var isSelfContained: Bool { !hasSharedAssets && !blocks.contains { $0.kind == .recording } }

    func offset(in viewport: CGSize) -> CGPoint {
        func axis(_ point: CGFloat, _ available: CGFloat, _ extent: CGFloat) -> CGFloat {
            min(max(0, extent * zoom - available), max(0, point * zoom - available / 2))
        }
        return CGPoint(x: axis(center.x, viewport.width, Self.size.width),
                       y: axis(center.y, viewport.height, Self.size.height))
    }
}

extension BoardStore {
    // PencilKit gives a reconstructed PKDrawing its own identity. Compare
    // actual stroke contents, taking the cheap path for shared immutable
    // PencilKit storage. Changed transforms, masks or corrections reject append.
    static func hasPrefix(_ strokes: [PKStroke], _ prefix: PKDrawing) -> Bool {
        let prior = prefix.strokes
        guard prior.count <= strokes.count else { return false }
        for i in prior.indices.reversed() {
            let a = prior[i], b = strokes[i]
            if (a as AnyObject) === (b as AnyObject) { continue }
            guard a.transform == b.transform, a.randomSeed == b.randomSeed,
                  a.ink.inkType == b.ink.inkType, a.ink.color.isEqual(b.ink.color),
                  a.mask?.cgPath == b.mask?.cgPath,
                  a.mask?.usesEvenOddFillRule == b.mask?.usesEvenOddFillRule else { return false }
            if #available(iOS 27, *), a.renderState != b.renderState || a.renderGroupID != b.renderGroupID { return false }
            let first = a.path, second = b.path
            if (first as AnyObject) === (second as AnyObject) { continue }
            guard first.creationDate == second.creationDate, first.count == second.count else { return false }
            for j in first.indices {
                let x = first[j], y = second[j]
                guard x.location == y.location, x.timeOffset == y.timeOffset,
                      x.size == y.size, x.opacity == y.opacity, x.force == y.force,
                      x.azimuth == y.azimuth, x.altitude == y.altitude,
                      x.secondaryScale == y.secondaryScale else { return false }
                if #available(iOS 26, *), x.threshold != y.threshold { return false }
                if #available(iOS 27, *), x.lateralJitter != y.lateralJitter { return false }
            }
        }
        return true
    }

    // PencilKit may report edits after the gesture ends. Verify the complete
    // stored prefix on the writer queue before journaling any native strokes.
    static func verifiedAppend(_ drawing: PKDrawing, after prefix: PKDrawing) -> [PKStroke]? {
        let count = prefix.strokes.count
        let strokes = drawing.strokes
        guard (1...128).contains(strokes.count - count),
              hasPrefix(strokes, prefix) else { return nil }
        return Array(strokes.dropFirst(count))
    }

    /// Verify against the entire last saved drawing, not just the checkpoint.
    /// An undo or a late correction to a previously journaled stroke must
    /// cause a full replacement even if the unchanged checkpoint still matches.
    static func cumulativeSuffix(_ drawing: PKDrawing, after savedNative: PKDrawing,
                                 keeping suffix: [PKStroke], origin: CGPoint) -> [PKStroke]? {
        let remaining = 128 - suffix.count
        guard remaining > 0, let additions = verifiedAppend(drawing, after: savedNative),
              additions.count <= remaining else { return nil }
        if origin == .zero { return suffix + additions }
        let tail = PKDrawing(strokes: additions).transformed(
            using: CGAffineTransform(translationX: -origin.x, y: -origin.y)).strokes
        guard tail.count == additions.count else { return nil }
        return suffix + tail
    }
}
