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

/// Passive observer. Assistant shortcuts never cancel a PencilKit gesture
/// or delete a stroke, even when the user writes a loop and holds.
@MainActor
final class InkAssist {
    enum CuePhase { case hold, confirmation }
    private var cue: (phase: CuePhase, timer: Timer)?
    private var recent: (knot: InkModel.Knot, time: TimeInterval)?
    private var pressed: InkModel.Knot?
    private var anchor: TimeInterval?
    private var triggered = false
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
    func attach(to canvas: UIView) {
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
    }

    func cancel() {
        cue?.timer.invalidate()
        cue = nil
        hideCueIfVisible()
        pressed = nil
        anchor = nil
        triggered = false
    }

    private func hideCueIfVisible() {
        // These two views are always shown and hidden together. Normal writing
        // never shows them; do not mutate hidden layers at every new anchor.
        guard !orb.isHidden else { return }
        prompt.isHidden = true
        orb.isHidden = true
        orb.layer.removeAllAnimations()
    }

    func observe(_ trace: StrokeTrace, in board: CanvasController) {
        guard !triggered, let sample = trace.samples.last else { return }
        let next = board.trace.anchorTime
        guard anchor != next else { return }
        let first = anchor == nil
        hideCueIfVisible()
        pressed = nil
        anchor = next
        if first, let recent, sample.time - recent.time < 8,
           hypot(sample.point.x - recent.knot.center.x, sample.point.y - recent.knot.center.y)
                <= recent.knot.radius + 6 / board.canvas.zoomScale { pressed = recent.knot }
        recent = nil
        let deadline = sample.time + (sample.force >= 0.68 ? 0.5 : 0.72)
        if retimePendingHold(to: deadline) { return }
        schedule(.hold, at: deadline) { [weak board] live in
            guard let board, board.observesNativeKnot, board.trace.trackingInput,
                  let knot = live.pressed ?? InkModel.inkKnot(in: board.trace.stroke.samples,
                                                               zoom: board.canvas.zoomScale) else { return }
            live.prompt.text = board.allowGestureScreenshot
                ? NSLocalizedString("继续按住，发送画布截图", comment: "")
                : NSLocalizedString("继续按住，打开助教", tableName: "Canvas", comment: "")
            live.showCue(knot, in: board)
            live.schedule(.confirmation, at: ProcessInfo.processInfo.systemUptime + 1.15) { [weak board] current in
                guard let board, board.observesNativeKnot, board.trace.trackingInput,
                      board.view.window?.windowScene?.activationState == .foregroundActive else { return }
                current.cancel()
                current.triggered = true
                board.summonCenter = knot.center
                board.ask = true
            }
        }
    }

    func finish(_ trace: StrokeTrace, in board: CanvasController) {
        guard !triggered, let sample = trace.samples.last,
              let knot = InkModel.inkKnot(in: trace.samples, zoom: board.canvas.zoomScale) else { return }
        recent = (knot, sample.time)
    }

    private func showCue(_ knot: InkModel.Knot, in board: CanvasController) {
        let canvas = board.canvas
        let z = canvas.zoomScale
        let center = CGPoint(x: (knot.center.x + board.inkOrigin.x) * z, y: (knot.center.y + board.inkOrigin.y) * z)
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
        guard !UIAccessibility.isReduceMotionEnabled else { return }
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
    }

    private func fireDate(for deadline: TimeInterval) -> Date {
        Date(timeIntervalSinceNow: max(0, deadline - ProcessInfo.processInfo.systemUptime))
    }

    // Change only the first-stage timer. Movement after the prompt appears
    // must cancel its confirmation action and start a fresh hold instead.
    func retimePendingHold(to deadline: TimeInterval) -> Bool {
        guard let cue, cue.phase == .hold, cue.timer.isValid else { return false }
        cue.timer.fireDate = fireDate(for: deadline)
        return true
    }

    @discardableResult
    func schedule(_ phase: CuePhase, at deadline: TimeInterval,
                  _ action: @escaping @MainActor (InkAssist) -> Void) -> Timer {
        cue?.timer.invalidate()
        let timer = Timer(fire: fireDate(for: deadline), interval: 0, repeats: false) { [weak self] fired in
            let identity = ObjectIdentifier(fired)
            MainActor.assumeIsolated {
                guard let self, let pending = self.cue, ObjectIdentifier(pending.timer) == identity else { return }
                self.cue = nil
                action(self)
            }
        }
        cue = (phase, timer)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

}
