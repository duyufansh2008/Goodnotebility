import CoreGraphics
import Foundation
import QuartzCore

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

/// Scalar port of canvas.ts and ink.ts. Positions are in board units, angles in radians,
/// and all timestamps in monotonic seconds. Only the Web formulas use milliseconds.
struct InkModel {
    static func isBlack(red: CGFloat, green: CGFloat, blue: CGFloat) -> Bool {
        let rgb = ((red * 255).rounded(), (green * 255).rounded(), (blue * 255).rounded())
        return rgb == (0, 0, 0) || rgb == (21, 23, 22)
    }

    struct Nib {
        let rx: CGFloat
        let ry: CGFloat
        let angle: CGFloat

        // The support point on the rotated ellipse in the supplied normal direction.
        func support(nx: CGFloat, ny: CGFloat) -> CGPoint {
            let c = cos(angle), s = sin(angle)
            let u = nx * c + ny * s
            let v = ny * c - nx * s
            let distance = hypot(rx * u, ry * v)
            guard distance > 0 else { return .zero }
            let a = rx * rx * u / distance
            let b = ry * ry * v / distance
            return CGPoint(x: c * a - s * b, y: s * a + c * b)
        }
    }

    enum PenTip { case pencil, monoline, fountain }
    private(set) var penTip = PenTip.pencil
    let zoom: CGFloat
    let size: CGFloat
    let angle: CGFloat
    let instrument: Instrument
    var frameDuration: TimeInterval = 1.0 / 60
    private(set) var raw = [InkSample]()
    private(set) var points = [InkSample]()
    private(set) var predicted = [InkSample]()
    private(set) var stableCount = 0
    private(set) var predictionExpiry: TimeInterval = 0
    private(set) var holdDeadline: TimeInterval?

    // Track source indexes separately because coalesced packets often repeat their parent.
    private var consumed = 0
    private var sourceIndexes = [Int]()
    private var holdAnchor = 0
    private var holdSourceCount = 0

    init(zoom: CGFloat, settings: ToolSettings, instrument: Instrument) {
        self.init(zoom: zoom, size: settings.width(instrument),
                  angle: settings.angle * .pi / 180, instrument: instrument)
        if instrument == .pen {
            switch settings.style {
            case "单线": penTip = .monoline
            case "毛笔": penTip = .fountain
            default: break
            }
        }
    }

    init(zoom: CGFloat, size: CGFloat, angle: CGFloat, instrument: Instrument) {
        self.zoom = zoom.isFinite && zoom > 0 ? zoom : 1
        self.size = size
        self.angle = angle
        self.instrument = instrument
    }

    /// Accept a cumulative coalesced trace. When UIKit corrects estimated properties provide
    /// the first corrected source index. Returns the first dirty point (include its predecessor
    /// when joining segments). Only the pen's newest real sample depends on the next callback.
    @discardableResult
    mutating func update(_ samples: [InkSample], predictions: [InkSample] = [], now: TimeInterval? = nil,
                         ending: Bool = false, changedFrom: Int? = nil, presentationTime: TimeInterval? = nil) -> Int {
        let first = max(0, min(consumed, samples.count, changedFrom ?? consumed))
        if first < consumed {
            while let last = sourceIndexes.last, last >= first {
                sourceIndexes.removeLast()
                raw.removeLast()
            }
            if holdSourceCount > raw.count {
                holdAnchor = 0
                holdSourceCount = 0
                holdDeadline = nil
                for index in raw.indices { trackHold(index) }
            }
        }

        let previousCount = raw.count
        for index in first..<samples.count {
            let sample = samples[index]
            guard sample.point.x.isFinite, sample.point.y.isFinite, sample.time.isFinite else { continue }
            // UIKit can reset the entire Pencil pose on lift. A final position is
            // still valuable, but a phony horizontal nib there makes a large blob.
            let contact = ending && sample.force == 0 ? (raw.last ?? sample) : sample
            let force = contact.force.isFinite ? min(1, max(0, contact.force)) : 0.5
            let current = InkSample(point: sample.point, time: sample.time, force: force,
                                    altitude: contact.altitude.isFinite ? min(.pi / 2, max(0, contact.altitude)) : .pi / 2,
                                    azimuth: contact.azimuth.isFinite ? contact.azimuth : 0,
                                    roll: contact.roll.isFinite ? contact.roll : 0)
            if let previous = raw.last {
                if previous.time > current.time { continue }
                if previous.point == current.point && previous.force == current.force &&
                    previous.altitude == current.altitude && previous.azimuth == current.azimuth &&
                    previous.roll == current.roll { continue }
            }
            raw.append(current)
            sourceIndexes.append(index)
            if !ending { trackHold(raw.count - 1) }
        }
        consumed = samples.count
        let recompute = previousCount != raw.count || points.count != raw.count || changedFrom != nil
        let dirty = recompute && instrument == .pen ? max(0, previousCount - 1) : previousCount
        if dirty < points.count { points.removeSubrange(dirty...) }
        for index in dirty..<raw.count {
            points.append(instrument == .pen ? steadyPoint(index) : raw[index])
        }
        stableCount = ending || instrument != .pen || raw.isEmpty ? raw.count : max(1, raw.count - 1)
        let timestamp = samples.last?.time ?? 0
        predictionExpiry = timestamp + 2 * frameDuration
        predicted.removeAll(keepingCapacity: true)
        if !ending, !predictions.isEmpty, (now ?? timestamp) < predictionExpiry {
            predicted = forecast(predictions, presentationTime: presentationTime)
        }
        return dirty
    }

    private mutating func trackHold(_ index: Int) {
        guard index > 0, instrument == .pen || instrument == .marker else { return }
        let sample = raw[index]
        let start = raw[holdAnchor].point
        if hypot(sample.point.x - start.x, sample.point.y - start.y) * zoom >= 3 {
            holdAnchor = index
            holdDeadline = sample.time + 0.45
        }
        holdSourceCount = index + 1
    }

    private func steadyPoint(_ index: Int) -> InkSample {
        let sample = raw[index]
        guard index > 0, index + 1 < raw.count else { return sample }
        let previous = raw[index - 1], next = raw[index + 1]
        let dt1 = CGFloat((sample.time - previous.time) * 1000)
        let dt2 = CGFloat((next.time - sample.time) * 1000)
        guard dt1 > 0, dt2 > 0, dt1 <= 40, dt2 <= 40 else { return sample }
        let ax = sample.point.x - previous.point.x, ay = sample.point.y - previous.point.y
        let bx = next.point.x - sample.point.x, by = next.point.y - sample.point.y
        let a = hypot(ax, ay), b = hypot(bx, by)
        let speed = zoom * max(a / dt1, b / dt2)
        guard a > 0, b > 0, speed < 0.5 else { return sample }
        let cosine = (ax * bx + ay * by) / (a * b)
        guard cosine > 0.5 else { return sample }
        let dx = ax + bx, dy = ay + by, length = hypot(dx, dy)
        let offset = (ax * dy - ay * dx) / length
        let weight = (1 - speed / 0.5) * (cosine - 0.5)
        let shift = copysign(min(abs(offset) * weight, 0.45 / zoom), offset)
        let point = CGPoint(x: sample.point.x - dy / length * shift,
                            y: sample.point.y + dx / length * shift)
        return sample.moved(to: point, time: sample.time)
    }

    // Predicted coordinates stay separate. Preserve the last measured pressure and pose.
    private func forecast(_ future: [InkSample], presentationTime: TimeInterval?) -> [InkSample] {
        guard raw.count >= 2, let tip = raw.last, frameDuration > 0 else { return [] }
        let first = max(0, raw.count - 9)
        let minTravel = 0.5 / zoom
        var anchor = raw.count - 2
        while anchor >= first {
            let p = raw[anchor].point
            if hypot(tip.point.x - p.x, tip.point.y - p.y) >= minTravel { break }
            anchor -= 1
        }
        guard anchor >= first else { return [] }
        let previous = raw[anchor]
        let dx = tip.point.x - previous.point.x, dy = tip.point.y - previous.point.y
        let distance = hypot(dx, dy)
        // Clip UIKit's preview to the upcoming presentation. Never extrapolate past its last sample.
        var horizon = frameDuration
        if let presentationTime, presentationTime.isFinite {
            horizon = min(horizon, presentationTime - tip.time)
            guard horizon > 0 else { return [] }
        }
        for i in stride(from: anchor - 1, through: first, by: -1) {
            let ax = previous.point.x - raw[i].point.x, ay = previous.point.y - raw[i].point.y
            let before = hypot(ax, ay)
            guard before >= minTravel else { continue }
            horizon *= TimeInterval(max(0, min(1, (ax * dx + ay * dy) / (distance * before))))
            break
        }
        let until = tip.time + horizon
        let ratio = CGFloat(horizon / max(0.001, tip.time - previous.time))
        var remaining = min(24 / zoom, distance * ratio)
        var from = tip
        var result = [InkSample]()
        for next in future {
            guard next.time > from.time, next.time.isFinite else { continue }
            let vx = next.point.x - from.point.x, vy = next.point.y - from.point.y
            let length = hypot(vx, vy)
            guard length.isFinite, length > 0, vx * dx + vy * dy > 0 else { break }
            let portion = CGFloat((until - from.time) / (next.time - from.time))
            let f = min(1, portion, remaining / length)
            guard f > 0 else { break }
            let point = CGPoint(x: from.point.x + vx * f, y: from.point.y + vy * f)
            from = tip.moved(to: point, time: from.time + (next.time - from.time) * TimeInterval(f))
            result.append(from)
            if f < 1 || from.time >= until { break }
            remaining -= length
        }
        return result
    }

    func nib(_ sample: InkSample) -> Nib {
        if instrument == .eraser { return Nib(rx: size / 2, ry: size / 2, angle: 0) }
        let tilt = cos(sample.altitude)
        let side = tilt * tilt
        let pressure = min(1, max(0, sample.force))
        if instrument == .marker {
            let w = size * (0.46 + pressure * 0.12)
            return Nib(rx: w, ry: w * 0.56,
                       angle: angle + sample.roll + (side > 0.04 ? sample.azimuth : 0))
        }
        switch penTip {
        case .monoline:
            return Nib(rx: size / 2, ry: size / 2, angle: 0)
        case .fountain:
            let radius = size * (0.2 + 0.5 * sqrt(pressure))
            return Nib(rx: radius, ry: radius * 0.7, angle: angle + sample.roll)
        case .pencil: break
        }
        let w = size * (0.2 + 0.58 * sqrt(pressure))
        return Nib(rx: w * (1 + 1.6 * side), ry: w * (1 - 0.22 * side),
                   angle: sample.azimuth + sample.roll)
    }

    /// Use non-zero fill, with bridges and contact ellipses sharing the same winding.
    func path<C: Collection>(_ samples: C) -> CGPath where C.Element == InkSample {
        Self.footprint(samples) { ($0.point, nib($0)) }
    }

    static func footprint<C: Collection>(_ samples: C, contact: (C.Element) -> (CGPoint, Nib)) -> CGPath {
        let path = CGMutablePath()
        var old: (CGPoint, Nib)?
        for sample in samples {
            let (p, n) = contact(sample)
            if let (previous, oldNib) = old {
                let dx = p.x - previous.x, dy = p.y - previous.y
                let distance = hypot(dx, dy)
                if distance > 0 {
                    let a = oldNib.support(nx: -dy / distance, ny: dx / distance)
                    let b = n.support(nx: -dy / distance, ny: dx / distance)
                    path.move(to: CGPoint(x: previous.x + a.x, y: previous.y + a.y))
                    path.addLine(to: CGPoint(x: previous.x - a.x, y: previous.y - a.y))
                    path.addLine(to: CGPoint(x: p.x - b.x, y: p.y - b.y))
                    path.addLine(to: CGPoint(x: p.x + b.x, y: p.y + b.y))
                    path.closeSubpath()
                }
            }
            let transform = CGAffineTransform(translationX: p.x, y: p.y)
                .rotated(by: n.angle).scaledBy(x: n.rx, y: n.ry)
            path.move(to: CGPoint(x: 1, y: 0), transform: transform)
            path.addArc(center: .zero, radius: 1, startAngle: 0, endAngle: 2 * .pi,
                        clockwise: false, transform: transform)
            path.closeSubpath()
            old = (p, n)
        }
        return path
    }
}

private extension InkSample {
    func moved(to point: CGPoint, time: TimeInterval) -> InkSample {
        InkSample(point: point, time: time, force: force, altitude: altitude, azimuth: azimuth, roll: roll)
    }
}

extension InkModel {
    /// Compensate the hover cursor only during steady travel. Display the measured
    /// pose again after two refresh intervals if UIKit stops delivering hover events.
    struct Cursor {
        struct Pose {
            let point: CGPoint
            let width: CGFloat
            let height: CGFloat
            let angle: CGFloat
            let shadowAngle: CGFloat
            let shadowScale: CGFloat
            let expiry: TimeInterval
        }

        private var previous: InkSample?
        private var previousVector: CGVector?
        private var direction: CGFloat = 0

        mutating func update(_ next: InkSample, model: InkModel) -> Pose {
            var position = next.point
            var lead: CGFloat = 0
            let oldDirection = direction
            if next.altitude < .pi / 2 || next.azimuth != 0 { direction = next.azimuth }
            if let last = previous {
                let dt = CGFloat((next.time - last.time) * 1000)
                let dx = next.point.x - last.point.x, dy = next.point.y - last.point.y
                let length = hypot(dx, dy)
                if dt >= 2, dt <= 24 {
                    let half = CGFloat(model.frameDuration * 500)
                    if let v = previousVector, length * model.zoom > 0.2,
                       dx * v.dx + dy * v.dy > 0.9 * length * hypot(v.dx, v.dy) {
                        let ahead = min(4 / (length * model.zoom), min(5, half) / dt)
                        position = CGPoint(x: next.point.x + dx * ahead, y: next.point.y + dy * ahead)
                    }
                    let delta = atan2(sin(direction - oldDirection), cos(direction - oldDirection))
                    let estimate = max(-0.12, min(0.12, delta / dt * min(6, half)))
                    if abs(delta) < 0.5, abs(estimate) > 0.003 { lead = estimate }
                }
                previousVector = CGVector(dx: dx, dy: dy)
            }
            previous = next
            let nib = model.nib(next)
            return Pose(point: position, width: max(3, nib.rx * 2 * model.zoom),
                        height: max(3, nib.ry * 2 * model.zoom), angle: nib.angle,
                        shadowAngle: direction + lead, shadowScale: (36 + 72 * cos(next.altitude)) / 100,
                        expiry: next.time + 2 * model.frameDuration)
        }
    }
}

// A display callback can show at most one changed canvas, even if UIKit
// delivered multiple coalesced contacts. A static canvas has no updated frames.
struct FrameRateWindow {
    private var start: TimeInterval?
    private var lastChange: TimeInterval?
    private(set) var pending = false
    private var frames = 0
    private var primed = false

    mutating func changed(at time: TimeInterval) {
        guard time.isFinite else { return }
        if let lastChange, time - lastChange >= 0.2 { self = FrameRateWindow() }
        lastChange = time
        pending = true
    }

    // Zero stops the link. Seed the badge after the first two distinct
    // refreshes so that a short flick is visible, then publish once per second.
    mutating func record(_ time: TimeInterval) -> Int? {
        guard time.isFinite else { return nil }
        guard let lastChange, time - lastChange < 0.2 else {
            self = FrameRateWindow()
            return 0
        }
        guard let start else { self.start = time; pending = false; return nil }
        let elapsed = time - start
        guard elapsed > 0 else { return nil }
        if pending { frames += 1; pending = false }
        if !primed && frames > 0 {
            primed = true
            return max(1, Int((Double(frames) / max(elapsed, 0.001)).rounded()))
        }
        guard elapsed >= 1 - 1e-6 else { return nil }
        let value = max(1, Int((Double(frames) / elapsed).rounded()))
        self.start = time
        frames = 0
        return value
    }

    static func rates(maximum: Int, limited: Bool, hot: Bool, writing: Bool,
                      slow: Bool = false, pad: Bool = true) -> (min: Int, max: Int, preferred: Int) {
        let ceiling = target(maximum: maximum, limited: limited || (slow && !writing) || (pad && hot))
        let preferred = hot && !writing ? min(60, ceiling) : ceiling
        return (min(writing ? 60 : 30, preferred), ceiling, preferred)
    }

    static func target(maximum: Int, limited: Bool) -> Int {
        max(1, min(maximum, limited ? 60 : 120))
    }
}

// The display surface and the scroll view have the same bounds origin. Give
// every ink container real bounds before its first display transaction.
@MainActor
enum InkLayout {
    // Below one screen point at the default 3 pt size, keep the whole contact
    // on one renderer. Only presentation gets an extra edge, never PKStroke.
    static let overviewLimit: CGFloat = 0.25
    static func overviewTier(_ zoom: CGFloat) -> CGFloat {
        zoom <= 0.125 ? 0.125 : overviewLimit
    }
    static func outlineWidth(at zoom: CGFloat) -> CGFloat {
        zoom <= overviewLimit ? 0.5 / overviewTier(zoom) : 0
    }

    // A single transparent group keeps a highlighter's overlapping fill and
    // edge at 46%. Expand in board space, independent of any lasso transform.
    static func paint(_ path: CGPath, in g: CGContext, transform: CGAffineTransform,
                      color: CGColor, marker: Bool, evenOdd: Bool, outline: CGFloat) {
        g.saveGState()
        defer { g.restoreGState() }
        g.setFillColor(color)
        if marker { g.setAlpha(0.46) }
        if outline == 0 {
            g.concatenate(transform)
            g.addPath(path)
            g.fillPath(using: evenOdd ? .evenOdd : .winding)
            return
        }
        if marker {
            let bounds = path.boundingBoxOfPath.applying(transform).insetBy(dx: -outline, dy: -outline)
            let region = bounds.intersection(g.boundingBoxOfClipPath)
            guard !region.isEmpty else { return }
            g.beginTransparencyLayer(in: region, auxiliaryInfo: nil)
        }
        g.setStrokeColor(color)
        g.setLineWidth(outline)
        g.setLineJoin(.round)
        g.saveGState()
        g.concatenate(transform)
        g.addPath(path)
        g.restoreGState()
        g.drawPath(using: evenOdd ? .eoFillStroke : .fillStroke)
        if marker { g.endTransparencyLayer() }
    }

    // UIScrollView reports both bounds and contentSize in scaled points.
    // Expand in chunks before the pen reaches the edge, without moving the origin.
    static func expandedSize(_ size: CGSize, viewport: CGRect) -> CGSize {
        guard !viewport.isEmpty, viewport.maxX.isFinite, viewport.maxY.isFinite else { return size }
        func extent(_ current: CGFloat, _ edge: CGFloat, _ span: CGFloat) -> CGFloat {
            guard edge + 64 > current else { return current }
            let step = max(1024, span)
            return ceil((edge + step) / step) * step
        }
        return CGSize(width: extent(size.width, viewport.maxX, viewport.width),
                      height: extent(size.height, viewport.maxY, viewport.height))
    }

    static func position(_ layer: CALayer, in viewport: CGRect, zoom: CGFloat) {
        guard !viewport.isEmpty, zoom > 0, zoom.isFinite else { return }
        layer.anchorPoint = .zero
        layer.bounds = viewport.applying(CGAffineTransform(scaleX: 1 / zoom, y: 1 / zoom))
        layer.position = viewport.origin
        layer.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom))
    }

    static func draw(_ path: CGPath, in layer: CAShapeLayer, outline: CGFloat = 0) {
        let padding = 1 + outline / 2
        let rect = path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
        guard !rect.isEmpty, !rect.isInfinite else { layer.path = nil; return }
        layer.anchorPoint = .zero
        layer.bounds = rect
        layer.position = rect.origin
        layer.strokeColor = outline > 0 ? layer.fillColor : nil
        layer.lineWidth = outline
        layer.lineJoin = .round
        layer.path = path
    }
}

// Revisions of estimated pressure can reach back before the last visible
// point. Merge from the earliest revision, never drop the intervening samples.
struct InkFrameChanges {
    private var first: Int?
    mutating func invalidate(from index: Int) {
        first = max(0, min(first ?? index, index))
    }
    mutating func take() -> Int? {
        defer { first = nil }
        return first
    }
}

// Use distances in screen points, independent of the board zoom. Two thresholds
// keep small changes of velocity from repeatedly switching the preferred rate.
struct PanSpeed {
    private var since: TimeInterval?
    private var distance: CGFloat = 0
    private(set) var slow = false

    mutating func add(distance delta: CGFloat, at time: TimeInterval) -> Bool {
        guard delta.isFinite, time.isFinite else { return slow }
        guard let since, time >= since, time - since < 0.2 else {
            self.since = time
            distance = 0
            slow = false
            return false
        }
        distance += abs(delta)
        let elapsed = time - since
        guard elapsed >= 0.06 else { return slow }
        let speed = distance / CGFloat(elapsed)
        if speed < 200 { slow = true }
        else if speed > 350 { slow = false }
        distance = 0
        self.since = time
        return slow
    }
}
