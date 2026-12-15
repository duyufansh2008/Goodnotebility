import PencilKit

enum QuestionLayout {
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
