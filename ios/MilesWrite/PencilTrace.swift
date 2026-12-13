import PencilKit
import UIKit

struct InkSample: Codable, Equatable {
    let point: CGPoint
    let time: TimeInterval
    let force, altitude, azimuth, roll: CGFloat
}

struct StrokeTrace {
    private(set) var samples: [InkSample] = []
    private(set) var preview: [InkSample] = []
    private var corrections = [Int: Int]()

    mutating func append(_ sample: InkSample, estimate: Int? = nil) {
        if let estimate { corrections[estimate] = samples.count }
        samples.append(sample)
    }
    mutating func revise(_ sample: InkSample, estimate: Int, final: Bool) {
        guard let i = corrections[estimate] else { return }
        samples[i] = sample
        if final { corrections.removeValue(forKey: estimate) }
    }
    mutating func predict(_ points: [InkSample]) { preview = points }
    mutating func finish() { preview.removeAll() }
}

/// Passively observes PencilKit's input stream. No synthetic stroke is committed.
final class PencilTrace: UIGestureRecognizer {
    private(set) var stroke = StrokeTrace()
    private(set) var last = StrokeTrace()
    private(set) var updateCount = 0
    private weak var tracked: UITouch?
    private var anchor: CGPoint?
    private var anchorTime = TimeInterval.zero
    private var trackingPencil = false
    var onUpdate: ((StrokeTrace) -> Void)?
    var onEnd: ((StrokeTrace, Bool) -> Void)?
    var includeFinger = false
    var zoom: CGFloat = 1
    var observePredictions = true

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
    }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func reset() {
        tracked = nil
        super.reset()
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let pen = touches.first(where: { $0.type == .pencil }) {
            tracked = pen
        } else if tracked?.type == .pencil { return }
        else if includeFinger && tracked == nil && touches.count == 1 && touches.first?.type == .direct {
            tracked = touches.first
        } else { cancel(); return }
        guard let tracked else { return }
        trackingPencil = tracked.type == .pencil
        stroke = StrokeTrace()
        anchor = nil
        capture(tracked, event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let tracked, touches.contains(tracked) { capture(tracked, event) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        capture(tracked, event)
        stroke.finish()
        last = stroke
        onEnd?(last, tracked.timestamp - anchorTime >= 0.44)
        self.tracked = nil
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancel() }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches {
            guard let i = touch.estimationUpdateIndex?.intValue else { continue }
            let final = touch.estimatedPropertiesExpectingUpdates.isEmpty
            let value = sample(touch)
            stroke.revise(value, estimate: i, final: final)
            last.revise(value, estimate: i, final: final)
            updateCount += 1
        }
        if tracked != nil { onUpdate?(stroke) }
    }

    private func cancel() {
        tracked = nil
        onUpdate?(StrokeTrace())
        state = .failed
    }
    private func sample(_ touch: UITouch) -> InkSample {
        let point = touch.preciseLocation(in: view)
        var roll: CGFloat = 0
        if #available(iOS 17.5, *), trackingPencil { roll = touch.rollAngle }
        let pressure = touch.maximumPossibleForce > 0 ? touch.force / touch.maximumPossibleForce : 0.5
        return InkSample(point: CGPoint(x: point.x / zoom, y: point.y / zoom),
                         time: touch.timestamp, force: min(1, max(0, pressure)),
                         altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: view), roll: roll)
    }
    private func capture(_ touch: UITouch, _ event: UIEvent) {
        for part in event.coalescedTouches(for: touch) ?? [touch] {
            let s = sample(part)
            if let last = stroke.samples.last, s.time <= last.time { continue }
            if anchor == nil || hypot(s.point.x - anchor!.x, s.point.y - anchor!.y) * zoom > 6 {
                anchor = s.point
                anchorTime = s.time
            }
            stroke.append(s, estimate: part.estimationUpdateIndex?.intValue)
        }
        stroke.predict(observePredictions ? (event.predictedTouches(for: touch) ?? []).map(sample) : [])
        onUpdate?(stroke)
    }
}

/// Mutate only two layers while hovering or drawing, independent of SwiftUI layout.
@MainActor
final class PencilCursor: NSObject, UIPencilInteractionDelegate {
    private let tip = CAShapeLayer()
    private let trail = CAShapeLayer()
    private weak var canvas: PKCanvasView?
    var size: CGFloat = 3
    var color = UIColor.black
    var hoverEnabled = true
    var onAction: ((UIPencilPreferredAction, CGPoint?) -> Void)?
    private(set) var hoverHeight: CGFloat?
    private(set) var rollAngle: CGFloat = 0
    private var feedback: AnyObject?

    func attach(to canvas: PKCanvasView) {
        self.canvas = canvas
        tip.lineWidth = 1.2
        trail.fillColor = nil
        trail.lineJoin = .round
        trail.lineCap = .round
        canvas.layer.addSublayer(trail)
        canvas.layer.addSublayer(tip)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovering(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.cancelsTouchesInView = false
        canvas.addGestureRecognizer(hover)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        canvas.addInteraction(pencil)
        if #available(iOS 17.5, *) { feedback = UICanvasFeedbackGenerator(view: canvas) }
    }

    @objc private func hovering(_ event: UIHoverGestureRecognizer) {
        guard let canvas else { return }
        var allowed = hoverEnabled
        if #available(iOS 17.5, *) {
            allowed = allowed && UIPencilInteraction.prefersHoverToolPreview
            rollAngle = event.rollAngle
        }
        guard allowed, event.state == .began || event.state == .changed else {
            tip.path = nil
            hoverHeight = nil
            return
        }
        hoverHeight = event.zOffset
        let location = event.location(in: canvas)
        let w = max(6, size * canvas.zoomScale)
        let h = max(4, w * max(0.35, sin(event.altitudeAngle)))
        let angle = event.azimuthAngle(in: canvas) + rollAngle
        let path = UIBezierPath(ovalIn: CGRect(x: -w/2, y: -h/2, width: w, height: h))
        path.apply(CGAffineTransform(translationX: location.x, y: location.y).rotated(by: angle))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tip.fillColor = color.withAlphaComponent(0.25).cgColor
        tip.strokeColor = color.cgColor
        tip.opacity = Float(1 - min(1, max(0, event.zOffset)) * 0.6)
        tip.path = path.cgPath
        CATransaction.commit()
    }

    func preview(_ stroke: StrokeTrace) {
        tip.path = nil
        guard let canvas, let end = stroke.samples.last, !stroke.preview.isEmpty else {
            trail.path = nil
            return
        }
        let z = canvas.zoomScale
        let path = UIBezierPath()
        path.move(to: end.point)
        for point in stroke.preview.prefix(6) where point.time - end.time <= 0.018 {
            path.addLine(to: point.point)
        }
        path.apply(CGAffineTransform(scaleX: z, y: z))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trail.path = path.cgPath
        trail.lineWidth = max(1, size * z * (0.35 + end.force))
        trail.strokeColor = color.withAlphaComponent(0.35).cgColor
        CATransaction.commit()
        // UIKit can pause input delivery at rest. Never leave an old prediction on screen.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(clearTrail), object: nil)
        perform(#selector(clearTrail), with: nil, afterDelay: 0.028, inModes: [.common])
    }

    @objc func clearTrail() { trail.path = nil }

    func confirmShape(at point: CGPoint) {
        if #available(iOS 17.5, *) {
            (feedback as? UICanvasFeedbackGenerator)?.pathCompleted(at: point)
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onAction?(UIPencilInteraction.preferredTapAction, nil)
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onAction?(UIPencilInteraction.preferredTapAction, tap.hoverPose?.location)
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        onAction?(UIPencilInteraction.preferredSqueezeAction, squeeze.hoverPose?.location)
    }
}
