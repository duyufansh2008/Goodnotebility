import CoreGraphics
import Foundation

extension InkModel {
    struct Shape: Equatable, Codable {
        enum Kind: String, Codable { case line, circle, square, rectangle }
        let kind: Kind
        let center: CGPoint
        let rx: CGFloat
        let ry: CGFloat
        let angle: CGFloat

        fileprivate static func line(_ a: CGPoint, _ b: CGPoint) -> Shape {
            Shape(kind: .line, center: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2),
                  rx: hypot(b.x - a.x, b.y - a.y) / 2, ry: 0, angle: atan2(b.y - a.y, b.x - a.x))
        }

        private func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let c = cos(angle), s = sin(angle)
            return CGPoint(x: center.x + x * c - y * s, y: center.y + x * s + y * c)
        }

        var vertices: [CGPoint] {
            switch kind {
            case .line: return [corner(-rx, 0), corner(rx, 0)]
            case .circle:
                return (0...64).map { index in
                    let theta = CGFloat(index) * .pi / 32
                    return CGPoint(x: center.x + rx * cos(theta), y: center.y + rx * sin(theta))
                }
            case .rectangle, .square:
                return [corner(-rx, -ry), corner(rx, -ry), corner(rx, ry), corner(-rx, ry), corner(-rx, -ry)]
            }
        }

        var path: CGPath {
            let result = CGMutablePath()
            if kind == .circle {
                result.addEllipse(in: CGRect(x: center.x - rx, y: center.y - rx, width: rx * 2, height: rx * 2))
            } else {
                let pts = vertices
                result.move(to: pts[0])
                result.addLine(to: pts[1])
                if kind != .line {
                    result.addLine(to: pts[2])
                    result.addLine(to: pts[3])
                    result.closeSubpath()
                }
            }
            return result
        }

        func adjusted(from held: CGPoint, to tip: CGPoint) -> Shape {
            if kind == .line { return .line(corner(-rx, 0), tip) }
            let a = CGPoint(x: held.x - center.x, y: held.y - center.y)
            let b = CGPoint(x: tip.x - center.x, y: tip.y - center.y)
            let scale = max(0.05, min(32, hypot(b.x, b.y) / max(0.001, hypot(a.x, a.y))))
            return Shape(kind: kind, center: center, rx: rx * scale, ry: ry * scale,
                         angle: angle + atan2(b.y, b.x) - atan2(a.y, a.x))
        }
    }

    var shapeWidth: CGFloat {
        guard !raw.isEmpty else { return size }
        let contact = nib(raw[raw.count / 2])
        return 2 * sqrt(contact.rx * contact.ry)
    }

    func fittedShape() -> Shape? {
        guard instrument == .pen || instrument == .marker else { return nil }
        return Self.fitShape(raw, zoom: zoom)
    }

    // Resample by arc length. This prevents slow corners and repeated, stationary
    // Pencil updates from biasing the orientation search or the radius estimate.
    static func fitShape(_ samples: [InkSample], zoom: CGFloat) -> Shape? {
        guard samples.count > 1, let first = samples.first?.point, let last = samples.last?.point else { return nil }
        var length: CGFloat = 0
        for i in 1..<samples.count {
            let a = samples[i - 1].point, b = samples[i].point
            length += hypot(b.x - a.x, b.y - a.y)
        }
        guard length.isFinite, length * zoom >= 24 else { return nil }
        var outline = [first]
        outline.reserveCapacity(65)
        var traveled: CGFloat = 0
        for i in 1..<samples.count {
            let a = samples[i - 1].point, b = samples[i].point
            let d = hypot(b.x - a.x, b.y - a.y)
            while d > 0 && outline.count < 64 && CGFloat(outline.count) * length / 64 <= traveled + d {
                let f = (CGFloat(outline.count) * length / 64 - traveled) / d
                outline.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
            }
            traveled += d
        }
        outline.append(last)
        let chord = hypot(last.x - first.x, last.y - first.y)
        if chord > length * 0.89 {
            let tolerance = max(2.8 / zoom, chord * 0.075)
            for p in outline {
                let cross = (p.x - first.x) * (last.y - first.y) - (p.y - first.y) * (last.x - first.x)
                if abs(cross) / chord > tolerance { return nil }
            }
            return .line(first, last)
        }
        guard chord <= length * 0.095, samples.count >= 5 else { return nil }
        let bounds = envelope(outline)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let local = outline.map { CGPoint(x: $0.x - center.x, y: $0.y - center.y) }
        let radii = local.map { hypot($0.x, $0.y) }
        let radius = radii.reduce(0, +) / CGFloat(radii.count)
        guard radius * zoom >= 9 else { return nil }
        let perimeter = length + chord
        var area: CGFloat = 0, variance: CGFloat = 0, worst: CGFloat = 0
        for i in local.indices {
            let a = local[i], b = local[(i + 1) % local.count]
            area += a.x * b.y - b.x * a.y
            let error = radii[i] / radius - 1
            variance += error * error
            worst = max(worst, abs(error))
        }
        area = abs(area) / 2
        let circleError = sqrt(variance / CGFloat(radii.count))
        let (box, score) = fitBox(local, center: center, area: area, perimeter: perimeter, zoom: zoom)
        if let box, score * 2 < circleError { return box }
        if circleError < 0.083, worst < 0.22, abs(perimeter / (2 * .pi * radius) - 1) < 0.15,
           area > 2.65 * radius * radius {
            return Shape(kind: .circle, center: center, rx: radius, ry: radius, angle: 0)
        }
        return box
    }

    private static func envelope(_ points: [CGPoint]) -> CGRect {
        var left = CGFloat.infinity, right = -CGFloat.infinity
        var top = CGFloat.infinity, bottom = -CGFloat.infinity
        for p in points {
            left = min(left, p.x)
            right = max(right, p.x)
            top = min(top, p.y)
            bottom = max(bottom, p.y)
        }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private static func fitBox(_ points: [CGPoint], center: CGPoint, area: CGFloat, perimeter: CGFloat,
                               zoom: CGFloat) -> (Shape?, CGFloat) {
        var box: Shape?
        var best = CGFloat.infinity
        var rotated = [CGPoint]()
        rotated.reserveCapacity(points.count)
        for degrees in stride(from: 0, to: 90, by: 2) {
            let angle = CGFloat(degrees) * .pi / 180
            let c = cos(angle), s = sin(angle)
            rotated.removeAll(keepingCapacity: true)
            for p in points {
                rotated.append(CGPoint(x: p.x * c + p.y * s, y: p.y * c - p.x * s))
            }
            let bounds = envelope(rotated)
            let w = bounds.width, h = bounds.height, short = min(w, h)
            if short * zoom < 14 || area < w * h * 0.78 || abs(perimeter / (2 * (w + h)) - 1) > 0.18 { continue }
            var sum: CGFloat = 0, worst: CGFloat = 0
            for q in rotated {
                let dx = min(q.x - bounds.minX, bounds.maxX - q.x)
                let dy = min(q.y - bounds.minY, bounds.maxY - q.y)
                let error = min(dx, dy) / short
                sum += error * error
                worst = max(worst, error)
            }
            let error = sqrt(sum / CGFloat(points.count))
            guard worst <= 0.14, error < best, error <= 0.052 else { continue }
            best = error
            let square = abs(w - h) / max(w, h) < 0.12
            let cx = center.x + bounds.midX * c - bounds.midY * s
            let cy = center.y + bounds.midX * s + bounds.midY * c
            box = Shape(kind: square ? .square : .rectangle, center: CGPoint(x: cx, y: cy),
                        rx: square ? (w + h) / 4 : w / 2, ry: square ? (w + h) / 4 : h / 2, angle: angle)
        }
        return (box, best)
    }

    struct Knot {
        let center: CGPoint
        let radius: CGFloat
    }

    /// Match the compact loop/tangle detector used to summon the Web assistant.
    func inkKnot() -> Knot? {
        guard instrument != .eraser else { return nil }
        return Self.inkKnot(in: raw, zoom: zoom)
    }

    static func inkKnot(in raw: [InkSample], zoom: CGFloat) -> Knot? {
        guard (8...6000).contains(raw.count), zoom.isFinite, zoom > 0 else { return nil }
        let bounds = Self.envelope(raw.map(\.point))
        let diameter = max(bounds.width, bounds.height)
        guard diameter * zoom >= 7, diameter * zoom <= 76,
              min(bounds.width, bounds.height) >= diameter * 0.42 else { return nil }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var turn: CGFloat = 0, length: CGFloat = 0
        for i in 1..<raw.count {
            let a = raw[i - 1].point, b = raw[i].point
            length += hypot(b.x - a.x, b.y - a.y)
            let x = a.x - center.x, y = a.y - center.y
            let u = b.x - center.x, v = b.y - center.y
            turn += atan2(x * v - y * u, x * u + y * v)
        }
        guard length >= diameter * 2.55, abs(turn) >= .pi * 1.65 || length >= diameter * 4.4 else { return nil }
        return Knot(center: center, radius: diameter / 2)
    }
}
