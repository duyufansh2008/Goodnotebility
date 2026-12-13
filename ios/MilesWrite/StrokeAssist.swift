import PencilKit

extension InkModel {
    /// Build editable PencilKit geometry exclusively from the corrected samples.
    func stroke(color: UIColor, shape: Shape? = nil) -> PKStroke? {
        guard let first = points.first else { return nil }
        let controls: [PKStrokePoint]
        if let shape {
            let diameter = shapeWidth
            let vertices = shape.kind == .rectangle || shape.kind == .square
                ? shape.vertices.flatMap { [$0, $0, $0] } : shape.vertices
            controls = vertices.enumerated().map { index, p in
                PKStrokePoint(location: p, timeOffset: Double(index) * 0.005,
                              size: CGSize(width: diameter, height: diameter),
                              opacity: 1, force: first.force, azimuth: 0, altitude: .pi / 2)
            }
        } else {
            controls = points.map { point in
                let n = nib(point)
                let az = (n.angle + 4 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
                return PKStrokePoint(location: point.point, timeOffset: max(0, point.time - first.time),
                                     size: CGSize(width: 2 * n.rx, height: 2 * n.ry),
                                     opacity: 1, force: point.force, azimuth: az, altitude: point.altitude)
            }
        }
        let ink = PKInk(instrument == .marker ? .marker : .monoline, color: color)
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date()))
    }
}

/// Live paths use the Web brush equations. Only rebuild the tail or a corrected chunk.
/// PencilKit keeps the resulting strokes editable by its native eraser and lasso.
@MainActor
final class LiveInk {
    private let group = CALayer()
    private let forecast = CAShapeLayer()
    private let outline = CAShapeLayer()
    private var chunks = [CAShapeLayer]()
    private var model: InkModel?
    private var snapped: (InkModel.Shape, CGPoint)?
    private var hold: Timer?
    private var expiry: Timer?
    private let stride = 64
    private var color = UIColor.black

    func attach(to canvas: PKCanvasView) {
        canvas.layer.addSublayer(group)
        group.addSublayer(forecast)
        group.addSublayer(outline)
        outline.lineJoin = .round
        outline.lineCap = .round
        outline.fillColor = nil
    }

    func cancel() {
        hold?.invalidate()
        hold = nil
        expiry?.invalidate()
        expiry = nil
        chunks.forEach { $0.removeFromSuperlayer() }
        chunks.removeAll(keepingCapacity: true)
        forecast.path = nil
        outline.path = nil
        snapped = nil
        model = nil
    }

    func update(_ trace: StrokeTrace, in board: CanvasController) {
        guard let sample = trace.samples.last else { cancel(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if model == nil {
            let zoom = board.canvas.zoomScale
            model = InkModel(zoom: zoom, settings: board.tools, instrument: board.instrument)
            let hz = board.view.window?.screen.maximumFramesPerSecond ?? 60
            model?.frameDuration = 1 / Double(max(1, board.lowPower ? min(60, hz) : hz))
            group.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom))
            color = board.tools.color(board.instrument, on: board.paper)
            group.opacity = board.instrument == .marker ? 0.46 : 1
            forecast.fillColor = color.cgColor
        }
        if let (shape, held) = snapped {
            outline.path = shape.adjusted(from: held, to: sample.point).path
            return
        }
        let oldDeadline = model?.holdDeadline
        let dirty = model?.update(trace.samples, predictions: trace.preview,
                                  now: ProcessInfo.processInfo.systemUptime,
                                  changedFrom: trace.dirtyIndex) ?? 0
        guard let model, !model.points.isEmpty else { return }
        let count = (model.points.count + stride - 1) / stride
        while chunks.count > count { chunks.removeLast().removeFromSuperlayer() }
        let start = min(chunks.count, dirty / stride)
        for index in start..<count {
            if index == chunks.count {
                let layer = CAShapeLayer()
                layer.fillColor = color.cgColor
                group.addSublayer(layer)
                chunks.append(layer)
            }
            let lower = max(0, index * stride - 1)
            let upper = min((index + 1) * stride, model.points.count)
            chunks[index].path = model.path(model.points[lower..<upper])
        }
        expiry?.invalidate()
        if !model.predicted.isEmpty {
            forecast.path = model.path(Array(model.points.suffix(1)) + model.predicted)
            expiry = schedule(model.predictionExpiry) { live in live.forecast.path = nil }
        } else { forecast.path = nil }
        if oldDeadline != model.holdDeadline {
            hold?.invalidate()
            if board.shapeAssist, let deadline = model.holdDeadline {
                hold = schedule(deadline) { [weak board] live in
                    guard let board, let model = live.model, let tip = model.raw.last?.point,
                          let shape = model.fittedShape() else { return }
                    live.snapped = (shape, tip)
                    live.chunks.forEach { $0.isHidden = true }
                    live.forecast.path = nil
                    live.outline.strokeColor = live.color.cgColor
                    live.outline.lineWidth = model.shapeWidth
                    live.outline.path = shape.path
                    board.cursor.confirmShape(at: CGPoint(x: tip.x * model.zoom, y: tip.y * model.zoom))
                }
            }
        }
    }

    private func schedule(_ deadline: TimeInterval, _ action: @escaping @MainActor (LiveInk) -> Void) -> Timer {
        let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime),
                          repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    func finish(_ trace: StrokeTrace, in board: CanvasController) {
        defer { cancel() }
        guard var model, let end = trace.samples.last else { return }
        let held = model.holdDeadline.map { end.time >= $0 } ?? false
        model.update(trace.samples, ending: true, changedFrom: trace.dirtyIndex)
        if board.askGesture, model.inkKnot() != nil {
            board.ask = true
            return
        }
        let shape = snapped.map { $0.0.adjusted(from: $0.1, to: end.point) }
            ?? (held && board.shapeAssist ? model.fittedShape() : nil)
        guard let stroke = model.stroke(color: color, shape: shape) else { return }
        var drawing = board.canvas.drawing
        drawing.strokes.append(stroke)
        board.replaceInk(drawing)
    }
}
