import PencilKit

enum QuestionLayout {
    /// Retain just the removed face's geometry, never the note, answers or ink.
    /// Use all committed blocks, including cards hidden by the current filter.
    struct Placement {
        private let faceID: String
        private let frame: CGRect
        private let rotation: CGFloat
        private let depth: Int
        private let overlaps: Set<String>

        init?(cardID: UUID, blocks: [BoardBlock]) {
            let id = "q-" + cardID.uuidString
            guard let index = blocks.firstIndex(where: { $0.id == id }) else { return nil }
            let face = blocks[index]
            guard face.kind == .text, face.valid else { return nil }
            faceID = id
            frame = face.frame
            rotation = face.rotation
            depth = index
            let bounds = face.canvasBounds
            overlaps = Set(blocks.lazy.filter { $0.id != id && $0.canvasBounds.intersects(bounds) }.map(\.id))
        }

        func restore(into blocks: inout [BoardBlock], from additions: inout [TutorMistake]) {
            guard let index = additions.firstIndex(where: { $0.faceID == faceID }) else { return }
            let face = BoardBlock(id: faceID, kind: .text, frame: frame, rotation: rotation)
            let bounds = face.canvasBounds
            // Existing ink and intentional overlaps belong here. A newly placed
            // object, even a filtered-out card, takes precedence over a vacancy.
            guard !blocks.contains(where: { $0.canvasBounds.intersects(bounds) && !overlaps.contains($0.id) }) else {
                return
            }
            blocks.insert(face, at: min(depth, blocks.count))
            additions.remove(at: index)
        }
    }

    // Reserve an open gutter below each tile for handwriting. Only fill
    // unoccupied positions. Changing filters never rearranges a notebook.
    static func place(_ cards: [TutorMistake], into blocks: inout [BoardBlock], drawing: PKDrawing) {
        let frames = blocks.map(\.canvasBounds) + drawing.strokes.map(\.renderBounds)
        let index = CanvasSpatialIndex(frames)
        var ordinal = 0
        for card in cards {
            var rect: CGRect
            repeat {
                let x = 3692 + 420 * (ordinal % 2)
                let y = 3860 + 384 * (ordinal / 2)
                rect = CGRect(x: x, y: y, width: 388, height: 244)
                ordinal += 1
            } while index.candidates(in: rect).contains(where: { frames[$0].intersects(rect) })
            blocks.append(BoardBlock(id: card.faceID, kind: .text, frame: rect))
        }
    }

    static func movingInk(_ drawing: PKDrawing, from old: BoardBlock, to new: BoardBlock) -> PKDrawing? {
        let original = CGAffineTransform(translationX: -old.frame.midX, y: -old.frame.midY)
            .concatenating(CGAffineTransform(rotationAngle: -old.rotation))
        let rect = CGRect(x: -old.frame.width / 2, y: -old.frame.height / 2, width: old.frame.width, height: old.frame.height)
        let mapping = original.concatenating(CGAffineTransform(scaleX: new.frame.width / old.frame.width,
                                                               y: new.frame.height / old.frame.height))
            .concatenating(CGAffineTransform(rotationAngle: new.rotation))
            .concatenating(CGAffineTransform(translationX: new.frame.midX, y: new.frame.midY))
        var result = drawing, changed = false
        for i in drawing.strokes.indices {
            let stroke = drawing.strokes[i]
            guard rect.contains(stroke.renderBounds.applying(original)) else { continue }
            result.strokes[i].transform = stroke.transform.concatenating(mapping)
            changed = true
        }
        return changed ? result : nil
    }
}
