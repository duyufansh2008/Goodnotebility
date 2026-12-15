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
        let type: PKInkingTool.InkType = instrument == .marker ? .marker :
            (penTip == .fountain ? .fountainPen : .monoline)
        let ink = PKInk(type, color: color)
        // Keep the editable stroke, but constrain PencilKit's spline and end caps
        // to the same contact footprint that was visible before lift. All contact
        // ellipses and bridges share a winding. Avoid a path boolean operation
        // on nearly coincident curves on the input thread at every lift.
        let footprint = shape?.path.copy(strokingWithWidth: shapeWidth, lineCap: .round,
                                         lineJoin: .round, miterLimit: 1) ?? path(points)
        guard !controls.isEmpty, !footprint.isEmpty, !footprint.boundingBox.isInfinite,
              !footprint.boundingBox.isNull else { return nil }
        let mask = UIBezierPath(cgPath: footprint)
        mask.usesEvenOddFillRule = false
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date()), mask: mask, randomSeed: PKStroke.milesSolidSeed)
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
    private var metal: MetalInk? {
        didSet {
            metal?.onFirstFrame = { [weak self] source in
                guard let self, self.metal === source, self.drawingOnMetal else { return }
                self.removeFallback()
            }
        }
    }

    private func removeFallback() {
        chunks.forEach { $0.removeFromSuperlayer() }
        chunks.removeAll(keepingCapacity: true)
    }
    private var drawingOnMetal = false
    private var frameChanges = InkFrameChanges()
    private weak var canvas: UIView?
    var preferMetal = false {
        didSet {
            guard preferMetal != oldValue else { return }
            if preferMetal, let canvas {
                metal = MetalInk()
                metal?.attach(to: canvas)
            } else {
                metal?.hide()
                drawingOnMetal = false
                metal = nil
            }
        }
    }
    private var model: InkModel?
    private var previewShape: InkModel.Shape?
    private var snapped: (InkModel.Shape, CGPoint)?
    private var cue: Timer?
    private var recent: (knot: InkModel.Knot, time: TimeInterval, path: PKStrokePath)?
    private var pressed: (knot: InkModel.Knot, date: Date)?
    private var nativePrefix: PKDrawing?
    private var nativeAnchor: TimeInterval?
    private var nativeRecent: (knot: InkModel.Knot, time: TimeInterval, prefix: PKDrawing)?
    private var consumed = false
    private let prompt = UILabel()
    private let orb: UIVisualEffectView = {
        let effect: UIVisualEffect
        if #available(iOS 26.0, *) { effect = UIGlassEffect(style: .regular) }
        else { effect = UIBlurEffect(style: .systemMaterial) }
        let view = UIVisualEffectView(effect: effect)
        view.frame.size = CGSize(width: 50, height: 50)
        view.isUserInteractionEnabled = false
        view.layer.cornerRadius = 25
        view.clipsToBounds = true
        let mark = UIImageView(image: UIImage(named: "desk-assistant-mark"))
        mark.frame = view.bounds.insetBy(dx: 10, dy: 10)
        mark.tintColor = .label
        view.contentView.addSubview(mark)
        return view
    }()
    private var hold: Timer?
    private var expiry: Timer?
    private var color = UIColor.black
    private var sourceColor = UIColor.black

    var metalAttached: Bool { metal != nil && canvas != nil }
    var isActive: Bool { model != nil }

    func trimTextures() { metal?.trimTextures() }
    func prepareForDisplay() { metal?.prepare() }

    func attach(to canvas: UIView) {
        self.canvas = canvas
        if preferMetal { metal = MetalInk(); metal?.attach(to: canvas) }
        canvas.layer.addSublayer(group)
        prompt.isHidden = true
        prompt.text = NSLocalizedString("继续按住，发送画布截图", comment: "")
        prompt.font = .systemFont(ofSize: 13, weight: .medium)
        prompt.textAlignment = .center
        prompt.backgroundColor = .secondarySystemBackground
        prompt.layer.cornerRadius = 12
        prompt.clipsToBounds = true
        prompt.isUserInteractionEnabled = false
        orb.isHidden = true
        canvas.addSubview(orb)
        canvas.addSubview(prompt)
        group.addSublayer(forecast)
        group.addSublayer(outline)
        outline.lineJoin = .round
        outline.lineCap = .round
        outline.fillColor = nil
    }

    private func hideCue() {
        prompt.isHidden = true
        orb.isHidden = true
        orb.layer.removeAllAnimations()
        group.removeAnimation(forKey: "summon")
        group.isHidden = false
        if nativePrefix != nil { outline.path = nil }
    }

    private func showCue(_ knot: InkModel.Knot, in canvas: PKCanvasView) {
        let z = canvas.zoomScale
        let center = CGPoint(x: knot.center.x * z, y: knot.center.y * z)
        let bounds = canvas.bounds
        orb.center = center
        orb.isHidden = false
        prompt.sizeToFit()
        prompt.bounds.size.width += 28
        prompt.bounds.size.height += 10
        let margin = min(bounds.width / 2, prompt.bounds.width / 2 + 6)
        prompt.center = CGPoint(x: max(bounds.minX + margin, min(bounds.maxX - margin, center.x)),
                                y: center.y > bounds.maxY - 90 ? center.y - 50 : center.y + 50)
        prompt.isHidden = false
        orb.superview?.bringSubviewToFront(orb)
        prompt.superview?.bringSubviewToFront(prompt)
        UIAccessibility.post(notification: .announcement, argument: prompt.text)
        guard !UIAccessibility.isReduceMotionEnabled else { group.isHidden = true; return }
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [0.28, 1.08, 1]
        scale.keyTimes = [0, 0.7, 1]
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        let show = CAAnimationGroup()
        show.animations = [scale, appear]
        show.duration = 0.3
        show.timingFunction = CAMediaTimingFunction(name: .easeOut)
        orb.layer.add(show, forKey: "appear")
        let vanish = CABasicAnimation(keyPath: "transform")
        vanish.fromValue = NSValue(caTransform3D: group.transform)
        // The ink group's anchor is the top left of the current viewport.
        let end = CGAffineTransform(translationX: (center.x - bounds.minX) * 0.68,
                                    y: (center.y - bounds.minY) * 0.68)
            .scaledBy(x: z * 0.32, y: z * 0.32)
        vanish.toValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(end))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = group.opacity
        fade.toValue = 0
        let dissolve = CAAnimationGroup()
        dissolve.animations = [vanish, fade]
        dissolve.duration = 0.35
        dissolve.isRemovedOnCompletion = false
        dissolve.fillMode = .forwards
        group.add(dissolve, forKey: "summon")
    }

    func cancelSummon() {
        recent = nil
        nativeRecent = nil
        if nativePrefix != nil { consumed = false }
        stopCue()
    }

    private func stopCue() {
        cue?.invalidate()
        cue = nil
        hideCue()
        pressed = nil
        nativePrefix = nil
        nativeAnchor = nil
    }

    func cancel() {
        frameChanges = InkFrameChanges()
        metal?.hide()
        drawingOnMetal = false
        hold?.invalidate()
        hold = nil
        stopCue()
        consumed = false
        expiry?.invalidate()
        expiry = nil
        removeFallback()
        forecast.path = nil
        outline.path = nil
        previewShape = nil
        snapped = nil
        model = nil
    }

    // A trait transition is not an input cancellation. Retire any in-flight
    // drawable with the old color, keeping every sample of the current stroke.
    func recolor(dark: Bool) {
        guard let model, !consumed else { return }
        let next = Paper.displayInk(sourceColor, dark: dark)
        guard !next.isEqual(color) else { return }
        color = next
        metal?.hide()
        drawingOnMetal = false
        forecast.fillColor = next.cgColor
        if forecast.lineWidth > 0 { forecast.strokeColor = next.cgColor }
        outline.strokeColor = next.cgColor
        for chunk in chunks { chunk.fillColor = next.cgColor }
        if snapped == nil { renderLayers(model, dirty: 0) }
    }

    func update(_ trace: StrokeTrace, in board: CanvasController) {
        guard let sample = trace.samples.last else { cancel(); return }
        guard !consumed else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let firstContact = model == nil
        if firstContact {
            // Keep the first stroke on Core Animation if the GPU is still warming.
            let zoom = board.canvas.zoomScale
            let edge = InkLayout.outlineWidth(at: zoom)
            drawingOnMetal = edge == 0 && preferMetal && !board.lowPower && metal?.canStartStroke() == true
            model = InkModel(zoom: zoom, settings: board.tools, instrument: board.instrument)
            let hz = board.view.window?.screen.maximumFramesPerSecond ?? 60
            model?.frameDuration = 1 / Double(max(1, board.lowPower ? min(60, hz) : hz))
            InkLayout.position(group, in: board.canvas.bounds, zoom: zoom)
            sourceColor = board.tools.baseColor(board.instrument)
            color = Paper.displayInk(sourceColor, dark: board.darkPaper)
            group.opacity = board.instrument == .marker ? 0.46 : 1
            forecast.fillColor = color.cgColor
            forecast.strokeColor = edge > 0 ? color.cgColor : nil
            forecast.lineWidth = edge
            forecast.lineJoin = .round
            if board.askGesture, let last = recent, sample.time - last.time < 8,
               hypot(sample.point.x-last.knot.center.x, sample.point.y-last.knot.center.y) <= last.knot.radius + 6/zoom,
               board.lastInkDate == last.path.creationDate {
                pressed = (last.knot, last.path.creationDate)
                armAssistant(sample, in: board)
            }
            recent = nil
        }
        if let (shape, held) = snapped {
            if moved(held, sample.point, zoom: board.canvas.zoomScale) {
                cue?.invalidate()
                hideCue()
                previewShape = shape.adjusted(from: held, to: sample.point)
            } else { previewShape = shape }
            outline.path = previewShape?.path
            return
        }
        let oldDeadline = model?.holdDeadline
        let dirty = model?.update(trace.samples, predictions: trace.preview,
                                  now: ProcessInfo.processInfo.systemUptime,
                                  changedFrom: trace.dirtyIndex,
                                  presentationTime: board.trace.estimatedPresentationTime) ?? 0
        guard let model, !model.points.isEmpty else { return }
        // Every sample, including revised pressure, has been incorporated.
        // Only presentation is deferred. A tap must be visible before the first callback.
        frameChanges.invalidate(from: dirty)
        if firstContact || !board.meter.driving || board.view.window == nil {
            displayPending(interval: model.frameDuration, meter: board.meter, immediate: true)
        }
        if board.askGesture {
            if oldDeadline != model.holdDeadline {
                pressed = nil
                hideCue()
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
                    live.metal?.hide()
                    live.snapped = (shape, tip)
                    live.previewShape = shape
                    live.chunks.forEach { $0.isHidden = true }
                    live.forecast.path = nil
                    live.outline.strokeColor = live.color.cgColor
                    live.outline.lineWidth = model.shapeWidth + InkLayout.outlineWidth(at: model.zoom)
                    live.outline.path = shape.path
                    board.cursor.confirmShape(at: CGPoint(x: tip.x * model.zoom, y: tip.y * model.zoom))
                }
            }
        }
    }

    func displayPending(interval: TimeInterval, meter: FrameMonitor, immediate: Bool = false) {
        guard let dirty = frameChanges.take(), !consumed, snapped == nil else { return }
        if interval.isFinite && interval > 0 { model?.frameDuration = min(interval, 1.0 / 30) }
        guard let model, !model.points.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // A submitted GPU command may not have produced a visible frame yet.
        // Show the contact immediately, including taps and short strokes.
        if !immediate && drawingOnMetal && model.points.count > 1 {
            drawingOnMetal = metal?.draw(model, dirty: dirty, color: color, meter: meter) == true
            if drawingOnMetal { meter.submittedMetalFrame() }
        }
        if !drawingOnMetal || metal?.hasVisibleFrame != true {
            renderLayers(model, dirty: dirty)
        }
        if !model.predicted.isEmpty, model.predictionExpiry > ProcessInfo.processInfo.systemUptime,
           !(drawingOnMetal && model.instrument == .marker) {
            forecast.path = model.path(Array(model.points.suffix(1)) + model.predicted)
            if let expiry, expiry.isValid {
                expiry.fireDate = Date(timeIntervalSinceNow: max(0, model.predictionExpiry - ProcessInfo.processInfo.systemUptime))
            } else {
                expiry = schedule(model.predictionExpiry) { live in live.forecast.path = nil }
            }
        } else {
            expiry?.invalidate()
            forecast.path = nil
        }
    }

    private func renderLayers(_ model: InkModel, dirty: Int) {
        InkChunks.draw(model, in: group, layers: &chunks, color: color, dirty: dirty,
                       outline: InkLayout.outlineWidth(at: model.zoom))
    }

    private func moved(_ p: CGPoint, _ q: CGPoint, zoom: CGFloat) -> Bool {
        hypot(p.x-q.x, p.y-q.y) * zoom > 3
    }

    // PencilKit owns the actual stroke. Only inspect its real samples on a
    // pause or lift. No second prediction, shape fitting or drawing on move.
    func observeNative(_ trace: StrokeTrace, in board: CanvasController) {
        guard let sample = trace.samples.last else { cancel(); return }
        guard !consumed else { return }
        let anchor = board.trace.anchorTime
        guard nativeAnchor != anchor else { return }
        nativeAnchor = anchor
        if !orb.isHidden { hideCue() }
        pressed = nil
        if nativePrefix == nil {
            let prefix = board.canvas.drawing
            nativePrefix = prefix
            if let last = nativeRecent, sample.time - last.time < 8,
               hypot(sample.point.x - last.knot.center.x, sample.point.y - last.knot.center.y)
                    <= last.knot.radius + 6 / board.canvas.zoomScale,
               let added = BoardStore.verifiedAppend(prefix, after: last.prefix), added.count == 1,
               let stroke = added.first, last.knot.contains(stroke, zoom: board.canvas.zoomScale) {
                pressed = (last.knot, stroke.path.creationDate)
            }
            nativeRecent = nil
        }
        armAssistant(sample, in: board)
    }

    func finishNative(_ trace: StrokeTrace, in board: CanvasController) {
        defer { stopCue(); consumed = false }
        guard !consumed, let nativePrefix, let end = trace.samples.last,
              let knot = InkModel.inkKnot(in: trace.samples, zoom: board.canvas.zoomScale) else { return }
        // PencilKit may commit after the touch-end callback. Verify the new
        // stroke against this prefix only if the next press is inside the knot.
        nativeRecent = (knot, end.time, nativePrefix)
    }

    private func nativeCue(in board: CanvasController) -> InkModel.Knot? {
        let samples = board.trace.stroke.samples
        let zoom = board.canvas.zoomScale
        guard board.observesNativeKnot, board.trace.trackingInput,
              let knot = pressed?.knot ?? InkModel.inkKnot(in: samples, zoom: zoom) else { return nil }
        let path = CGMutablePath()
        path.addLines(between: samples.map(\.point))
        InkLayout.position(group, in: board.canvas.bounds, zoom: zoom)
        group.opacity = 1
        outline.strokeColor = board.cursor.color.cgColor
        outline.lineWidth = board.tools.pen
        outline.path = path
        return knot
    }

    private func consumeNative(_ prefix: PKDrawing, knot: InkModel.Knot, in board: CanvasController) {
        // Cancel only after the full hold. An early lift must remain normal ink.
        let gesture = board.canvas.drawingGestureRecognizer
        if gesture.isEnabled {
            gesture.isEnabled = false
            gesture.isEnabled = true
        }
        // Some PencilKit versions commit on cancellation. Never pop a stroke
        // based on its position alone or undo an unrelated edit.
        guard let added = BoardStore.verifiedAppend(board.canvas.drawing, after: prefix),
              added.count == 1, let stroke = added.first,
              knot.contains(stroke, zoom: board.canvas.zoomScale) else { return }
        var drawing = board.drawing
        guard drawing.strokes.last?.path.creationDate == stroke.path.creationDate else { return }
        drawing.strokes.removeLast()
        board.replaceInk(drawing)
    }

    private func armAssistant(_ sample: InkSample, in board: CanvasController, delay: Double? = nil) {
        cue?.invalidate()
        let wait = delay ?? (sample.force >= 0.68 ? 0.5 : 0.72)
        cue = schedule(sample.time + wait) { [weak board] live in
            guard let board, board.askGesture, board.trace.trackingInput else { return }
            let candidate = live.nativePrefix == nil
                ? (live.pressed?.knot ?? live.model?.inkKnot()) : live.nativeCue(in: board)
            guard let knot = candidate else { return }
            if live.drawingOnMetal, let model = live.model {
                live.metal?.hide()
                live.drawingOnMetal = false
                live.renderLayers(model, dirty: 0)
            }
            live.prompt.text = board.allowGestureScreenshot
                ? NSLocalizedString("继续按住，发送画布截图", comment: "")
                : NSLocalizedString("继续按住，打开助教", comment: "")
            live.showCue(knot, in: board.canvas)
            live.cue = live.schedule(ProcessInfo.processInfo.systemUptime + 1.15) { [weak board] current in
                guard let board, board.askGesture, board.trace.trackingInput, board.view.window != nil,
                      board.view.window?.windowScene?.activationState == .foregroundActive else { return }
                current.consumed = true
                current.metal?.hide()
                current.hideCue()
                current.chunks.forEach { $0.isHidden = true }
                current.outline.path = nil
                if let prefix = current.nativePrefix {
                    current.consumeNative(prefix, knot: knot, in: board)
                }
                if let pressed = current.pressed {
                    var drawing = board.drawing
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
        // Install the persistent tile and retire the preview in one transaction.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { cancel(); CATransaction.commit() }
        guard !consumed, let end = trace.samples.last else { return }
        if model == nil { update(trace, in: board) }
        guard var model else { return }
        model.update(trace.samples, ending: true, changedFrom: trace.dirtyIndex)
        // Commit the shape the user saw. A late timer or a lift coordinate must
        // never snap a freehand stroke or adjust the preview after the fact.
        let shape = previewShape
        guard let stroke = model.stroke(color: sourceColor, shape: shape) else { return }
        board.appendInk(stroke)
        if board.askGesture, let knot = model.inkKnot() {
            recent = (knot, end.time, stroke.path)
        }
    }
}

private extension InkModel.Knot {
    func contains(_ stroke: PKStroke, zoom: CGFloat) -> Bool {
        let tolerance = radius + 8 / zoom
        return !stroke.path.isEmpty && stroke.path.allSatisfy { point in
            let p = point.location.applying(stroke.transform)
            return abs(p.x - center.x) <= tolerance && abs(p.y - center.y) <= tolerance
        }
    }
}

@MainActor
private enum InkChunks {
    static func draw(_ model: InkModel, in group: CALayer, layers chunks: inout [CAShapeLayer],
                     color: UIColor, dirty: Int, outline: CGFloat = 0) {
        let stride = 64
        let count = (model.points.count + stride - 1) / stride
        while chunks.count > count { chunks.removeLast().removeFromSuperlayer() }
        let start = min(chunks.count, dirty / stride)
        for index in start..<count {
            if index == chunks.count {
                let layer = CAShapeLayer()
                group.addSublayer(layer)
                chunks.append(layer)
            }
            chunks[index].fillColor = color.cgColor
            let lower = max(0, index * stride - 1)
            let upper = min((index + 1) * stride, model.points.count)
            InkLayout.draw(model.path(model.points[lower..<upper]), in: chunks[index], outline: outline)
        }
    }
}

/// One input adapter for the demo canvas and the document reader. Eraser,
/// selection and ruler continue to operate on editable PKDrawing data.
@MainActor
final class EmbeddedInk {
    private let trace = PencilTrace()
    private let preview = CALayer()
    private var chunks = [CAShapeLayer]()
    private func clearPreview() {
        chunks.forEach { $0.removeFromSuperlayer() }
        chunks.removeAll(keepingCapacity: true)
        model = nil
    }
    private weak var canvas: PKCanvasView?
    private var tool: PKInkingTool?
    private var model: InkModel?

    func configure(_ view: PKCanvasView) {
        if canvas !== view {
            clearPreview()
            canvas?.removeGestureRecognizer(trace)
            canvas = view
            view.addGestureRecognizer(trace)
            view.layer.addSublayer(preview)
            trace.onUpdate = { [weak self] in self?.draw($0, ending: false) }
            trace.onEnd = { [weak self] trace, _ in self?.draw(trace, ending: true) }
        }
        let next = view.isRulerActive ? nil : view.tool as? PKInkingTool
        if next?.inkType != tool?.inkType || next?.width != tool?.width || next?.color != tool?.color {
            clearPreview()
        }
        tool = next
        trace.includeFinger = view.drawingPolicy == .anyInput
        trace.zoom = max(0.01, view.zoomScale)
        trace.needsPredictions = false
        trace.pressureCurve = PencilPressure(rawValue: UserDefaults.standard.string(forKey: "pencilPressure") ?? "") ?? .standard
        if #available(iOS 18.0, *) { view.isDrawingEnabled = next == nil }
        else { view.drawingGestureRecognizer.isEnabled = next == nil }
    }

    private func draw(_ packet: StrokeTrace, ending: Bool) {
        guard let view = canvas, let tool, !packet.samples.isEmpty else { clearPreview(); return }
        if model == nil {
            let instrument: Instrument = tool.inkType == .marker ? .marker : .pen
            model = InkModel(zoom: trace.zoom, size: tool.width, angle: 0, instrument: instrument)
            model?.frameDuration = 1 / Double(view.window?.screen.maximumFramesPerSecond ?? 60)
        }
        guard let dirty = model?.update(packet.samples, ending: ending, changedFrom: packet.dirtyIndex),
              let model else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if ending {
            clearPreview()
            guard let stroke = model.stroke(color: tool.color) else { return }
            var drawing = view.drawing
            drawing.strokes.append(stroke)
            replace(view, with: drawing)
        } else {
            InkLayout.position(preview, in: view.bounds, zoom: model.zoom)
            preview.opacity = model.instrument == .marker ? 0.46 : 1
            InkChunks.draw(model, in: preview, layers: &chunks, color: tool.color, dirty: dirty)
        }
    }

    private func replace(_ view: PKCanvasView, with drawing: PKDrawing) {
        let prior = view.drawing
        let undo = view.undoManager
        undo?.disableUndoRegistration()
        view.drawing = drawing
        undo?.enableUndoRegistration()
        undo?.registerUndo(withTarget: self) { [weak view] engine in
            if let view { engine.replace(view, with: prior) }
        }
    }
}
