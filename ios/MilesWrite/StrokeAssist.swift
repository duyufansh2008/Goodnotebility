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
    private var cue: Timer?
    private var recent: (knot: InkModel.Knot, time: TimeInterval, path: PKStrokePath)?
    private var pressed: (knot: InkModel.Knot, date: Date)?
    private var consumed = false
    private let prompt = UILabel()
    private var hold: Timer?
    private var expiry: Timer?
    private let stride = 64
    private var color = UIColor.black

    func attach(to canvas: PKCanvasView) {
        canvas.layer.addSublayer(group)
        prompt.isHidden = true
        prompt.text = NSLocalizedString("继续按住，发送画布截图", comment: "")
        prompt.font = .systemFont(ofSize: 13, weight: .medium)
        prompt.textAlignment = .center
        prompt.backgroundColor = .secondarySystemBackground
        prompt.layer.cornerRadius = 12
        prompt.clipsToBounds = true
        prompt.isUserInteractionEnabled = false
        canvas.addSubview(prompt)
        group.addSublayer(forecast)
        group.addSublayer(outline)
        outline.lineJoin = .round
        outline.lineCap = .round
        outline.fillColor = nil
    }

    func cancel() {
        hold?.invalidate()
        hold = nil
        cue?.invalidate()
        cue = nil
        prompt.isHidden = true
        pressed = nil
        consumed = false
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
        guard !consumed else { return }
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
            if board.askGesture, let last = recent, sample.time - last.time < 8,
               hypot(sample.point.x-last.knot.center.x, sample.point.y-last.knot.center.y) <= last.knot.radius + 6/zoom,
               board.canvas.drawing.strokes.last?.path.creationDate == last.path.creationDate {
                pressed = (last.knot, last.path.creationDate)
                armAssistant(sample, in: board)
            }
            recent = nil
        }
        if let (shape, held) = snapped {
            if moved(held, sample.point, zoom: board.canvas.zoomScale) {
                cue?.invalidate()
                prompt.isHidden = true
                outline.path = shape.adjusted(from: held, to: sample.point).path
            } else { outline.path = shape.path }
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
        if board.askGesture {
            if oldDeadline != model.holdDeadline {
                pressed = nil
                prompt.isHidden = true
                armAssistant(sample, in: board)
            } else if sample.force >= 0.68, prompt.isHidden, let cue,
                      cue.fireDate.timeIntervalSinceNow > 0.24 {
                armAssistant(sample, in: board, delay: 0.24)
            }
        }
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

    private func moved(_ p: CGPoint, _ q: CGPoint, zoom: CGFloat) -> Bool {
        hypot(p.x-q.x, p.y-q.y) * zoom > 3
    }

    private func armAssistant(_ sample: InkSample, in board: CanvasController, delay: Double? = nil) {
        cue?.invalidate()
        let wait = delay ?? (sample.force >= 0.68 ? 0.5 : 0.72)
        cue = schedule(sample.time + wait) { [weak board] live in
            guard let board, board.askGesture, let model = live.model,
                  let knot = live.pressed?.knot ?? model.inkKnot() else { return }
            let bounds = board.canvas.bounds
            let x = min(bounds.maxX-116, max(bounds.minX+116, knot.center.x * model.zoom))
            let y = knot.center.y * model.zoom
            live.prompt.frame = CGRect(x: x-110, y: y + (y > bounds.maxY-90 ? -68 : 34), width: 220, height: 34)
            live.prompt.isHidden = false
            board.canvas.bringSubviewToFront(live.prompt)
            live.cue = live.schedule(ProcessInfo.processInfo.systemUptime + 1.15) { [weak board] current in
                guard let board, board.askGesture, board.view.window != nil,
                      board.view.window?.windowScene?.activationState == .foregroundActive else { return }
                current.consumed = true
                current.prompt.isHidden = true
                current.chunks.forEach { $0.isHidden = true }
                current.outline.path = nil
                if let pressed = current.pressed {
                    var drawing = board.canvas.drawing
                    guard drawing.strokes.last?.path.creationDate == pressed.date else { return }
                    _ = drawing.strokes.popLast()
                    board.replaceInk(drawing)
                }
                board.summonCenter = knot.center
                board.ask = true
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
        guard !consumed, var model, let end = trace.samples.last else { return }
        let held = model.holdDeadline.map { end.time >= $0 } ?? false
        model.update(trace.samples, ending: true, changedFrom: trace.dirtyIndex)
        let shape = snapped.map { fit, held in
            moved(held, end.point, zoom: model.zoom) ? fit.adjusted(from: held, to: end.point) : fit
        } ?? (held && board.shapeAssist ? model.fittedShape() : nil)
        guard let stroke = model.stroke(color: color, shape: shape) else { return }
        var drawing = board.canvas.drawing
        drawing.strokes.append(stroke)
        if board.askGesture, let knot = model.inkKnot() {
            recent = (knot, end.time, stroke.path)
        }
        board.replaceInk(drawing)
    }
}
