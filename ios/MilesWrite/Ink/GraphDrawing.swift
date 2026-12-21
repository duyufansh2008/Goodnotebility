import SwiftUI
import UIKit

// Per-editor cache. Keep paths in local coordinates; color, selection and
// readout are deliberately drawn separately. Export creates its own drawing.
final class GraphRenderCache {
    final class Geometry {
        let stroke: CGPath
        let fill: CGPath
        let last: CGPoint?
        init(_ stroke: CGPath, _ fill: CGPath, _ last: CGPoint?) {
            self.stroke = stroke
            self.fill = fill
            self.last = last
        }
    }
    final class Roots {
        let points: [GraphPoint]
        init(_ points: [GraphPoint]) { self.points = points }
    }
    let paths = NSCache<NSString, Geometry>()
    private let pairs = NSCache<NSString, Roots>()
    init() {
        paths.countLimit = 32
        paths.totalCostLimit = 120000
        pairs.countLimit = 96
    }
    func crossings(_ a: GraphFunction, _ b: GraphFunction, _ view: GraphViewport) -> [GraphPoint] {
        let key = (a.renderKey(view) + "|" + b.renderKey(view)) as NSString
        if let cached = pairs.object(forKey: key) { return cached.points }
        let result = a.crossings(b, view: view)
        pairs.setObject(Roots(result), forKey: key)
        return result
    }
}

struct GraphDrawing {

    let graph: MathGraph
    let size: CGSize
    var dark = false
    var selected: UUID?
    var trace: GraphPoint?
    var draft: GraphLayer?
    var cache: GraphRenderCache?
    var view: GraphViewport { GraphViewport(graph, size) }

    static func ink(_ index: Int, dark: Bool) -> UIColor {
        let hues: [UInt32] =
            dark
            ? [0x80baff, 0xff996f, 0x65e4b7, 0xed91be, 0xd0a5ff, 0xffd869, 0xf3f4f7]
            : [0x155ab5, 0xc64916, 0x007967, 0xaf3167, 0x7443b0, 0x956300, 0x000000]
        let n = hues.indices.contains(index) ? hues[index] : hues[GraphLayer.black]
        return UIColor(
            red: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
    }

    func path(_ pts: [CGPoint], spline: Bool = false) -> CGPath {
        let p = CGMutablePath()
        guard let start = pts.first else { return p }
        p.move(to: start)
        for i in 1..<pts.count {
            if spline && pts.count > 2 {
                let a = pts[max(0, i - 2)]
                let b = pts[i - 1]
                let c = pts[i]
                let d = pts[min(i + 1, pts.count - 1)]
                p.addCurve(
                    to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                    control2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
            } else {
                p.addLine(to: pts[i])
            }
        }
        return p
    }

    func draw(_ c: CGContext) {
        guard size.width > 1, size.height > 1 else { return }
        let v = view
        let rect = CGRect(origin: .zero, size: size)
        let paper = dark ? UIColor(white: 0.104, alpha: 1) : .white
        let ink = dark ? Self.ink(GraphLayer.black, dark: true)
            : UIColor(red: 36/255, green: 50/255, blue: 68/255, alpha: 1)
        c.saveGState()
        UIGraphicsPushContext(c)
        defer {
            UIGraphicsPopContext()
            c.restoreGState()
        }
        c.clip(to: rect)
        c.setFillColor(paper.cgColor)
        c.fill(rect)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        func screen(_ point: GraphPoint) -> CGPoint {
            let p = v.screen(point)
            return CGPoint(x: min(1e6, max(-1e6, p.x)), y: min(1e6, max(-1e6, p.y)))
        }
        func line(_ path: CGPath, _ color: UIColor, _ thickness: CGFloat = 2.1, _ dashed: Bool = false) {
            c.setLineWidth(thickness)
            c.setLineDash(phase: 0, lengths: dashed ? [6, 5] : [])
            c.setStrokeColor(color.cgColor)
            c.addPath(path)
            c.strokePath()
        }
        func mark(_ p: CGPoint, _ color: UIColor, open: Bool = false, radius: CGFloat = 4) {
            guard rect.insetBy(dx: -10, dy: -10).contains(p) else { return }
            let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
            c.setFillColor((open ? paper : color).cgColor)
            c.fillEllipse(in: r)
            c.setLineWidth(1.6)
            c.setLineDash(phase: 0, lengths: [])
            c.setStrokeColor((open ? color : paper).cgColor)
            c.strokeEllipse(in: r)
        }
        func text(_ s: String, at p: CGPoint, color: UIColor, bold: Bool = false, centered: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: bold ? 13 : 11, weight: bold ? .semibold : .regular),
                .foregroundColor: color, .backgroundColor: paper.withAlphaComponent(0.86),
            ]
            let value = String(s.prefix(48)) as NSString
            let w = value.size(withAttributes: attributes).width
            let origin = CGPoint(
                x: max(3, min(size.width - w - 4, p.x - (centered ? w / 2 : 0))),
                y: max(2, min(size.height - 18, p.y)))
            value.draw(at: origin, withAttributes: attributes)
        }
        let zero = screen(GraphPoint(0, 0))
        let axisX = min(size.width - 18, max(12, zero.x))
        let axisY = min(size.height - 18, max(12, zero.y))
        func ticks(_ horizontal: Bool) {
            let pi = horizontal && graph.piTicks
            let step = v.step(pi, horizontal ? graph.tickX : graph.tickY)
            let low = horizontal ? v.left : v.bottom
            let high = horizontal ? v.right : v.top
            let begin = ceil(low / step)
            var prior = -Double.infinity
            for j in 0..<220 {
                let n = (begin + Double(j)) * step
                if n > high { break }
                if abs(n) < step * 1e-6 { continue }
                let p = screen(horizontal ? GraphPoint(n, 0) : GraphPoint(0, n))
                let gridPath =
                    horizontal
                    ? [CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: size.height)]
                    : [CGPoint(x: 0, y: p.y), CGPoint(x: size.width, y: p.y)]
                if graph.grid { line(path(gridPath), ink.withAlphaComponent(dark ? 0.20 : 0.105), 0.75) }
                let tick =
                    horizontal
                    ? [CGPoint(x: p.x, y: axisY - 3), CGPoint(x: p.x, y: axisY + 3)]
                    : [CGPoint(x: axisX - 3, y: p.y), CGPoint(x: axisX + 3, y: p.y)]
                line(path(tick), ink, 0.9)
                let pos = horizontal ? p.x : size.height - p.y
                guard pos - prior >= (horizontal ? 32 : 20), pos > 9,
                    pos < (horizontal ? size.width : size.height) - 25
                else { continue }
                prior = pos
                var title = graphNumber(n, precision: 5)
                if pi {
                    let k = n / Double.pi
                    if abs(k) == 0.5 {
                        title = (k < 0 ? "−" : "") + "π/2"
                    } else {
                        title = (abs(k) == 1 ? (k < 0 ? "−" : "") : graphNumber(k, precision: 4)) + "π"
                    }
                }
                text(
                    title, at: horizontal ? CGPoint(x: p.x, y: axisY + 5) : CGPoint(x: axisX + 6, y: p.y - 7),
                    color: ink.withAlphaComponent(0.82), centered: horizontal)
            }
        }
        ticks(true)
        ticks(false)
        if (0...size.height).contains(zero.y) {
            let w = size.width - 4
            let y = zero.y
            line(path([CGPoint(x: 0, y: y), CGPoint(x: w, y: y)]), ink, 1.25)
            line(path([CGPoint(x: w - 6, y: y - 3), CGPoint(x: w, y: y), CGPoint(x: w - 6, y: y + 3)]), ink, 1.4)
        }
        if (0...size.width).contains(zero.x) {
            let x = zero.x
            line(path([CGPoint(x: x, y: size.height), CGPoint(x: x, y: 4)]), ink, 1.25)
            line(path([CGPoint(x: x - 3, y: 10), CGPoint(x: x, y: 4), CGPoint(x: x + 3, y: 10)]), ink, 1.4)
        }
        text(graph.xLabel, at: .init(x: size.width - 20, y: axisY - 22), color: ink, bold: true)
        text(graph.yLabel, at: .init(x: axisX + 8, y: 3), color: ink, bold: true)
        if rect.contains(zero) { text("0", at: .init(x: zero.x - 14, y: zero.y + 5), color: ink) }

        if let tax = graph.unitTax, let m = GraphMarket(graph, tax: tax) {
            let q = m.quantity, b = m.buyer, s = m.seller
            func area(_ vertices: [GraphPoint], _ tone: Int) {
                c.addPath(path(vertices.map(screen)))
                c.setFillColor(Self.ink(tone, dark: dark).withAlphaComponent(0.19).cgColor)
                c.fillPath()
            }
            area([.init(0,m.demand[0]),.init(q,b),.init(0,b)],0)
            area([.init(0,m.supply[0]),.init(q,s),.init(0,s)],1)
            area([.init(0,s),.init(0,b),.init(q,b),.init(q,s)],2)
            area([.init(q,b),.init(q,s),.init(m.originalQ,m.originalP)],3)
            let high = screen(.init(q,b)), low = screen(.init(q,s))
            line(path([screen(.init(0,b)),high,low,screen(.init(0,s))]),ink,1,true)
            line(path([low,screen(.init(q,0))]),ink,1,true)
            mark(high,Self.ink(0,dark:dark))
            mark(low,Self.ink(1,dark:dark))
            text("Q = " + graphNumber(q) + "   Pb = " + graphNumber(b) + "   Ps = " + graphNumber(s),
                 at: .init(x: 8, y: 4), color: ink, bold: true)
            text("CS " + graphNumber(m.consumer) + "   PS " + graphNumber(m.producer)
                 + "   T " + graphNumber(m.revenue) + "   DWL " + graphNumber(m.loss),
                 at: .init(x: 8, y: 22), color: ink)
        }
        var functions = [GraphFunction]()
        var labels: [(String, CGPoint, UIColor)] = []
        for layer in graph.layers + (draft.map { [$0] } ?? []) where !layer.hidden {
            let color = Self.ink(layer.color, dark: dark)
            let active = layer.id == selected
            let dash = layer.dashed || layer.id == draft?.id
            let thickness: CGFloat = active ? 2.8 : 2.1
            var last: CGPoint?
            if let f = GraphFunction(layer, graph) {
                if f.rule.axis != .implicit && !f.rule.shaded { functions.append(f) }
                let key = f.renderKey(v) as NSString
                let geometry: GraphRenderCache.Geometry
                if let hit = cache?.paths.object(forKey: key) {
                    geometry = hit
                    last = hit.last
                } else {
                    var cost = 0
                    let stroke = CGMutablePath()
                    let fill = CGMutablePath()
                    if f.rule.axis == .implicit {
                        f.contours(v) { points, shaded in
                            cost += points.count
                            let shape = path(points.map(screen))
                            if shaded {
                                fill.addPath(shape)
                                fill.closeSubpath()
                            } else {
                                stroke.addPath(shape)
                                if last == nil { last = points.lazy.map(screen).first { rect.insetBy(dx: 8, dy: 8).contains($0) } }
                            }
                        }
                    } else {
                        for branch in f.paths(v) {
                            cost += branch.count
                            let pts = branch.map(screen)
                            guard let a = pts.first, let b = pts.last else { continue }
                            stroke.addPath(path(pts))
                            if let p = pts.last(where: { rect.insetBy(dx: 28, dy: 22).contains($0) }) {
                                last = p
                            } else if pts.count == 2 {
                                last = CGPoint(x: a.x * 0.14 + b.x * 0.86, y: a.y * 0.14 + b.y * 0.86)
                            }
                            if f.rule.shaded {
                                fill.addPath(path(pts))
                                if f.rule.axis == .vertical {
                                    let x = f.rule.above ? size.width : 0
                                    fill.addLine(to: .init(x: x, y: b.y))
                                    fill.addLine(to: .init(x: x, y: a.y))
                                } else {
                                    let y = f.rule.above ? 0 : size.height
                                    fill.addLine(to: .init(x: b.x, y: y))
                                    fill.addLine(to: .init(x: a.x, y: y))
                                }
                                fill.closeSubpath()
                            }
                        }
                    }
                    geometry = .init(stroke, fill, last)
                    cache?.paths.setObject(geometry, forKey: key, cost: cost)
                }
                let stroke = geometry.stroke, fill = geometry.fill
                if !fill.isEmpty {
                    c.addPath(fill)
                    c.setFillColor(color.withAlphaComponent(0.15).cgColor)
                    c.fillPath()
                }
                line(stroke, color, thickness, dash || f.rule.strict)
                if f.rule.axis == .horizontal {
                    for (bound, open) in [(layer.lower, layer.openLeft), (layer.upper, layer.openRight)] {
                        if let bound {
                            let y = f.rule.tree.value(bound, 0, f.values, f.degrees)
                            if y.isFinite { mark(screen(.init(bound, y)), color, open: open) }
                        }
                    }
                }
            } else if let tri = GraphTriangle(layer) {
                let pts = tri.vertices.map(screen)
                line(path(pts + [pts[0]]),color,thickness,dash)
                for i in 0..<3 {
                    let m = screen(tri.midpoints[i])
                    mark(m,color,radius:2.5)
                    if rect.contains(m) { labels.append((graphNumber(tri.lengths[i],precision:5),m,color)) }
                    if rect.contains(pts[i]), !tri.flat {
                        labels.append((graphNumber(tri.angles[i],precision:4) + "°",pts[i],color))
                    }
                }
                let centroid = CGPoint(x: pts.map(\.x).reduce(0,+)/3, y: pts.map(\.y).reduce(0,+)/3)
                if rect.contains(centroid) {
                    text(tri.flat ? NSLocalizedString("三点共线", tableName: "Canvas",comment:"") : "S = " + graphNumber(tri.area,precision:5),
                         at:centroid, color:color, bold:true, centered:true)
                }
                last = pts.last
            } else if layer.kind == .sketch || layer.kind == .spline {
                let pts = layer.points.map(screen)
                line(path(pts, spline: layer.kind == .spline), color, thickness, dash)
                last = pts.last
            }
            if layer.kind == .point || layer.kind == .note { last = layer.points.first.map(screen) }
            if layer.kind == .point || (active && layer.kind != .sketch) || layer.kind == .segment
                || (layer.kind == .spline && layer.showSamples == true) {
                for point in layer.points { mark(screen(point), color, radius: active ? 5.6 : 4) }
            }
            if let p = last, rect.contains(p) {
                if layer.showEquation == true, !layer.equation.isEmpty {
                    let name = layer.label.isEmpty ? "" : layer.label + "  "
                    labels.append((name + layer.displayedEquation, p, color))
                } else if !layer.label.isEmpty || layer.kind == .point {
                    labels.append((layer.title, p, color))
                }
            }
        }
        if graph.intersections {
            var seen = [GraphPoint]()
            let shown = graph.crossingPair.map { pair in functions.filter { pair.contains($0.layer.id) } }
                ?? Array(functions.prefix(8))
            for (i, f) in shown.enumerated() {
                for g in shown.dropFirst(i + 1) {
                    for p in (cache?.crossings(f, g, v) ?? f.crossings(g, view: v)) where seen.count < 24 && rect.contains(v.screen(p)) {
                        guard !seen.contains(where: { $0.distance(p) < 1e-7 }) else { continue }
                        seen.append(p)
                        let s = screen(p)
                        if graph.guides {
                            line(path([CGPoint(x: zero.x, y: s.y), s, CGPoint(x: s.x, y: zero.y)]), ink, 1, true)
                        }
                        mark(s, ink, radius: 5)
                        labels.append(((graph.guides ? "E\(seen.count) " : "") + "≈" + p.label, s, ink))
                    }
                }
            }
            if graph.crossingPair == nil && functions.count > 8 || seen.count == 24 {
                text(NSLocalizedString("自动求交最多取前 8 条、显示 24 点。可在分析中指定两条。", tableName: "Canvas", comment: ""),
                     at: CGPoint(x: 5, y: size.height - 20), color: ink)
            }
        }
        if let trace {
            let p = screen(trace)
            line(path([CGPoint(x: 0, y: p.y), CGPoint(x: size.width, y: p.y)]), ink.withAlphaComponent(0.55), 1, true)
            line(path([CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: size.height)]), ink.withAlphaComponent(0.55), 1, true)
            mark(p, ink, radius: 5)
            labels.append(("≈" + trace.label, p, ink))
        }
        for (label, p, color) in labels { text(label, at: CGPoint(x: p.x + 7, y: p.y - 21), color: color, bold: true) }
    }

    func preview(scale: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }
    func pdf() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { renderer in
            renderer.beginPage()
            draw(renderer.cgContext)
        }
    }
}

struct GraphPicture: View {
    let graph: MathGraph
    var selected: UUID?
    var trace: GraphPoint?
    var draft: GraphLayer?
    @State private var cache = GraphRenderCache()
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        SwiftUI.Canvas { context, size in
            let drawing = GraphDrawing(
                graph: graph, size: size, dark: scheme == .dark, selected: selected, trace: trace, draft: draft, cache: cache)
            context.withCGContext { drawing.draw($0) }
        }
        .clipped()
        .accessibilityLabel(Text(verbatim: graph.accessibleTitle))
    }
}

extension MathGraph {
    var accessibleTitle: String {
        "\(xLabel), \(yLabel) · " + layers.filter { !$0.hidden }.map(\.title).joined(separator: ", ")
    }

    func block(_ original: BoardBlock) throws -> BoardBlock {
        guard valid else { throw GraphError("请检查图形范围、公式和点数。") }
        var copy = original
        copy.diagram = nil
        copy.mathArchive = try GraphArchive(self)
        copy.thumbnail = nil
        if copy.title.isEmpty { copy.title = xLabel + " / " + yLabel + " · " + (layers.first?.title ?? "Graph") }
        copy.data = GraphDrawing(graph: self, size: outputSize(copy.frame)).preview().pngData()
        guard copy.valid else { throw GraphError("图形无法保存。") }
        return copy
    }
}
