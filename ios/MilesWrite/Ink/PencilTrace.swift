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
    private(set) var dirtyIndex: Int?
    mutating func acknowledged() { dirtyIndex = nil }
    private var corrections = [Int: Int]()

    mutating func append(_ sample: InkSample, estimate: Int? = nil) {
        if let estimate { corrections[estimate] = samples.count }
        samples.append(sample)
    }
    mutating func revise(_ sample: InkSample, estimate: Int, final: Bool) {
        guard let i = corrections[estimate] else { return }
        dirtyIndex = min(i, dirtyIndex ?? i)
        samples[i] = sample
        if final { corrections.removeValue(forKey: estimate) }
    }
    mutating func predict(_ points: [InkSample]) { preview = points }
    mutating func finish() { preview.removeAll() }
}

/// Coalesced and estimated input. Predicted points are never appended to samples.
final class PencilTrace: UIGestureRecognizer {
    private(set) var stroke = StrokeTrace()
    private(set) var last = StrokeTrace()
    private(set) var updateCount = 0
    private weak var tracked: UITouch? {
        didSet {
            updatePencilLatency()
            if (tracked != nil) != (oldValue != nil) {
                LocalWorkScheduler.shared.contact(self, active: tracked != nil)
            }
        }
    }
    private var anchor: CGPoint?
    private var anchorTime = TimeInterval.zero
    private var trackingPencil = false
    var onUpdate: ((StrokeTrace) -> Void)?
    var onEnd: ((StrokeTrace, Bool) -> Void)?
    var includeFinger = false
    var zoom: CGFloat = 1
    var observePredictions = true {
        didSet { if !observePredictions { stroke.finish() } }
    }
    var requestsLowLatency = false {
        didSet { if oldValue != requestsLowLatency { updatePencilLatency() } }
    }
    // The closure retains the iOS 18 link only for the lifetime of a Pencil stroke.
    private var endPencilUpdates: (() -> Void)?
    var estimatedPresentationTime: TimeInterval? {
        guard #available(iOS 18.0, *), endPencilUpdates != nil, let view else { return nil }
        return UIUpdateInfo.current(for: view)?.estimatedPresentationTime
    }

    private func updatePencilLatency() {
        guard #available(iOS 18.0, *), requestsLowLatency, pencilInContact, let view else {
            endPencilUpdates?()
            endPencilUpdates = nil
            return
        }
        guard endPencilUpdates == nil else { return }
        let link = UIUpdateLink(view: view)
        link.wantsLowLatencyEventDispatch = true
        link.wantsImmediatePresentation = true
        link.isEnabled = true
        endPencilUpdates = { link.isEnabled = false }
    }

    weak var monitor: FrameMonitor?
    var trackingInput: Bool { tracked != nil }
    var pencilInContact: Bool { tracked?.type == .pencil }
    var pressureCurve = PencilPressure.standard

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
            if tracked?.type == .direct { onUpdate?(StrokeTrace()) }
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
        capture(tracked, event, ending: true)
        stroke.finish()
        last = stroke
        onEnd?(last, tracked.timestamp - anchorTime >= 0.45)
        self.tracked = nil
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let tracked, touches.contains(tracked) { cancel() }
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches {
            guard let i = touch.estimationUpdateIndex?.intValue else { continue }
            let final = touch.estimatedPropertiesExpectingUpdates.isEmpty
            let value = sample(touch)
            stroke.revise(value, estimate: i, final: final)
            last.revise(value, estimate: i, final: final)
            updateCount += 1
        }
        if tracked != nil { onUpdate?(stroke); stroke.acknowledged() }
    }

    private func cancel() {
        stroke.finish()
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
                         time: touch.timestamp, force: trackingPencil ? pressureCurve.convert(pressure) : 0.5,
                         altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: view), roll: roll)
    }
    private func capture(_ touch: UITouch, _ event: UIEvent, ending: Bool = false) {
        let start = !ending && monitor?.enabled == true ? CACurrentMediaTime() : nil
        defer {
            if let start { monitor?.recordInput(CACurrentMediaTime() - start) }
        }
        for part in event.coalescedTouches(for: touch) ?? [touch] {
            let s = sample(part)
            if let last = stroke.samples.last, s.time <= last.time { continue }
            if anchor == nil || hypot(s.point.x - anchor!.x, s.point.y - anchor!.y) * zoom > 3 {
                anchor = s.point
                anchorTime = s.time
            }
            stroke.append(s, estimate: part.estimationUpdateIndex?.intValue)
        }
        if ending { return }
        stroke.predict(observePredictions ? (event.predictedTouches(for: touch) ?? []).map(sample) : [])
        onUpdate?(stroke)
        stroke.acknowledged()
    }
}

/// Native hover and physical Pencil interactions.
@MainActor
final class PencilCursor: NSObject, UIPencilInteractionDelegate {
    private let tip = CAShapeLayer()
    private weak var canvas: PKCanvasView?
    var settings = ToolSettings()
    var tool = Instrument.pen
    private var tracker = InkModel.Cursor()
    var color = UIColor.black
    var hoverEnabled = true
    var onAction: ((UIPencilPreferredAction, CGPoint?, Bool) -> Void)?
    private(set) var hoverHeight: CGFloat?
    private(set) var rollAngle: CGFloat = 0
    private var feedback: AnyObject?

    func attach(to canvas: PKCanvasView) {
        self.canvas = canvas
        tip.lineWidth = 1.2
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
        var allowed = hoverEnabled && tool != .eraser
        if #available(iOS 17.5, *) {
            allowed = allowed && UIPencilInteraction.prefersHoverToolPreview
            rollAngle = event.rollAngle
        }
        guard allowed, event.state == .began || event.state == .changed else {
            tip.path = nil
            tracker = InkModel.Cursor()
            hoverHeight = nil
            return
        }
        hoverHeight = event.zOffset
        let p = event.location(in: canvas)
        let zoom = canvas.zoomScale
        let sample = InkSample(point: CGPoint(x: p.x / zoom, y: p.y / zoom),
                               time: ProcessInfo.processInfo.systemUptime, force: 0.5,
                               altitude: event.altitudeAngle, azimuth: event.azimuthAngle(in: canvas), roll: rollAngle)
        var model = InkModel(zoom: zoom, settings: settings, instrument: tool)
        model.frameDuration = 1 / Double(canvas.window?.screen.maximumFramesPerSecond ?? 60)
        let pose = tracker.update(sample, model: model)
        let location = CGPoint(x: pose.point.x * zoom, y: pose.point.y * zoom)
        let w = pose.width, h = pose.height, angle = pose.angle
        tip.shadowOffset = CGSize(width: cos(pose.shadowAngle) * 2, height: sin(pose.shadowAngle) * 2)
        tip.shadowOpacity = Float(min(0.35, pose.shadowScale * 0.2))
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

    func hideTip() { tip.path = nil; tracker = InkModel.Cursor() }

    func confirmShape(at point: CGPoint) {
        if #available(iOS 17.5, *) {
            (feedback as? UICanvasFeedbackGenerator)?.pathCompleted(at: point)
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onAction?(UIPencilInteraction.preferredTapAction, nil, false)
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onAction?(UIPencilInteraction.preferredTapAction, tap.hoverPose?.location, false)
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        onAction?(UIPencilInteraction.preferredSqueezeAction, squeeze.hoverPose?.location, true)
    }
}

enum PencilPressure: String, CaseIterable {
    case standard = "标准", soft = "轻触", firm = "重压"
    func convert(_ value: CGFloat) -> CGFloat {
        let p = value.isFinite ? min(1, max(0, value)) : 0.5
        switch self {
        case .standard: return p
        case .soft: return pow(p, 0.68)
        case .firm: return pow(p, 1.48)
        }
    }
}

enum PencilChoice: String, CaseIterable {
    case system = "跟随系统", quick = "快捷工具盘", eraser = "切换橡皮", previous = "上一工具"
    case palette = "画笔属性", undo = "撤销", off = "关闭"

    func resolved(_ system: UIPencilPreferredAction, squeeze: Bool) -> Self {
        guard self == .system else { return self }
        switch system {
        case .switchEraser: return .eraser
        case .switchPrevious: return .previous
        case .showColorPalette, .showInkAttributes: return .palette
        default:
            if #available(iOS 17.5, *), system == .showContextualPalette { return .quick }
            return .off
        }
    }
}
