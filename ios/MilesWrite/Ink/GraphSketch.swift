import Foundation
import Accelerate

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
        let labels: Set<UUID> = id == nil && count == nil ? likelyLettering(in: base) : []
        for (i, layer) in base.layers.enumerated()
            where !layer.hidden && layer.kind == .sketch && (id == nil || id == layer.id) {
            if labels.contains(layer.id) { result.skipped += 1; continue }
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

    // Short adjacent pen strokes beside much longer curves are often parts
    // of the same annotation (TC, FC, ...). Keep the entire cluster intact.
    // Explicitly choosing a single stroke bypasses this heuristic.
    private static func likelyLettering(in graph: MathGraph) -> Set<UUID> {
        var boxes = [(id: UUID, center: GraphPoint, span: Double)]()
        for layer in graph.layers where !layer.hidden && layer.kind == .sketch {
            let xs = layer.points.map(\.x), ys = layer.points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
            boxes.append((layer.id, .init((x0+x1)/2, (y0+y1)/2), max(x1-x0, y1-y0)))
        }
        guard let longest = boxes.map({ $0.span }).max(), longest > 0 else { return [] }
        let short = boxes.filter { $0.span < longest * 0.16 }
        var keep = Set<UUID>()
        for a in short {
            for b in short where a.id != b.id && a.center.distance(b.center) < 1.6 * max(a.span, b.span) {
                keep.insert(a.id)
                keep.insert(b.id)
            }
        }
        return keep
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
        let line = chord > 1e-8 && length < chord * 1.18
            ? straightened(samples, source, start: start, end: end, chord: chord) : nil
        guard source.points.count >= 6 else { return line }
        let xs = samples.map(\.x), ys = samples.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        let rx = (x1-x0)/2, ry = (y1-y0)/2
        guard min(rx, ry) > 1e-8 else { return line }
        if chord < 0.72 * max(rx, ry), source.points.count >= 9 {
            let center = GraphPoint(x0+rx, y0+ry)
            let closed = oval(samples, source, center: center, rx: rx, ry: ry)
                ?? tiltedEllipse(samples, source, center: center)
            if let closed { return closed }
        }
        // A shallow U can also pass a straight-line tolerance. Prefer its
        // vertex when both arms fit, but ignore tiny ripples in flat lines.
        if line != nil, min(rx, ry) < 0.03 * max(rx, ry) { return line }
        if let vertical = parabola(samples, source, middle: x0+rx, rx: rx, ry: ry) { return vertical }
        // Horizontal parabolas use the same fit after swapping axes, then
        // become editable x=f(y) formulas in the original coordinate system.
        let swapped = samples.map { GraphPoint($0.y, $0.x) }
        guard let side = parabola(swapped, source, middle: y0+ry, rx: ry, ry: rx) else { return line }
        let equation = "x=" + side.layer.equation.dropFirst(2).replacingOccurrences(of: "x", with: "y")
        let curve = GraphLayer(kind: .formula, text: equation, label: source.label,
                               color: source.color, dashed: source.dashed, showEquation: true)
        return curve.valid ? Fit(shape: .parabola, layer: curve) : nil
    }

    private static func principalAngle(_ points: [GraphPoint], about center: GraphPoint) -> Double {
        var difference = 0.0, product = 0.0
        for p in points {
            let x = p.x - center.x, y = p.y - center.y
            difference += x*x - y*y
            product += 2*x*y
        }
        return atan2(product, difference) / 2
    }

    // Use all uniformly sampled points to estimate the direction. A small
    // hook as the Pencil lifts should not define the slope of the entire line.
    private static func straightened(_ pts: [GraphPoint], _ source: GraphLayer, start: GraphPoint,
                                     end: GraphPoint, chord: Double) -> Fit? {
        let n = Double(pts.count)
        let center = GraphPoint(pts.reduce(0) { $0 + $1.x } / n, pts.reduce(0) { $0 + $1.y } / n)
        let angle = principalAngle(pts, about: center)
        let dx = cos(angle), dy = sin(angle)
        let errors = pts.map { abs(($0.x-center.x)*dy - ($0.y-center.y)*dx) / chord }
        guard rms(errors) < 0.021, (errors.max() ?? 1) < 0.061 else { return nil }
        func project(_ p: GraphPoint) -> GraphPoint {
            if abs(dx) < 0.025 { return .init(center.x, p.y) }
            if abs(dy) < 0.025 { return .init(p.x, center.y) }
            let t = (p.x-center.x)*dx + (p.y-center.y)*dy
            return .init(center.x + t*dx, center.y + t*dy)
        }
        let line = GraphLayer(kind: .segment, label: source.label, points: [project(start), project(end)],
                              color: source.color, dashed: source.dashed, showEquation: true)
        return line.valid ? Fit(shape: .line, layer: line) : nil
    }

    private static func tiltedEllipse(_ points: [GraphPoint], _ source: GraphLayer, center: GraphPoint) -> Fit? {
        let angle = principalAngle(points, about: center)
        let c = cos(angle), s = sin(angle)
        let local = points.map { p -> GraphPoint in
            let x = p.x-center.x, y = p.y-center.y
            return .init(x*c + y*s, y*c - x*s)
        }
        let a = local.map { abs($0.x) }.max() ?? 0, b = local.map { abs($0.y) }.max() ?? 0
        guard a > 1e-8, b > 1e-8, b < 0.86*a,
              let fit = oval(local, source, center: .init(0,0), rx: a, ry: b),
              let r = fit.radii else { return nil }
        func n(_ x: Double) -> String { graphNumber(x, precision: 12) }
        let x = "(x-(\(n(center.x))))", y = "(y-(\(n(center.y))))"
        let u = "(\(x)*\(n(c))+\(y)*(\(n(s))))"
        let v = "(\(y)*\(n(c))-\(x)*(\(n(s))))"
        var layer = fit.layer
        layer.text = "\(u)^2/\(n(r.x*r.x))+\(v)^2/\(n(r.y*r.y))=1"
        guard layer.valid else { return nil }
        return Fit(shape: .ellipse, layer: layer, center: center, radii: r)
    }

    private static func rms(_ values: [Double]) -> Double {
        if values.count >= 64 {
            var rms = 0.0
            vDSP_rmsqvD(values, 1, &rms, vDSP_Length(values.count))
            return rms
        }
        return sqrt(values.reduce(0) { $0 + $1*$1 } / Double(values.count))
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
