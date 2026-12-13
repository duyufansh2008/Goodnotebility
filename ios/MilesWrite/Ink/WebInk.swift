import PencilKit
import PDFKit

extension WebBoard {
    /// Web ink is ordered by its stable key, except moved marks, which sort
    /// immediately after their last baked eraser. A document page is a
    /// separate destination-out surface, never an eraser on the main canvas.
    struct WebInk {
        typealias Object = [String: Any]
        struct Layer: Hashable {
            let id: String
            let page: Int
            static let desk = Layer(id: "", page: 0)
        }
        struct Mark {
            let id: String
            let order: String
            let lifted: Bool
            let stroke: PKStroke?
            let masks: [CGPath]
        }
        private var layers: [Layer: [Mark]] = [:]
        private var groups = [String: String]()
        private var samples = 0
        private var budget = 6_000_000

        mutating func beginChunk() { samples = 0 }
        mutating func charge(_ amount: Int) throws {
            samples += amount
            guard samples <= 1_500_000 else { throw WebBoardError.large }
        }

        mutating func add(_ item: Object, id: String, tool: String) throws {
            let erasing = tool == "eraser"
            guard erasing || tool == "marker" || tool == "pencil" else { throw WebBoardError.unsupported }
            let lifted = item["afterEraser"] as? String
            if item["afterEraser"] != nil {
                guard !erasing, lifted?.range(of: "^[A-Za-z0-9_-]{1,96}$", options: .regularExpression) != nil
                else { throw WebBoardError.invalid }
            }
            var layer = Layer.desk
            var transform = CGAffineTransform.identity
            if item["book"] != nil {
                guard let book = item["book"] as? Object, let owner = book["id"] as? String,
                      owner.range(of: "^[A-Za-z0-9_-]{1,96}$", options: .regularExpression) != nil,
                      let page = book["page"] as? Int, (1...99999).contains(page) else { throw WebBoardError.invalid }
                layer = Layer(id: owner, page: page - 1)
                let scale = try WebBoard.value(book["scale"], 0.000001...100)
                let angle = try WebBoard.value(book["rotation"], -Double.pi...Double.pi)
                let x = try WebBoard.value(book["x"]), y = try WebBoard.value(book["y"])
                transform = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
                    .rotated(by: -angle).translatedBy(x: -x, y: -y)
            }
            var masks: [CGPath] = []
            var stroke: PKStroke?
            if erasing {
                guard item["shape"] == nil else { throw WebBoardError.invalid }
                masks.append(try mask(item, transform: transform))
            } else {
                if item["erasures"] != nil {
                    guard lifted != nil, let baked = item["erasures"] as? [Object], baked.count <= 100_000 else {
                        throw WebBoardError.invalid
                    }
                    for part in baked { masks.append(try mask(part, transform: transform)) }
                }
                let raw = try points(item)
                let size = try WebBoard.value(item["size"], 0.05...1024)
                var color = item["color"] as? String ?? (tool == "marker" ? "#f1d53c" : "#000000")
                if tool == "pencil", color == "#282828", item["customGray"] as? Bool != true { color = "#000000" }
                let ink = PKInk(tool == "marker" ? .marker : .monoline, color: UIColor(inkHex: color))
                let angle = try WebBoard.value(item["angle"] ?? 0, -6.29...6.29)
                var input = try raw.map { try sample($0, width: size, marker: tool == "marker", angle: angle, transform: transform) }
                if item["shape"] != nil {
                    guard let shape = item["shape"] as? Object else { throw WebBoardError.invalid }
                    let middle = input[input.count / 2]
                    let path = try vertices(shape)
                    try charge(path.count)
                    input = path.enumerated().map { i, p in
                        var point = middle
                        point.position = p.applying(transform)
                        point.time = Double(i) / 120
                        return point
                    }
                }
                let start = input[0].time
                var time = 0.0
                let controls = input.map { point -> PKStrokePoint in
                    time = max(time, point.time - start)
                    return PKStrokePoint(location: point.position, timeOffset: time, size: point.size, opacity: 1,
                                         force: point.force, azimuth: point.azimuth, altitude: point.altitude)
                }
                stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date()))
            }
            if let stroke, item["group"] != nil {
                guard let group = item["group"] as? String,
                      group.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil
                else { throw WebBoardError.invalid }
                groups[stroke.groupKey] = group
            }
            let mark = Mark(id: id, order: lifted ?? id, lifted: lifted != nil, stroke: stroke, masks: masks)
            layers[layer, default: []].append(mark)
        }

        private struct Sample {
            var position: CGPoint
            var time: Double
            let size: CGSize
            let force: CGFloat
            let altitude: CGFloat
            let azimuth: CGFloat
        }

        private mutating func points(_ item: Object) throws -> [Object] {
            guard let raw = item["points"] as? [Object], !raw.isEmpty else { throw WebBoardError.invalid }
            try charge(raw.count)
            return raw
        }

        private func sample(_ p: Object, width: CGFloat, marker: Bool, angle: CGFloat = 0, transform: CGAffineTransform) throws -> Sample {
            let point = try CGPoint(x: WebBoard.value(p["x"]), y: WebBoard.value(p["y"])).applying(transform)
            let force = try WebBoard.value(p["p"], 0...1)
            let altitude = try WebBoard.value(p["alt"], 0...1.571)
            let azimuth = try WebBoard.value(p["az"], -6.29...6.29)
            let roll = try WebBoard.value(p["roll"] ?? 0, 0...6.29)
            let time = try WebBoard.value(p["t"], -1e15...1e15)
            let width = width * hypot(transform.a, transform.b)
            guard abs(point.x) <= 1e8, abs(point.y) <= 1e8, width <= 32768 else { throw WebBoardError.large }
            let model = InkModel(zoom: 1, size: width, angle: angle, instrument: marker ? .marker : .pen)
            let nib = model.nib(InkSample(point: point, time: Double(time) / 1000, force: force,
                                          altitude: altitude, azimuth: azimuth, roll: roll))
            let pose = nib.angle + atan2(transform.b, transform.a)
            return Sample(position: point, time: Double(time) / 1000, size: CGSize(width: 2*nib.rx, height: 2*nib.ry),
                          force: force, altitude: altitude, azimuth: (pose + 4 * .pi).truncatingRemainder(dividingBy: 2 * .pi))
        }

        private mutating func mask(_ item: Object, transform: CGAffineTransform) throws -> CGPath {
            let size = try WebBoard.value(item["size"], 0.05...1024)
            let raw = try points(item)
            let width = size * hypot(transform.a, transform.b)
            let path = CGMutablePath()
            for (index, value) in raw.enumerated() {
                let point = try sample(value, width: size, marker: false, transform: transform).position
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            let bounds = path.boundingBoxOfPath
            if bounds.width == 0 && bounds.height == 0 || raw.count == 1 {
                let point = path.currentPoint
                return CGPath(ellipseIn: CGRect(x: point.x - width / 2, y: point.y - width / 2,
                                                width: width, height: width), transform: nil)
            }
            return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }

        private func vertices(_ shape: Object) throws -> [CGPoint] {
            let x = try WebBoard.value(shape["x"]), y = try WebBoard.value(shape["y"])
            let a = try WebBoard.value(shape["angle"])
            let rx = try WebBoard.value(shape["rx"], 0...1e8), ry = try WebBoard.value(shape["ry"], 0...1e8)
            func vertex(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                CGPoint(x: x + u * cos(a) - v * sin(a), y: y + u * sin(a) + v * cos(a))
            }
            switch shape["kind"] as? String {
            case "circle" where rx == ry:
                let n = min(1024, max(32, Int(ceil(4 * sqrt(rx)))))
                return (0...n).map { i in
                    let t = 2 * CGFloat.pi * CGFloat(i) / CGFloat(n)
                    return vertex(rx * cos(t), rx * sin(t))
                }
            case "line" where ry == 0: return [vertex(-rx, 0), vertex(rx, 0)]
            case "rectangle", "square":
                if shape["kind"] as? String == "square", rx != ry { throw WebBoardError.invalid }
                let corners = [vertex(-rx, -ry), vertex(rx, -ry), vertex(rx, ry), vertex(-rx, ry), vertex(-rx, -ry)]
                // Repeat each vertex to interpolate the corner of the cubic spline.
                return corners.flatMap { [$0, $0, $0] }
            default: throw WebBoardError.invalid
            }
        }

        private static func before(_ lhs: Mark, _ rhs: Mark) -> Bool {
            let order = lhs.order.compare(rhs.order, locale: Locale(identifier: "en_US"))
            if order != .orderedSame { return order == .orderedAscending }
            if lhs.lifted != rhs.lifted { return !lhs.lifted }
            return lhs.id < rhs.id
        }

        mutating func finish(_ scene: inout Board) throws {
            scene.inkGroups = groups
            let positions = Dictionary(uniqueKeysWithValues: scene.blocks.enumerated().map { ($0.element.id, $0.offset) })
            var pdfs = [String: PDFDocument]()
            for (layer, marks) in layers {
                var strokes = [PKStroke]()
                var later = [CGPath]()
                for mark in marks.sorted(by: Self.before).reversed() {
                    guard var stroke = mark.stroke else {
                        later.append(contentsOf: mark.masks)
                        continue
                    }
                    budget -= later.count + mark.masks.count
                    guard budget >= 0 else { throw WebBoardError.large }
                    let bounds = stroke.renderBounds.insetBy(dx: -2, dy: -2)
                    var visible: CGPath?
                    for masks in [later, mark.masks] {
                        for path in masks where bounds.intersects(path.boundingBoxOfPath) {
                            let previous = visible ?? CGPath(rect: bounds, transform: nil)
                            visible = previous.subtracting(path)
                        }
                    }
                    if let visible {
                        if visible.isEmpty { continue }
                        stroke.mask = UIBezierPath(cgPath: visible)
                    }
                    strokes.append(stroke)
                }
                var drawing = PKDrawing(strokes: Array(strokes.reversed()))
                if layer == .desk { scene.drawing = drawing; continue }
                guard let index = positions[layer.id], scene.blocks[index].kind == .pdf else { throw WebBoardError.page }
                let pdf = try pdfs[layer.id] ?? Documents.document(scene.blocks[index].data)
                pdfs[layer.id] = pdf
                guard layer.page < pdf.pageCount, let page = pdf.page(at: layer.page) else { throw WebBoardError.invalid }
                let ratio = Documents.pageSize(page).width / 640
                drawing.transform(using: CGAffineTransform(scaleX: ratio, y: ratio))
                if scene.blocks[index].pageInk == nil { scene.blocks[index].pageInk = [:] }
                scene.blocks[index].pageInk?[layer.page] = drawing.dataRepresentation()
            }
        }
    }
}
