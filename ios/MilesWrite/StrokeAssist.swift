import PencilKit

enum StrokeAssist {
    static func shape(_ samples: [InkSample]) -> [CGPoint]? {
        guard samples.count > 4, let a = samples.first?.point, let b = samples.last?.point else { return nil }
        let points = samples.map(\.point)
        var box = CGRect(origin: a, size: .zero)
        for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
        let length = hypot(b.x - a.x, b.y - a.y)
        let size = max(box.width, box.height)
        guard size > 12 else { return nil }
        if length > 0.8 * size {
            let dx = b.x - a.x
            let dy = b.y - a.y
            var error: CGFloat = 0
            for p in points {
                let cross = (p.x - a.x) * dy - (p.y - a.y) * dx
                error = max(error, abs(cross) / length)
            }
            if error <= max(3, 0.065 * length) { return [a, b] }
        }
        guard length < size * 0.23, min(box.width, box.height) >= 9 else { return nil }
        let normalized = points.map {
            CGPoint(x: 2 * ($0.x - box.midX) / box.width, y: 2 * ($0.y - box.midY) / box.height)
        }
        let sides = normalized.filter { max(abs($0.x), abs($0.y)) > 0.84 }
        if sides.count > normalized.count * 9 / 10 {
            return [box.origin, CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY),
                    CGPoint(x: box.minX, y: box.maxY), box.origin]
        }
        let round = normalized.filter { abs(hypot($0.x, $0.y) - 1) < 0.23 }
        guard round.count > normalized.count * 4 / 5 else { return nil }
        return (0...60).map { i in
            let angle = CGFloat(i) * .pi / 30
            return CGPoint(x: box.midX + cos(angle) * box.width / 2, y: box.midY + sin(angle) * box.height / 2)
        }
    }

    static func scribble(_ samples: [InkSample]) -> Bool {
        guard samples.count > 24, let a = samples.first, let b = samples.last, b.time - a.time < 1.6 else { return false }
        let bounds = samples.reduce(CGRect.null) { $0.union(CGRect(origin: $1.point, size: .zero)) }
        guard min(bounds.width, bounds.height) >= 9, max(bounds.width, bounds.height) < 220 else { return false }
        let length = zip(samples, samples.dropFirst()).reduce(CGFloat.zero) {
            $0 + hypot($1.0.point.x - $1.1.point.x, $1.0.point.y - $1.1.point.y)
        }
        return length > 4 * (bounds.width + bounds.height)
    }
}

extension CanvasController {
    func finishStroke(_ trace: StrokeTrace, held: Bool, initialCount: Int) {
        guard !trace.samples.isEmpty, canvas.drawing.strokes.count == initialCount + 1,
              let final = canvas.drawing.strokes.last else { return }
        if askGesture && StrokeAssist.scribble(trace.samples) {
            // Keep the user's actual stroke until they choose to undo it.
            ask = true
            return
        }
        guard held && shapeAssist, let raw = StrokeAssist.shape(trace.samples) else { return }
        var points = [raw[0]]
        for (a, b) in zip(raw, raw.dropFirst()) {
            let n = raw.count == 5 ? 12 : 1
            for i in 1...n {
                let f = CGFloat(i) / CGFloat(n)
                points.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
            }
        }
        let w = tools.width(instrument)
        let controls = points.enumerated().map { i, point in
            PKStrokePoint(location: point, timeOffset: Double(i) / 120,
                          size: CGSize(width: w, height: w), opacity: 1, force: 0.6,
                          azimuth: 0, altitude: .pi / 2)
        }
        var drawing = canvas.drawing
        drawing.strokes[initialCount] = PKStroke(ink: final.ink,
            path: PKStrokePath(controlPoints: controls, creationDate: Date()))
        replaceDrawing(drawing)
        if let end = trace.samples.last { cursor.confirmShape(at: end.point.applying(
            CGAffineTransform(scaleX: canvas.zoomScale, y: canvas.zoomScale))) }
    }

    func replaceDrawing(_ new: PKDrawing) {
        let old = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: self) { target in target.replaceDrawing(old) }
        canvas.drawing = new
        canvasViewDrawingDidChange(canvas)
    }
}
