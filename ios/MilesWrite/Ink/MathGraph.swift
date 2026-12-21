import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

func graphNumber(_ n: Double, precision: Int = 8) -> String {
    String(format: "%.*g", locale: Locale(identifier: "en_US_POSIX"), precision, n == 0 ? 0 : n)
}

struct GraphPoint: Codable, Equatable {
    var x: Double
    var y: Double
    var xInput: String?
    var yInput: String?
    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
    var valid: Bool { abs(x) <= 1e9 && abs(y) <= 1e9 && (xInput?.utf8.count ?? 0) <= 64 && (yInput?.utf8.count ?? 0) <= 64 }
    var label: String { "(\(xInput ?? graphNumber(x)), \(yInput ?? graphNumber(y)))" }
    func distance(_ b: Self) -> Double { hypot(x - b.x, y - b.y) }
    func distance(toSegmentFrom start: Self, to end: Self) -> Double {
        let dx = end.x - start.x, dy = end.y - start.y
        guard dx != 0 || dy != 0 else { return distance(start) }
        let projection = ((x - start.x) * dx + (y - start.y) * dy) / (dx * dx + dy * dy)
        let t = min(1, max(0, projection))
        return hypot(x - start.x - t * dx, y - start.y - t * dy)
    }
}

// A fitted preview can be much smaller than the graph saved on the board.
// The drag translation is cumulative and is measured in editor points.
struct GraphFrameDrag {
    let frame: CGRect
    let preview: CGRect
    let scale: CGFloat

    func updated(_ delta: CGSize, resizing: Bool) -> CGRect {
        guard scale > 0, preview.width > 0, preview.height > 0 else { return frame }
        if !resizing {
            return frame.offsetBy(dx: delta.width / scale, dy: delta.height / scale)
        }
        let minimum = min(1, max(130 / preview.width, 96 / preview.height))
        let factor = max(minimum, 1 + delta.width / preview.width)
        return CGRect(origin: frame.origin, size: CGSize(width: frame.width * factor, height: frame.height * factor))
    }

    func displayed(_ next: CGRect) -> CGRect {
        let ratio = next.width / max(frame.width, 1e-9)
        return CGRect(x: preview.minX + (next.minX - frame.minX) * scale,
                      y: preview.minY + (next.minY - frame.minY) * scale,
                      width: preview.width * ratio, height: preview.height * ratio)
    }
}

struct GraphViewport {
    var size: CGSize
    var center: GraphPoint
    var scale: Double
    init(_ graph: MathGraph, _ size: CGSize) {
        self.size = size
        center = graph.center
        scale = max(1, Double(size.width)) / graph.width
    }
    var left: Double { center.x - size.width / (2 * scale) }
    var right: Double { center.x + size.width / (2 * scale) }
    var top: Double { center.y + size.height / (2 * scale) }
    var bottom: Double { center.y - size.height / (2 * scale) }
    func screen(_ p: GraphPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - center.x) * scale, y: size.height / 2 - (p.y - center.y) * scale)
    }
    func math(_ point: CGPoint) -> GraphPoint {
        GraphPoint(center.x + (point.x - size.width / 2) / scale, center.y - (point.y - size.height / 2) / scale)
    }
    func step(_ pi: Bool = false, _ custom: Double? = nil) -> Double {
        if let custom, custom * scale >= 12, custom * scale < 500 { return custom }
        let factor = pi ? Double.pi / 2 : 1
        let target = 47 / (scale * factor)
        let unit = pow(10, floor(log10(target)))
        let k = target / unit
        return (k <= 1 ? 1 : k <= 2 ? 2 : k <= 5 ? 5 : 10) * unit * factor
    }
}

// Compute landmark positions once per gesture. All distances are in editor
// points, so a pen and a finger see the same targets after zooming.
struct GraphSnap {
    enum Target: String {
        case point = "已有点", crossing = "交点", grid = "刻度", axis = "坐标轴"
        case horizontal = "水平", vertical = "垂直", diagonal = "45°"
    }
    struct Hit {
        let point: GraphPoint
        let target: Target
    }
    private var landmarks: [Hit] = []
    private let view: GraphViewport
    private let dx: Double
    private let dy: Double

    init(_ graph: MathGraph, view: GraphViewport, excluding: UUID? = nil) {
        self.view = view
        dx = view.step(graph.piTicks, graph.tickX)
        dy = view.step(false, graph.tickY)
        for layer in graph.layers where !layer.hidden && layer.id != excluding && layer.kind != .sketch {
            for p in layer.points where view.visible(p) {
                landmarks.append(Hit(point: p, target: .point))
            }
        }
        guard graph.intersections else { return }
        let functions = graph.candidates.compactMap { GraphFunction($0, graph) }
        let chosen = graph.crossingPair.map { pair in functions.filter { pair.contains($0.layer.id) } }
            ?? Array(functions.prefix(8))
        var seen = [GraphPoint]()
        for (i, f) in chosen.enumerated() where f.layer.id != excluding {
            for g in chosen.dropFirst(i + 1) where g.layer.id != excluding {
                for p in f.crossings(g, view: view) where view.visible(p) {
                    guard !seen.contains(where: { $0.distance(p) < 1e-7 }) else { continue }
                    seen.append(p)
                    landmarks.append(Hit(point: p, target: .crossing))
                    if seen.count == 24 { return }
                }
            }
        }
    }

    func hit(_ raw: GraphPoint, from anchor: GraphPoint? = nil, kind: GraphLayer.Kind? = nil) -> Hit? {
        func valid(_ p: GraphPoint) -> Bool {
            guard view.visible(p) else { return false }
            guard let anchor else { return true }
            if kind == .parabola { return abs(p.x - anchor.x) > 1e-8 && p.y != anchor.y }
            return p.distance(anchor) > 1e-10
        }
        var closest: Hit?
        var limit = 18 / view.scale
        for item in landmarks where valid(item.point) {
            let d = item.point.distance(raw)
            if d < limit { limit = d; closest = item }
        }
        if let closest { return closest }
        func snapped(_ number: Double, step: Double, origin: Double?) -> Double? {
            let tick = (number / step).rounded() * step
            guard abs(number - tick) * view.scale <= min(15, step * view.scale * 0.44),
                  kind != .parabola || tick != origin else { return nil }
            return tick
        }
        let x = snapped(raw.x, step: dx, origin: anchor?.x)
        let y = snapped(raw.y, step: dy, origin: anchor?.y)
        var point = GraphPoint(x ?? raw.x, y ?? raw.y)
        var target: Target? = (x == nil && y == nil) ? nil : (x == 0 || y == 0 ? .axis : .grid)
        if let a = anchor, kind == .line || kind == .segment {
            let length = raw.distance(a)
            let tolerance = min(12 / view.scale, length * 0.10)
            let u = raw.x - a.x, v = raw.y - a.y
            if abs(v) < tolerance {
                point.y = a.y
                target = .horizontal
            } else if abs(u) < tolerance {
                point.x = a.x
                target = .vertical
            } else if abs(abs(u) - abs(v)) / sqrt(2) < tolerance {
                let sign = u * v < 0 ? -1.0 : 1.0
                let shift: Double
                if let x, abs(x - raw.x) < tolerance { shift = x - a.x }
                else if let y, abs(y - raw.y) < tolerance { shift = (y - a.y) * sign }
                else { shift = (u + sign * v) / 2 }
                point = GraphPoint(a.x + shift, a.y + sign * shift)
                target = .diagonal
            }
        }
        guard let target, valid(point) else { return nil }
        return Hit(point: point, target: target)
    }
}

extension GraphViewport {
    func visible(_ p: GraphPoint) -> Bool {
        p.valid && p.x >= left && p.x <= right && p.y >= bottom && p.y <= top
    }
}

struct GraphParameter: Codable, Equatable {
    var value = 1.0
    var min = -10.0
    var max = 10.0
    var step = 0.1
    var valid: Bool {
        min >= -1e8 && max <= 1e8 && min < max && value >= min && value <= max && step >= 1e-8 && step <= max - min
            && (max - min) / step <= 1e7
    }
}

struct GraphLayer: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case formula, point, line, segment, parabola, spline, sketch, note }
    var id = UUID()
    var kind: Kind
    var text = ""
    var label = ""
    var points: [GraphPoint] = []
    // Keep the seven stored palette indices stable, including blue at 0.
    static let black = 6
    var color = GraphLayer.black
    var hidden = false
    var dashed = false
    var lower: Double?
    var upper: Double?
    var openLeft = false
    var openRight = false
    var triangle: Bool?
    var showEquation: Bool?
    var showSamples: Bool?

    var displayedEquation: String {
        var unnamed = self
        unnamed.label = ""
        return unnamed.title
    }

    var valid: Bool {
        if triangle == true && (kind != .spline || points.count != 3) { return false }
        guard text.utf8.count <= 240, label.utf8.count <= 128, (0..<7).contains(color),
            points.allSatisfy(\.valid), abs(lower ?? 0) <= 1e9, abs(upper ?? 0) <= 1e9,
            (lower ?? -1e10) < (upper ?? 1e10)
        else { return false }
        switch kind {
        case .formula: return points.isEmpty && (try? GraphRule(text)) != nil
        case .point, .note: return points.count == 1
        case .line, .segment: return points.count == 2 && points[0].distance(points[1]) > 1e-10
        case .parabola: return points.count == 2 && abs(points[0].x - points[1].x) > 1e-8 && points[0].y != points[1].y
        case .spline: return (2...128).contains(points.count)
        case .sketch: return (2...2048).contains(points.count)
        }
    }
    var equation: String {
        if kind == .formula { return text }
        guard points.count == 2 else { return "" }
        let a = points[0]
        let b = points[1]
        func n(_ v: Double) -> String { graphNumber(v, precision: 17) }
        if kind == .line || kind == .segment {
            if a.x == b.x { return "x=" + n(a.x) }
            let m = (b.y - a.y) / (b.x - a.x)
            return "y=\(n(m))*x+(\(n(a.y-m*a.x)))"
        }
        if kind == .parabola {
            let c = (b.y - a.y) / pow(b.x - a.x, 2)
            return "y=\(n(c))*(x-(\(n(a.x))))^2+(\(n(a.y)))"
        }
        return ""
    }
    var title: String {
        if !label.isEmpty { return label }
        if triangle == true { return NSLocalizedString("动态三角形", comment: "") }
        if kind == .point || kind == .note { return points.first?.label ?? "" }
        if kind == .line || kind == .segment, points.count == 2 {
            let a = points[0]
            let b = points[1]
            if a.x == b.x { return "x=" + graphNumber(a.x) }
            let m = (b.y - a.y) / (b.x - a.x)
            let k = a.y - m * a.x
            if m == 0 { return "y=" + graphNumber(a.y) }
            return "y=" + (m == 1 ? "" : m == -1 ? "−" : graphNumber(m)) + "x"
                + (k == 0 ? "" : (k > 0 ? "+" : "") + graphNumber(k))
        }
        if kind == .parabola, points.count == 2 {
            let a = points[0]
            let b = points[1]
            let c = (b.y - a.y) / pow(b.x - a.x, 2)
            return "y=\(graphNumber(c))(x−\(graphNumber(a.x)))²+\(graphNumber(a.y))"
        }
        return equation
    }
    func includes(_ t: Double) -> Bool {
        if let lower, t < lower || (openLeft && t == lower) { return false }
        if let upper, t > upper || (openRight && t == upper) { return false }
        if kind == .segment, points.count == 2 {
            let vertical = points[0].x == points[1].x
            let a = vertical ? points[0].y : points[0].x
            let b = vertical ? points[1].y : points[1].x
            return t >= min(a, b) && t <= max(a, b)
        }
        return true
    }
}

struct MathGraph: Codable, Equatable {
    func preservingDrafts(from source: MathGraph) -> MathGraph {
        var result = self
        var known = Set(layers.map(\.id))
        for var item in source.layers where item.kind == .sketch || item.hidden {
            guard known.insert(item.id).inserted else { continue }
            item.hidden = true
            result.layers.append(item)
        }
        for name in result.names where result.parameters[name] == nil {
            result.parameters[name] = source.parameters[name]
        }
        result.reconcile()
        return result
    }

    func outputSize(_ frame: CGRect) -> CGSize {
        let w = frame.width, h = frame.height
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return CGSize(width: 1, height: 1) }
        let scale = 1400 / max(w, h)
        return CGSize(width: w * scale, height: h * scale)
    }

    var version = 1
    var center = GraphPoint(0, 0)
    var width = 12.0
    var xLabel = "x"
    var yLabel = "y"
    var tickX: Double?
    var tickY: Double?
    var piTicks = false
    var degrees = false
    var grid = true
    var intersections = false
    var guides = false
    var unitTax: Double?
    var crossingPair: [UUID]?
    var candidates: [GraphLayer] {
        layers.filter { layer in
            guard let f = GraphFunction(layer, self) else { return false }
            return !f.rule.shaded && f.rule.axis != .implicit
        }
    }
    var layers: [GraphLayer] = []
    var parameters = [String: GraphParameter]()
    var values: [String: Double] { parameters.mapValues { $0.value } }

    var valid: Bool {
        if let t = unitTax, !(0...1e8).contains(t) { return false }
        guard version == 1, center.valid, (0.0001...1e7).contains(width),
            [xLabel, yLabel].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 60 }),
            [tickX, tickY].compactMap({ $0 }).allSatisfy({ (1e-8...1e8).contains($0) }),
            layers.count <= 64, Set(layers.map(\.id)).count == layers.count,
            layers.reduce(0, { $0 + $1.points.count }) <= 12000,
            layers.filter({ $0.kind == .formula }).count <= 16, layers.allSatisfy(\.valid),
            parameters.count <= 8, parameters.values.allSatisfy(\.valid),
            parameters.keys.allSatisfy({ $0.count == 1 && "abckmnh".contains($0) })
        else { return false }
        if let pair = crossingPair, pair.count != 2 || Set(pair).count != 2 ||
            !Set(pair).isSubset(of: Set(candidates.map(\.id))) { return false }
        return names == Set(parameters.keys)
    }
    var names: Set<String> {
        var keys = Set<String>()
        for layer in layers where layer.kind == .formula {
            if let rule = GraphRule.cached(layer.text) { keys.formUnion(rule.parameters) }
        }
        return keys
    }
    mutating func reconcile() {
        if let pair = crossingPair, pair.count != 2 || Set(pair).count != 2 ||
            !Set(pair).isSubset(of: Set(candidates.map(\.id))) { crossingPair = nil }
        let used = names
        parameters = parameters.filter { used.contains($0.key) }
        for name in used where parameters[name] == nil {
            parameters[name] = GraphParameter(value: name == "k" || name == "b" ? 0 : 1)
        }
    }
    mutating func navigate(_ size: CGSize, anchor: CGPoint, to location: CGPoint, factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        let fixed = GraphViewport(self, size).math(anchor)
        var next = self
        next.width = max(0.0001, min(1e7, width / factor))
        let shifted = GraphViewport(next, size).math(location)
        next.center = GraphPoint(center.x + fixed.x - shifted.x, center.y + fixed.y - shifted.y)
        if next.center.valid { self = next }
    }
    static var market: MathGraph {
        var result = MathGraph(
            center: GraphPoint(5, 4), width: 16, xLabel: "Q", yLabel: "P", grid: false,
            intersections: true, guides: true)
        result.layers = [
            GraphLayer(kind: .formula, text: "P=8-0.6Q", label: "D"),
            GraphLayer(kind: .formula, text: "P=2+0.6Q", label: "S"),
        ]
        return result
    }
}

struct GraphFunction {
    let layer: GraphLayer
    let rule: GraphRule
    let values: [String: Double]
    let degrees: Bool
    init?(_ layer: GraphLayer, _ graph: MathGraph) {
        guard !layer.hidden, [.formula, .line, .segment, .parabola].contains(layer.kind),
            let parsed = GraphRule.cached(layer.equation)
        else { return nil }
        self.layer = layer
        rule = parsed
        values = graph.values
        degrees = graph.degrees
    }
    func renderKey(_ v: GraphViewport) -> String {
        let deps = rule.parameters.sorted().map { $0 + "=" + String((values[$0] ?? .nan).bitPattern) }
        let numbers = [v.center.x, v.center.y, v.scale, Double(v.size.width), Double(v.size.height),
                       layer.lower ?? -.infinity, layer.upper ?? .infinity]
        return [layer.id.uuidString, layer.equation, layer.kind.rawValue, String(degrees),
                String(layer.openLeft), String(layer.openRight), deps.joined(separator: ","),
                numbers.map { String($0.bitPattern) }.joined(separator: ","),
                layer.points.map { "\($0.x.bitPattern)/\($0.y.bitPattern)" }.joined(separator: ",")].joined(separator: ";")
    }
    func eval(_ t: Double) -> Double {
        guard layer.includes(t) else { return .nan }
        return rule.axis == .vertical ? rule.tree.value(0, t, values, degrees) : rule.tree.value(t, 0, values, degrees)
    }
    func at(_ t: Double) -> GraphPoint {
        rule.axis == .vertical ? GraphPoint(eval(t), t) : GraphPoint(t, eval(t))
    }
    func derivative(_ t: Double) -> Double? {
        guard rule.axis != .implicit else { return nil }
        let mid = eval(t)
        guard mid.isFinite, layer.includes(t.nextDown), layer.includes(t.nextUp) else { return nil }
        if rule.axis == .horizontal, let p = rule.tree.polynomial(values, degrees) {
            let result = p[1] + 2 * p[2] * t
            return result.isFinite ? result : nil
        }
        var h = 1e-4 * max(1, abs(t))
        var previous: Double?
        for _ in 0..<15 {
            defer { h *= 0.5 }
            guard t + h > t, t - h < t else { break }
            let left = (mid - eval(t - h)) / h, right = (eval(t + h) - mid) / h
            guard left.isFinite && right.isFinite else { continue }
            let slope = (left + right) / 2
            let scale = max(1, abs(slope))
            if let previous, abs(previous - slope) < 1e-6 * scale,
                abs(left - right) < 0.001 * scale { return slope }
            previous = slope
        }
        return nil
    }
    func tangent(_ t: Double, color: Int = GraphLayer.black) -> GraphLayer? {
        guard let slope = derivative(t) else { return nil }
        let p = at(t)
        let end = rule.axis == .vertical ? GraphPoint(p.x + slope, p.y + 1) : GraphPoint(p.x + 1, p.y + slope)
        let line = GraphLayer(kind: .line, points: [p, end], color: color, dashed: true)
        return line.valid ? line : nil
    }

    // Clip against both dimensions in the original two-point parameterization.
    // Sampling y(x) can skip a short or near-vertical segment altogether.
    private func straightPath(_ view: GraphViewport) -> [[GraphPoint]] {
        let a = layer.points[0], b = layer.points[1]
        let dx = b.x - a.x, dy = b.y - a.y
        var lo = layer.kind == .segment ? 0.0 : -Double.infinity
        var hi = layer.kind == .segment ? 1.0 : Double.infinity
        func clip(_ origin: Double, _ delta: Double, _ minValue: Double, _ maxValue: Double) -> Bool {
            guard minValue < maxValue else { return false }
            if delta == 0 { return origin >= minValue && origin <= maxValue }
            let u = (minValue - origin) / delta, v = (maxValue - origin) / delta
            lo = max(lo, min(u, v))
            hi = min(hi, max(u, v))
            return lo < hi
        }
        let vertical = dx == 0
        let lower = layer.lower ?? -.infinity, upper = layer.upper ?? .infinity
        guard dx != 0 || dy != 0,
            clip(a.x, dx, vertical ? view.left : max(view.left, lower), vertical ? view.right : min(view.right, upper)),
            clip(a.y, dy, vertical ? max(view.bottom, lower) : view.bottom, vertical ? min(view.top, upper) : view.top)
        else { return [] }
        func point(_ t: Double) -> GraphPoint {
            if t == 0 { return a }
            if t == 1 { return b }
            return GraphPoint(a.x.addingProduct(t, dx), a.y.addingProduct(t, dy))
        }
        return [[point(lo), point(hi)]]
    }

    func derivativeLayer(_ polynomial: StudyPolynomial, color: Int = GraphLayer.black) -> GraphLayer? {
        guard rule.axis == .horizontal, !rule.shaded else { return nil }
        var result = layer
        if layer.kind == .segment {
            let a = layer.points[0].x, b = layer.points[1].x
            result.lower = max(min(a, b), layer.lower ?? -.infinity)
            result.upper = min(max(a, b), layer.upper ?? .infinity)
            result.openLeft = !layer.includes(result.lower!)
            result.openRight = !layer.includes(result.upper!)
        }
        result.id = UUID()
        result.kind = .formula
        result.points = []
        result.text = "y=" + polynomial.derivative
        result.label = "f′"
        result.color = color
        return result.valid ? result : nil
    }

    func paths(_ view: GraphViewport) -> [[GraphPoint]] {
        if layer.kind == .line || layer.kind == .segment { return straightPath(view) }
        let vertical = rule.axis == .vertical
        let lo = max(vertical ? view.bottom : view.left, layer.lower ?? -1e10)
        let hi = min(vertical ? view.top : view.right, layer.upper ?? 1e10)
        guard lo < hi else { return [] }
        let count = max(64, min(900, Int(min(3600, (hi - lo) * view.scale) / 3)))
        var budget = 6000
        var paths: [[GraphPoint]] = []
        var path: [GraphPoint] = []
        func flush() {
            if path.count >= 2 { paths.append(path) }
            path = []
        }
        func visit(_ a: Double, _ u: Double, _ b: Double, _ v: Double, _ depth: Int) {
            guard budget > 0 else {
                flush()
                return
            }
            budget -= 1
            let m = (a + b) / 2
            let mid = eval(m)
            if !u.isFinite && !v.isFinite && !mid.isFinite {
                flush()
                return
            }
            let low = vertical ? view.left : view.bottom
            let high = vertical ? view.right : view.top
            let finite = u.isFinite && v.isFinite && mid.isFinite
            let outside = max(u, v, mid) < low || min(u, v, mid) > high
            // A fully offscreen edge may shade the entire visible strip.
            let continuous = finite && ((outside && rule.shaded) || abs(mid - (u + v) / 2) * view.scale < 0.5)
            if !continuous {
                if depth < 10 {
                    if finite && outside {
                        flush()
                        return
                    }
                    visit(a, u, m, mid, depth + 1)
                    visit(m, mid, b, v, depth + 1)
                } else {
                    flush()
                }
                return
            }
            if path.isEmpty { path.append(vertical ? GraphPoint(u, a) : GraphPoint(a, u)) }
            path.append(vertical ? GraphPoint(v, b) : GraphPoint(b, v))
        }
        var a = lo
        var u = eval(a)
        for i in 1...count {
            let b = i == count ? hi : lo + (hi - lo) * Double(i) / Double(count)
            let v = eval(b)
            visit(a, u, b, v, 0)
            a = b
            u = v
        }
        flush()
        return paths
    }
}

extension GraphFunction {
    func crossings(_ other: GraphFunction, view: GraphViewport) -> [GraphPoint] {
        guard !rule.shaded, !other.rule.shaded, rule.axis != .implicit, other.rule.axis != .implicit else { return [] }
        if rule.axis == .vertical && other.rule.axis == .horizontal { return other.crossings(self, view: view) }
        if rule.axis == .horizontal && other.rule.axis == .vertical && !other.rule.tree.names.contains("y") {
            let x = other.rule.tree.value(0, 0, other.values, other.degrees)
            let p = at(x)
            return p.valid && other.layer.includes(p.y) ? [p] : []
        }
        let vertical = rule.axis == .vertical
        let lo = vertical ? view.bottom : view.left
        let hi = vertical ? view.top : view.right
        func difference(_ t: Double) -> Double {
            let a = eval(t)
            if rule.axis == other.rule.axis { return a - other.eval(t) }
            return t - other.eval(a)
        }
        var hits: [GraphPoint] = []
        func check(_ x: Double) {
            let point = at(x)
            guard point.valid, abs(difference(x)) <= 1e-7,
                hits.allSatisfy({ $0.distance(point) > 1e-7 })
            else { return }
            hits.append(point)
        }
        if !vertical, other.rule.axis == .horizontal,
            let u = rule.tree.polynomial(values, degrees), let v = other.rule.tree.polynomial(other.values, other.degrees)
        {
            let a = u[2] - v[2]
            let b = u[1] - v[1]
            let c = u[0] - v[0]
            if a == 0 {
                if b != 0 { check(-c / b) }
            } else {
                let d = b * b - 4 * a * c
                if d == 0 { check(-b / (2 * a)) }
                if d > 0 {
                    let q = -0.5 * (b + (b < 0 ? -sqrt(d) : sqrt(d)))
                    check(q / a)
                    check(c / q)
                }
            }
        } else {
            var a = lo
            var fa = difference(lo)
            var previous: (x: Double, y: Double)?
            // Even roots have no sign change. Minimize |f-g| only around
            // strict local dips, then require a finite, near-zero residual.
            var dips = 32
            for i in 1...384 {
                let b = lo + (hi - lo) * Double(i) / 384
                let fb = difference(b)
                if fa.isFinite && fb.isFinite && (fa != 0 || fb != 0) && fa * fb <= 0 {
                    var l = a
                    var r = b
                    for _ in 0..<45 {
                        let mid = (l + r) / 2
                        let n = difference(mid)
                        if !n.isFinite {
                            l = .nan
                            break
                        }
                        if n * fa > 0 { l = mid } else { r = mid }
                    }
                    check(fa == 0 ? a : (l + r) / 2)
                }
                if let p = previous, dips > 0, p.y.isFinite, fa.isFinite, fb.isFinite,
                    p.y * fa > 0, fa * fb > 0, abs(fa) <= abs(p.y), abs(fa) < abs(fb) {
                    dips -= 1
                    var l = p.x, r = b
                    for _ in 0..<60 {
                        let u = l + (r-l)/3, v = r - (r-l)/3
                        let fu = abs(difference(u)), fv = abs(difference(v))
                        if !fu.isFinite || !fv.isFinite { l = .nan; break }
                        if fu <= fv { r = v } else { l = u }
                    }
                    let candidate = (l + r) / 2
                    if candidate.isFinite && abs(difference(candidate)) <= min(1e-11, abs(fa) * 1e-4) {
                        check(candidate)
                    }
                }
                previous = (a, fa)
                if hits.count >= 20 { break }
                a = b
                fa = fb
            }
        }
        return hits.sorted { $0.x < $1.x }
    }

    // A separable quadratic A(x)+B(y) has exact extrema. Sample the
    // ellipse in angle space, including its clipped domain endpoints.
    private func ellipse(_ view: GraphViewport, left: Double, right: Double,
                         emit: ([GraphPoint], Bool) -> Void) -> Bool {
        guard let (x, y) = rule.tree.separable(values, degrees), x[2] * y[2] > 0 else { return false }
        let h = -x[1] / (2*x[2]), k = -y[1] / (2*y[2])
        let d = -rule.tree.value(h, k, values, degrees)
        let rx = sqrt(d / x[2]), ry = sqrt(d / y[2])
        guard rx > 0, ry > 0, rx.isFinite, ry.isFinite, h.isFinite, k.isFinite else { return false }
        let outside = rule.shaded && (rule.above == (x[2] > 0))
        func slab(_ u: Double, _ v: Double) {
            if outside && u < v {
                emit([.init(u,view.bottom),.init(v,view.bottom),.init(v,view.top),.init(u,view.top)], true)
            }
        }
        let lo = max(left, h-rx), hi = min(right, h+rx)
        guard lo < hi else { slab(left,right); return true }
        slab(left,lo)
        slab(hi,right)
        let a = acos(max(-1,min(1,(lo-h)/rx))), b = acos(max(-1,min(1,(hi-h)/rx)))
        let steps = Int(min(1400, max(16, ceil((a-b)*sqrt(max(rx,ry)*view.scale)))))
        var top = [GraphPoint](), bottom = [GraphPoint]()
        for index in 0...steps {
            let t = a + (b-a)*Double(index)/Double(steps)
            let u = index == 0 ? lo : (index == steps ? hi : min(hi,max(lo,h+rx*cos(t))))
            let v = ry * sin(t)
            top.append(.init(u,k+v))
            bottom.append(.init(u,k-v))
        }
        emit(top,false)
        emit(bottom,false)
        if outside {
            emit(top + [.init(hi,view.top),.init(lo,view.top)],true)
            emit(bottom + [.init(hi,view.bottom),.init(lo,view.bottom)],true)
        } else if rule.shaded {
            emit(top + bottom.reversed(),true)
        }
        return true
    }

    func hitsContour(_ point: GraphPoint, in view: GraphViewport) -> Bool {
        let radius = (rule.axis == .implicit ? 14.0 : 18.0) / view.scale
        let coordinate = rule.axis == .vertical ? point.y : point.x
        if let lower = layer.lower, coordinate + radius < lower { return false }
        if let upper = layer.upper, coordinate - radius > upper { return false }
        func near(_ points: [GraphPoint]) -> Bool {
            zip(points, points.dropFirst()).contains {
                point.distance(toSegmentFrom: $0.0, to: $0.1) < radius
            }
        }
        // Measure each branch separately so a pole cannot create a selectable bridge.
        if rule.axis != .implicit { return paths(view).contains(where: near) }
        var hit = false
        contours(view) { points, fill in
            if !hit && !fill { hit = near(points) }
        }
        return hit
    }

    // Split grid cells into triangles. Line and filled half-plane use the same
    // zero crossing on a shared edge, including on saddle-shaped conics.
    func contours(_ view: GraphViewport, emit: ([GraphPoint], Bool) -> Void) {
        let left = max(view.left, layer.lower.map { layer.openLeft ? $0.nextUp : $0 } ?? view.left)
        let right = min(view.right, layer.upper.map { layer.openRight ? $0.nextDown : $0 } ?? view.right)
        guard left < right, !ellipse(view, left: left, right: right, emit: emit) else { return }
        let cols = Int(min(150, max(36, view.size.width / 4)))
        let rows = Int(min(120, max(36, view.size.height / 4)))
        typealias Vertex = (p: GraphPoint, v: Double)
        func row(_ j: Int) -> [Vertex] {
            let y = view.bottom + (view.top - view.bottom) * Double(j) / Double(rows)
            return (0...cols).map { i in
                let x = i == cols ? right : left + (right - left) * Double(i) / Double(cols)
                let n = rule.tree.value(x, y, values, degrees)
                return (GraphPoint(x, y), rule.above ? n : -n)
            }
        }
        // An edge with a sign change can cross a singularity instead of the
        // zero set. Require the residual to shrink relative to the edge data.
        func zero(_ u: Vertex, _ v: Vertex) -> GraphPoint? {
            if u.v == 0 { return u.p }
            if v.v == 0 { return v.p }
            var a = u, b = v
            let tolerance = min(abs(u.v), abs(v.v)) * 1e-5
            for step in 0..<24 {
                let secant = a.v / (a.v - b.v)
                let bisect = (step.isMultiple(of: 3) && step > 0) || !(0...1).contains(secant)
                let k = bisect ? 0.5 : secant
                let p = GraphPoint(a.p.x + k * (b.p.x - a.p.x), a.p.y + k * (b.p.y - a.p.y))
                let raw = rule.tree.value(p.x, p.y, values, degrees)
                guard raw.isFinite else { return nil }
                let value = rule.above ? raw : -raw
                if abs(value) <= tolerance { return p }
                if (a.v < 0) == (value < 0) { a = (p, value) }
                else { b = (p, value) }
            }
            return nil
        }
        let shaded = rule.shaded
        func draw(_ a: Vertex, _ b: Vertex, _ c: Vertex) {
            guard a.v.isFinite, b.v.isFinite, c.v.isFinite else { return }
            if max(a.v, b.v, c.v) < 0 { return }
            if min(a.v, b.v, c.v) >= 0 {
                if shaded { emit([a.p, b.p, c.p], true) }
                return
            }
            var polygon = [GraphPoint]()
            var first: GraphPoint?, second: GraphPoint?
            func edge(_ u: Vertex, _ v: Vertex) -> Bool {
                if shaded && u.v >= 0 { polygon.append(u.p) }
                guard (u.v < 0) != (v.v < 0) else { return true }
                guard let point = zero(u, v) else { return false }
                if shaded { polygon.append(point) }
                if first == nil { first = point } else { second = point }
                return true
            }
            // A mixed triangle crosses twice. Finish both roots before emitting
            // anything: a singular edge must discard the entire triangle.
            guard edge(a, b), edge(b, c), edge(c, a) else { return }
            if shaded { emit(polygon, true) }
            if let first, let second { emit([first, second], false) }
        }
        // Probe near-boundary cells at the centre without subdividing the
        // entire viewport. Four triangles share this exact sample.
        var remaining = 4096
        var previous = row(0)
        for j in 1...rows {
            let current = row(j)
            for i in 0..<cols {
                let a = previous[i], b = previous[i+1], c = current[i+1], d = current[i]
                let low = min(a.v,b.v,c.v,d.v), high = max(a.v,b.v,c.v,d.v)
                if remaining > 0 && min(abs(low),abs(high)) <= high - low {
                    remaining -= 1
                    let p = GraphPoint((a.p.x+c.p.x)/2, (a.p.y+c.p.y)/2)
                    let value = rule.tree.value(p.x,p.y,values,degrees)
                    let m: Vertex = (p,rule.above ? value : -value)
                    draw(a,b,m); draw(b,c,m); draw(c,d,m); draw(d,a,m)
                } else {
                    draw(a,b,d); draw(d,b,c)
                }
            }
            previous = current
        }
    }
}

extension MathGraph {
    // Send complete editable layers only. A layer that cannot fit stays local
    // so a proposal can never replace it with an incomplete set of vertices.
    func tutorPayload() -> (text: String, retained: [GraphLayer]) {
        let editable = layers.filter { !$0.hidden && $0.kind != .sketch }
        var included = [GraphLayer]()
        var retained = [GraphLayer]()
        var series = [[String: Any]]()
        func encode() -> String? {
            var visible = self
            visible.layers = included
            visible.reconcile()
            var data: [String: Any] = [
                "axes": [xLabel, yLabel], "center": [center.x, center.y], "series": series,
                "width": width, "values": visible.values, "degrees": degrees,
            ]
            if let tax = unitTax, GraphMarket(visible, tax: tax) != nil { data["unitTax"] = tax }
            if let tickX { data["tickX"] = tickX }
            if let tickY { data["tickY"] = tickY }
            guard let bytes = try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        var text = encode() ?? ""
        for layer in editable {
            guard series.count < 24 else { retained.append(layer); continue }
            var item: [String: Any] = ["name": layer.label, "dashed": layer.dashed, "color": layer.color]
            if layer.kind == .formula {
                item["equation"] = layer.text
            } else {
                item["kind"] = layer.kind.rawValue
                if layer.triangle == true { item["triangle"] = true }
                item["points"] = layer.points.map { [$0.x, $0.y] }
            }
            if let n = layer.lower { item["minX"] = n; item["openLeft"] = layer.openLeft }
            if let n = layer.upper { item["maxX"] = n; item["openRight"] = layer.openRight }
            series.append(item)
            included.append(layer)
            if let next = encode(), next.utf16.count <= 5400 {
                text = next
            } else {
                series.removeLast()
                included.removeLast()
                retained.append(layer)
            }
        }
        return (text, retained)
    }
}

// A deliberately small interchange format for tutor suggestions. The response
// describes a new preview, never a command, object identifier or file location.
struct GraphProposal: Decodable {
    struct Series: Decodable {
        let equation: String?
        let name: String?
        let kind: String?
        let points: [[Double]]?
        let dashed: Bool?
        let color: Int?
        let minX: Double?
        let maxX: Double?
        let openLeft: Bool?
        let openRight: Bool?
        let triangle: Bool?
    }
    var unitTax: Double?
    var axes: [String]?
    var center: [Double]?
    var width: Double?
    var ticks: [Double]?
    var series: [Series]
    var values: [String: Double]?
    var explanation: String?
    var claims: [Claim]?

    static func read(_ text: String, base: MathGraph, color: Int = GraphLayer.black,
                     tidySketch: Bool = false) throws -> (MathGraph, String) {
        guard text.utf8.count <= 48000, let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
            start < end,
            let plan = try? JSONDecoder().decode(Self.self, from: Data(text[start...end].utf8)),
            (1...24).contains(plan.series.count)
        else { throw GraphError("没有可用的图形建议，请补充轴名或公式后重试。") }
        let invalid = GraphError("图形建议包含无效的坐标或公式，已保留原稿。")
        var graph = base
        graph.layers = []
        graph.unitTax = nil
        if let axes = plan.axes {
            guard axes.count == 2 else { throw invalid }
            graph.xLabel = axes[0]
            graph.yLabel = axes[1]
        }
        if let center = plan.center {
            guard center.count == 2 else { throw invalid }
            graph.center = GraphPoint(center[0], center[1])
        }
        if let width = plan.width { graph.width = width }
        if let ticks = plan.ticks {
            guard ticks.count == 2 else { throw invalid }
            graph.tickX = ticks[0]
            graph.tickY = ticks[1]
        }
        let retained = base.tutorPayload().retained
        let localIDs = Set(retained.map(\.id))
        for series in plan.series {
            let points = try (series.points ?? []).map { pair -> GraphPoint in
                guard pair.count == 2 else { throw invalid }
                return GraphPoint(pair[0], pair[1])
            }
            guard let kind = GraphLayer.Kind(rawValue: series.equation == nil ? (series.kind ?? "spline") : "formula")
            else { throw invalid }
            // Match only a unique unchanged layer. Providers may omit optional flags.
            let matches = base.layers.filter { original in
                !original.hidden && !localIDs.contains(original.id) && original.kind == kind &&
                    original.text == (series.equation ?? "") &&
                    original.points.count == points.count &&
                    zip(original.points, points).allSatisfy { $0.x == $1.x && $0.y == $1.y } &&
                    original.lower == series.minX && original.upper == series.maxX
            }
            let prior = matches.count == 1 ? matches.first : nil
            var layer = GraphLayer(
                kind: kind, text: series.equation ?? "", label: series.name ?? "",
                points: points, color: series.color ?? color, dashed: series.dashed ?? false,
                lower: series.minX, upper: series.maxX,
                openLeft: series.openLeft ?? prior?.openLeft ?? false,
                openRight: series.openRight ?? prior?.openRight ?? false,
                triangle: series.triangle ?? prior?.triangle)
            if let prior, !graph.layers.contains(where: { $0.id == prior.id }) {
                layer.id = prior.id
                layer.points = prior.points
                layer.showEquation = prior.showEquation
                layer.showSamples = prior.showSamples
                layer.color = series.color ?? prior.color
                layer.dashed = series.dashed ?? prior.dashed
                layer.label = series.name ?? prior.label
            }
            guard layer.valid else { throw invalid }
            // Some assistants send sampled approximations even for simple
            // geometry. Only regularize newly proposed, unconstrained paths
            // in automatic cleanup. An explicitly requested trace stays exact.
            if tidySketch, prior == nil, kind == .spline || kind == .sketch,
               layer.triangle != true, layer.lower == nil, layer.upper == nil,
               !layer.openLeft, !layer.openRight {
                var stroke = layer
                stroke.kind = .sketch
                if let fit = GraphSketch.recognize(stroke) { layer = fit.layer }
            }
            graph.layers.append(layer)
        }
        graph.layers.append(contentsOf: retained)
        graph.reconcile()
        for (key, n) in plan.values ?? [:] {
            guard var parameter = graph.parameters[key], n.isFinite, abs(n) <= 1e8 else { throw invalid }
            parameter.value = n
            parameter.min = min(parameter.min, n)
            parameter.max = max(parameter.max, n)
            // Retain the user's step unless the expanded range exceeds the slider limit.
            let span = parameter.max - parameter.min
            if span / parameter.step > 1e7 { parameter.step = (span / 1e7).nextUp }
            guard parameter.valid else { throw invalid }
            graph.parameters[key] = parameter
        }
        if let tax = plan.unitTax {
            guard GraphMarket(graph, tax: tax) != nil else { throw invalid }
            graph.unitTax = tax
        } else if let tax = base.unitTax, GraphMarket(graph, tax: tax) != nil {
            graph.unitTax = tax
        }
        if graph.xLabel.lowercased() == "q" {
            graph.guides = true
            graph.intersections = true
        }
        guard graph.valid else { throw invalid }
        let checks = (plan.claims ?? []).prefix(8).map { $0.verify(graph) }
        let report = checks.isEmpty ? NSLocalizedString("未提供可核对的结构化数值", tableName: "Canvas", comment: "") : checks.joined(separator: "\n")
        let explanation = String((plan.explanation ?? "").prefix(800))
        return (graph, explanation + "\n\n" + NSLocalizedString("本机核对", tableName: "Canvas", comment: "") + " · " + report)
    }
}

// Preserve newer graph payloads byte for byte. Unknown versions are preview-only.
struct GraphArchive: Codable, Equatable {
    private struct Header: Decodable { let version: Int }
    let raw: Data
    let graph: MathGraph?
    init(_ graph: MathGraph) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try self.init(raw: encoder.encode(graph))
    }
    init(raw: Data) throws {
        guard !raw.isEmpty, raw.count <= 1_048_576 else { throw GraphError("图形数据过大。") }
        let version = try JSONDecoder().decode(Header.self, from: raw).version
        guard version >= 1 else { throw GraphError("图形版本无效。") }
        self.raw = raw
        graph = version == 1 ? try JSONDecoder().decode(MathGraph.self, from: raw) : nil
        if let graph, !graph.valid { throw GraphError("图形数据无效。") }
    }
    init(from decoder: Decoder) throws {
        try self.init(raw: decoder.singleValueContainer().decode(Data.self))
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

extension GraphLayer {
    // Reduce pencil jitter in math space before fitting an interpolating spline.
    // The original layer remains hidden and can be revealed from Layers.
    func smoothed(tolerance: Double) -> GraphLayer? {
        guard kind == .sketch, valid else { return nil }
        var kept = Set([0, points.count - 1])
        var pending = [(0, points.count - 1)]
        while let (lo, hi) = pending.popLast(), kept.count < 96 {
            let a = points[lo]
            let b = points[hi]
            let dx = b.x - a.x
            let dy = b.y - a.y
            var best = tolerance
            var pivot: Int?
            for index in (lo + 1)..<hi {
                let p = points[index]
                let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(1e-20, dx * dx + dy * dy)))
                let distance = p.distance(GraphPoint(a.x + t * dx, a.y + t * dy))
                if distance > best {
                    pivot = index
                    best = distance
                }
            }
            if let pivot {
                kept.insert(pivot)
                pending += [(lo, pivot), (pivot, hi)]
            }
        }
        var copy = self
        copy.id = UUID()
        copy.kind = .spline
        copy.points = kept.sorted().map { points[$0] }
        return copy
    }
}

struct GraphMarket {
    let demand: [Double], supply: [Double]
    let quantity, buyer, seller, tax, originalQ, originalP: Double
    var consumer: Double { (demand[0]-buyer)*quantity/2 }
    var producer: Double { (seller-supply[0])*quantity/2 }
    var revenue: Double { tax*quantity }
    var loss: Double { (originalQ-quantity)*tax/2 }
    init?(_ graph: MathGraph, tax t: Double) {
        guard t.isFinite, t >= 0, t <= 1e8, graph.xLabel.lowercased() == "q", graph.yLabel.lowercased() == "p" else { return nil }
        let lines = graph.layers.compactMap { layer -> (GraphLayer, [Double])? in
            guard let f = GraphFunction(layer, graph), f.rule.axis == .horizontal, !f.rule.shaded,
                  let p = f.rule.tree.polynomial(f.values, f.degrees), p[2] == 0, p[1] != 0 else { return nil }
            return (layer,p)
        }
        guard lines.count == 2, let d = lines.first(where: { $0.1[1] < 0 }),
              let s = lines.first(where: { $0.1[1] > 0 }) else { return nil }
        demand = d.1; supply = s.1; tax = t
        let gap = demand[0] - supply[0], slope = supply[1]-demand[1]
        originalQ = gap / slope
        originalP = supply[0] + originalQ*supply[1]
        quantity = (gap-t)/slope
        buyer = demand[0] + quantity*demand[1]
        seller = supply[0] + quantity*supply[1]
        guard quantity > 0, seller >= 0, originalQ <= 1e9, buyer <= 1e9, originalP.isFinite,
              d.0.includes(0), s.0.includes(0), d.0.includes(originalQ), s.0.includes(originalQ),
              consumer.isFinite, producer.isFinite else { return nil }
    }
}

struct GraphTriangle {
    let vertices: [GraphPoint]
    let area: Double
    var flat: Bool { area <= 1e-12 * pow(lengths.max() ?? 1, 2) }
    var lengths: [Double] { (0..<3).map { vertices[$0].distance(vertices[($0+1)%3]) } }
    var midpoints: [GraphPoint] {
        (0..<3).map { i in
            let a = vertices[i], b = vertices[(i+1)%3]
            return GraphPoint((a.x+b.x)/2,(a.y+b.y)/2)
        }
    }
    var angles: [Double] {
        (0..<3).map { i in
            let o = vertices[i], u = vertices[(i+1)%3], v = vertices[(i+2)%3]
            let dot = (u.x-o.x)*(v.x-o.x)+(u.y-o.y)*(v.y-o.y)
            return atan2(2*area,dot)*180/Double.pi
        }
    }
    init?(_ layer: GraphLayer) {
        guard layer.triangle == true, layer.kind == .spline, layer.points.count == 3 else { return nil }
        vertices = layer.points
        let a = vertices[0], b = vertices[1], c = vertices[2]
        area = abs((b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x))/2
    }
    static func make(_ graph: MathGraph, color: Int = GraphLayer.black) -> GraphLayer {
        let cx = graph.center.x, cy = graph.center.y, u = graph.width/12
        return GraphLayer(kind: .spline, points: [.init(cx-2*u,cy-1.5*u),.init(cx+2*u,cy-1.5*u),
            .init(cx-2*u,cy+1.5*u)], color: color, triangle: true)
    }
}

extension GraphProposal {
    struct Claim: Decodable {
        let kind: String
        let first: Int
        let second: Int?
        let x: Double
        let value: Double
        func verify(_ graph: MathGraph) -> String {
            let unknown = NSLocalizedString("无法核实", tableName: "Canvas",comment:"")
            guard graph.layers.indices.contains(first), let f = GraphFunction(graph.layers[first],graph),
                  f.rule.axis == .horizontal, !f.rule.shaded, abs(x) <= 1e9 else { return unknown }
            let actual: Double
            if kind == "slope" {
                guard let slope = f.derivative(x) else { return unknown }
                actual = slope
            } else if ["intersection","equilibrium"].contains(kind), let j = second, j != first,
                      graph.layers.indices.contains(j), let g = GraphFunction(graph.layers[j],graph),
                      g.rule.axis == .horizontal, !g.rule.shaded {
                actual = f.eval(x)
                let other = g.eval(x)
                guard actual.isFinite, other.isFinite else { return unknown }
                if abs(actual-other)>1e-7 {
                    let hits = f.crossings(g,view:GraphViewport(graph,CGSize(width:600,height:400)))
                    return NSLocalizedString("交点不一致", tableName: "Canvas",comment:"") + "  " + hits.prefix(3).map(\.label).joined(separator:", ")
                }
            } else { return unknown }
            guard actual.isFinite else { return unknown }
            return NSLocalizedString(abs(actual-value)<1e-7 ? "已核对" : "数值不一致",comment:"")
                + "  x=" + graphNumber(x) + "  " + graphNumber(value) + " → " + graphNumber(actual)
        }
    }
}
