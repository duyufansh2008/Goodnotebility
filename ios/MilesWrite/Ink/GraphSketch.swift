import Foundation

// Fits use points in mathematical units, independent of zoom, sampling speed
// and the screen's downward Y axis. The input remains a separate editable layer.
enum GraphSketch {
    enum Shape: String { case trace = "描点曲线", circle = "圆", ellipse = "椭圆", line = "线段", parabola = "抛物线" }

    struct Fit {
        let shape: Shape
        let layer: GraphLayer
        var center: GraphPoint?
        var radii: GraphPoint?
    }

    struct Preview {
        var graph: MathGraph
        var originals = Set<UUID>()
        var fits = [Fit]()
        var skipped = 0

        func overlay() -> MathGraph {
            var copy = graph
            for i in copy.layers.indices where originals.contains(copy.layers[i].id) {
                copy.layers[i].hidden = false
                copy.layers[i].dashed = true
                copy.layers[i].color = 6
            }
            return copy
        }
    }

    // A nil count requests geometric recognition. Ambiguous strokes stay
    // visible and intact. Never connect separate strokes across an erased gap.
    static func preview(_ base: MathGraph, only id: UUID?, count: Int?) throws -> Preview {
        var result = Preview(graph: base)
        for (i, layer) in base.layers.enumerated()
            where !layer.hidden && layer.kind == .sketch && (id == nil || id == layer.id) {
            let fit: Fit?
            if let count {
                let samples = resample(layer.points, count: min(128, max(2, count)))
                let curve = GraphLayer(kind: .spline, label: layer.label, points: samples,
                                       color: layer.color, dashed: layer.dashed, showSamples: true)
                fit = curve.valid ? Fit(shape: .trace, layer: curve) : nil
            } else {
                fit = recognize(layer)
            }
            guard let fit else { result.skipped += 1; continue }
            result.graph.layers[i].hidden = true
            result.originals.insert(layer.id)
            result.graph.layers.append(fit.layer)
            result.fits.append(fit)
        }
        guard !result.fits.isEmpty else {
            throw GraphError("没有可靠的匹配。可改用沿稿描点，或重新画一条轮廓。")
        }
        result.graph.reconcile()
        guard result.graph.valid else { throw GraphError("图层或点数过多，请减少选中的笔画。") }
        return result
    }

    static func resample(_ points: [GraphPoint], count: Int) -> [GraphPoint] {
        guard count >= 2, let first = points.first, let last = points.last, points.count > 1 else { return [] }
        var travel = [0.0]
        for i in 1..<points.count {
            travel.append(travel[i-1] + points[i-1].distance(points[i]))
        }
        guard let length = travel.last, length.isFinite, length > 1e-8 else { return [] }
        var result = [first], i = 1
        for j in 1..<(count - 1) {
            let target = length * Double(j) / Double(count - 1)
            while i < points.count - 1 && travel[i] < target { i += 1 }
            let span = travel[i] - travel[i-1]
            guard span > 0 else { continue }
            let t = (target - travel[i-1]) / span
            let a = points[i-1], b = points[i]
            result.append(GraphPoint(a.x + (b.x-a.x)*t, a.y + (b.y-a.y)*t))
        }
        result.append(last)
        return result
    }

    static func recognize(_ source: GraphLayer) -> Fit? {
        guard source.kind == .sketch, source.valid else { return nil }
        let samples = resample(source.points, count: 97)
        guard let start = samples.first, let end = samples.last else { return nil }
        let length = zip(samples, samples.dropFirst()).reduce(0.0) { $0 + $1.0.distance($1.1) }
        let chord = start.distance(end)
        if chord > 1e-8, length < chord * 1.12 {
            let deviations = samples.map { $0.distance(toSegmentFrom: start, to: end) / chord }
            if rms(deviations) < 0.028 && (deviations.max() ?? 1) < 0.07 {
                var a = start, b = end
                if abs(a.x-b.x) < 0.025*chord { a.x = (a.x+b.x)/2; b.x = a.x }
                if abs(a.y-b.y) < 0.025*chord { a.y = (a.y+b.y)/2; b.y = a.y }
                let line = GraphLayer(kind: .segment, label: source.label, points: [a,b],
                                      color: source.color, dashed: source.dashed, showEquation: true)
                return line.valid ? Fit(shape: .line, layer: line) : nil
            }
        }
        guard source.points.count >= 6 else { return nil }
        let xs = samples.map(\.x), ys = samples.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        let rx = (x1-x0)/2, ry = (y1-y0)/2
        guard min(rx, ry) > 1e-8 else { return nil }
        if chord < 0.72 * max(rx, ry) {
            guard source.points.count >= 9 else { return nil }
            return oval(samples, source, center: .init(x0+rx, y0+ry), rx: rx, ry: ry)
        }
        return parabola(samples, source, middle: x0+rx, rx: rx, ry: ry)
    }

    private static func rms(_ values: [Double]) -> Double {
        sqrt(values.reduce(0) { $0 + $1*$1 } / Double(values.count))
    }

    private static func oval(_ pts: [GraphPoint], _ source: GraphLayer, center: GraphPoint,
                             rx: Double, ry: Double) -> Fit? {
        let circle = min(rx, ry) >= 0.86 * max(rx, ry)
        var h = center.x, k = center.y, a = rx, b = ry
        if circle {
            // Least squares for 2hx + 2ky + c = x² + y², centered to avoid
            // subtracting nearly equal large screen/world coordinates.
            let n = Double(pts.count)
            let mx = pts.reduce(0) { $0 + $1.x } / n
            let my = pts.reduce(0) { $0 + $1.y } / n
            var xx = 0.0, yy = 0.0, xy = 0.0, xz = 0.0, yz = 0.0
            for p in pts {
                let x = p.x - mx, y = p.y - my, z = (x*x + y*y) / 2
                xx += x*x; yy += y*y; xy += x*y; xz += x*z; yz += y*z
            }
            let det = xx*yy - xy*xy
            guard det > xx*yy*1e-5 else { return nil }
            h = mx + (xz*yy - xy*yz)/det
            k = my + (yz*xx - xy*xz)/det
            a = pts.reduce(0) { $0 + $1.distance(.init(h, k)) } / n
            b = a
        }
        func clean(_ v: Double, unit: Double) -> Double {
            if abs(v.rounded()-v) <= min(0.08, unit*0.025) { return v.rounded() }
            let quantum = pow(10, floor(log10(unit)) - 3)
            return (v/quantum).rounded()*quantum
        }
        h = clean(h, unit: a); k = clean(k, unit: b)
        a = clean(a, unit: a); b = clean(b, unit: b)
        guard a > 0, b > 0, min(a,b) > 0.06*max(a,b) else { return nil }
        var angle = 0.0, travel = 0.0, errors = [Double]()
        var previous: GraphPoint?
        for p in pts {
            let q = GraphPoint((p.x-h)/a, (p.y-k)/b)
            errors.append(abs(hypot(q.x, q.y) - 1))
            if let u = previous {
                angle += atan2(u.x*q.y-u.y*q.x, u.x*q.x+u.y*q.y)
                travel += u.distance(q)
            }
            previous = q
        }
        guard (5.55...7.1).contains(abs(angle)), travel < 7.7,
              rms(errors) < 0.075, (errors.max() ?? 1) < 0.19 else { return nil }
        func n(_ v: Double) -> String { graphNumber(v, precision: 12) }
        func square(_ axis: String, _ offset: Double) -> String {
            offset == 0 ? axis + "^2" : "(" + axis + (offset > 0 ? "-" : "+") + n(abs(offset)) + ")^2"
        }
        let x = square("x", h), y = square("y", k)
        let equation = circle ? x + "+" + y + "=" + n(a*a) : x + "/" + n(a*a) + "+" + y + "/" + n(b*b) + "=1"
        let curve = GraphLayer(kind: .formula, text: equation, label: source.label,
                               color: source.color, dashed: source.dashed, showEquation: true)
        guard curve.valid else { return nil }
        return Fit(shape: circle ? .circle : .ellipse, layer: curve, center: .init(h,k), radii: .init(a,b))
    }

    private static func parabola(_ pts: [GraphPoint], _ source: GraphLayer,
                                 middle: Double, rx: Double, ry: Double) -> Fit? {
        // Solve y = a*u² + b*u + c with u in [-1, 1]. Require both arms,
        // one sweep across x and a small residual, including at the ends.
        let n = Double(pts.count)
        let meanY = pts.reduce(0) { $0 + $1.y } / n
        let u = pts.map { ($0.x-middle)/rx }
        let path = zip(u, u.dropFirst()).reduce(0.0) { $0 + abs($1.0-$1.1) }
        guard path < 2.35, abs(u[0] - u[u.count-1]) > 1.72 else { return nil }
        let mu = u.reduce(0,+)/n, mv = u.reduce(0) { $0 + $1*$1 }/n
        var xx = 0.0, xy = 0.0, yy = 0.0, xz = 0.0, yz = 0.0
        for (p,t) in zip(pts,u) {
            let x = t*t-mv, y = t-mu, z = p.y-meanY
            xx += x*x; xy += x*y; yy += y*y; xz += x*z; yz += y*z
        }
        let det = xx*yy-xy*xy
        guard det > xx*yy*1e-6 else { return nil }
        let a = (xz*yy-yz*xy)/det, b = (yz*xx-xz*xy)/det
        guard abs(a) > ry*0.45 else { return nil }
        let c = meanY-a*mv-b*mu
        let vertex = -b/(2*a)
        guard abs(vertex) < 0.8 else { return nil }
        func y(_ x: Double) -> Double { (a*x + b)*x + c }
        let errors = zip(pts,u).map { abs($0.0.y - y($0.1)) / ry }
        guard rms(errors) < 0.075, (errors.max() ?? 1) < 0.2 else { return nil }
        let side = vertex > 0 ? -1.0 : 1.0
        let control = [GraphPoint(middle+vertex*rx, y(vertex)), GraphPoint(middle+side*rx, y(side))]
        let result = GraphLayer(kind: .parabola, label: source.label, points: control, color: source.color,
                                dashed: source.dashed, showEquation: true)
        return result.valid ? Fit(shape: .parabola, layer: result) : nil
    }
}
