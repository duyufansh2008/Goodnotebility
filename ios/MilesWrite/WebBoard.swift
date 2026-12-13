import CryptoKit
import PDFKit
import PencilKit
import SwiftUI

enum WebBoardError: String, LocalizedError {
    case invalid = "画板格式无效或数据不完整，原文件未更改。"
    case large = "内容超过跨端格式限制，请使用原生备份。"
    case erase = "画板包含网页局部擦除数据。为避免恢复被擦掉的内容，本版无法导入这类笔划。"
    case page = "文档包含独立的页面笔迹。请使用原生备份或导出带批注的 PDF。"
    case unsupported = "画板包含暂不支持的对象，原文件未更改。"
    var errorDescription: String? { rawValue }
}

/// The browser's portable interchange schema. Use .mwpk for a lossless PencilKit backup.
enum WebBoard {
    private typealias Object = [String: Any]
    private static let limit = 256 * 1024 * 1024
    private static let signature = Data("MilesWrite/5\n".utf8)

    private static func value(_ any: Any?, _ range: ClosedRange<Double> = -1e8...1e8) throws -> CGFloat {
        guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            range.contains(n.doubleValue) else { throw WebBoardError.invalid }
        return CGFloat(n.doubleValue)
    }
    private static func bytes(_ any: Any?) throws -> Data {
        guard let url = any as? String, url.hasPrefix("data:"), let sep = url.range(of: ";base64,"),
              sep.lowerBound.utf16Offset(in: url) <= 80,
              let data = Data(base64Encoded: String(url[sep.upperBound...])), data.count <= Documents.maxBytes
        else { throw WebBoardError.invalid }
        return data
    }

    static func read(_ data: Data, viewport: CGSize) throws -> Board {
        guard data.count <= 2 * 1024 * 1024 * 1024 else { throw WebBoardError.large }
        var view: Object?
        var scene = Board()
        var seen = Set<String>()
        var strokes = [PKStroke]()
        var count = 0
        func consume(_ items: [Object]) throws {
            for item in items {
                guard seen.count < 500000, let id = item["id"] as? String,
                      id.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil,
                      seen.insert(id).inserted, let tool = item["tool"] as? String else { throw WebBoardError.invalid }
                if tool == "text" || tool == "document" {
                    let block = try readBlock(item, id: id, text: tool == "text")
                    guard block.valid, scene.blocks.count < 10000 else { throw WebBoardError.invalid }
                    scene.blocks.append(block)
                } else {
                    guard tool == "pencil" || tool == "marker", item["erasures"] == nil else { throw WebBoardError.erase }
                    guard let raw = item["points"] as? [Object], !raw.isEmpty else { throw WebBoardError.invalid }
                    count += raw.count
                    guard count <= 1_500_000 else { throw WebBoardError.large }
                    let width = try value(item["size"], 0.05...1024)
                    let color = UIColor(inkHex: item["color"] as? String ?? (tool == "marker" ? "#F4CB37" : "#151716"))
                    let ink = PKInk(tool == "marker" ? .marker : .pen, color: color)
                    let start = try value(raw.first?["t"], -1e15...1e15)
                    var time = Double.zero
                    var controls = [PKStrokePoint]()
                    for p in raw {
                        let point = try CGPoint(x: value(p["x"]), y: value(p["y"]))
                        let force = try value(p["p"], 0...1)
                        let w = tool == "marker" ? width : width * (0.65 + 0.65 * force)
                        let az = try value(p["az"], -6.29...6.29)
                        let alt = try value(p["alt"], 0...1.571)
                        let roll = try value(p["roll"] ?? 0, 0...6.29)
                        time = max(time, Double(try value(p["t"], -1e15...1e15) - start) / 1000)
                        controls.append(PKStrokePoint(location: point, timeOffset: time,
                            size: CGSize(width: w, height: w), opacity: 1, force: force,
                            azimuth: (az + roll + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi), altitude: alt))
                    }
                    strokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date())))
                }
            }
        }

        if data.starts(with: signature) {
            let start = signature.count + 8
            guard data.count >= start,
                  let length = Int(String(decoding: data[signature.count..<start], as: UTF8.self)),
                  (1...1048576).contains(length), start + length <= data.count,
                  let header = try JSONSerialization.jsonObject(with: data[start..<(start+length)]) as? Object,
                  let sizes = header["sizes"] as? [Int], sizes.count <= 100000 else { throw WebBoardError.invalid }
            view = header["view"] as? Object
            var offset = start + length
            for size in sizes {
                guard (1...limit).contains(size), size <= data.count - offset else { throw WebBoardError.large }
                try autoreleasepool {
                    guard let items = try JSONSerialization.jsonObject(with: data[offset..<(offset+size)]) as? [Object]
                    else { throw WebBoardError.invalid }
                    try consume(items)
                }
                offset += size
            }
            guard offset == data.count else { throw WebBoardError.invalid }
        } else {
            guard data.count <= limit else { throw WebBoardError.large }
            guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
                  root["format"] as? String == "miles-write", (1...4).contains(root["version"] as? Int ?? 0),
                  let items = root["strokes"] as? [Object], items.count <= 100000 else { throw WebBoardError.invalid }
            try consume(items)
            view = root["view"] as? Object
        }
        scene.drawing = PKDrawing(strokes: strokes)
        if let camera = view?["camera"] as? Object {
            scene.zoom = try value(camera["zoom"], 0.125...8)
            scene.center = try CGPoint(x: value(camera["x"]) + viewport.width / (2 * scene.zoom),
                                       y: value(camera["y"]) + viewport.height / (2 * scene.zoom))
        } else if let rect = scene.blocks.first?.frame ?? strokes.first?.renderBounds {
            scene.center = CGPoint(x: rect.midX, y: rect.midY)
        }
        if let sizes = view?["sizes"] as? Object, let colors = view?["colors"] as? Object {
            scene.tools.pen = try value(sizes["pencil"], 0.6...18)
            scene.tools.marker = try value(sizes["marker"], 3...48)
            scene.tools.eraser = try value(sizes["eraser"], 4...80)
            scene.tools.penColor = colors["pencil"] as? String ?? "#151716"
            scene.tools.markerColor = colors["marker"] as? String ?? "#F4CB37"
            scene.tools.angle = try value(view?["angle"] ?? 30, 0...180)
            guard scene.tools.valid else { throw WebBoardError.invalid }
        }
        return scene
    }

    private static func readBlock(_ obj: Object, id: String, text: Bool) throws -> BoardBlock {
        let pos = try CGPoint(x: value(obj["x"]), y: value(obj["y"]))
        let rotation = try value(obj["rotation"] ?? 0, -3.142...3.142)
        if text {
            guard let string = obj["text"] as? String, string.utf16.count <= 16000 else { throw WebBoardError.invalid }
            let width = try value(obj["width"], 32...4096)
            let size = try value(obj["size"], 8...96)
            let h = (string as NSString).boundingRect(with: CGSize(width: width, height: 32700),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: UIFont.systemFont(ofSize: size)], context: nil).height
            return BoardBlock(id: id, kind: .text, title: "文字", frame: CGRect(origin: pos, size: CGSize(width: width, height: max(64, h + size))),
                              rotation: rotation, text: string, color: obj["color"] as? String ?? "#151716", size: size)
        }
        guard let raw = obj["kind"] as? String, let kind = BlockKind(rawValue: raw),
              let pages = obj["pages"] as? [Object], let first = pages.first, pages.count <= 1000,
              let title = obj["name"] as? String, title.utf16.count <= 255 else { throw WebBoardError.invalid }
        var item = BoardBlock(id: id, kind: kind, title: title, rotation: rotation)
        item.frame = try CGRect(origin: pos, size: CGSize(width: value(first["width"], 0.01...32768),
                                                         height: value(first["height"], 0.01...32768)))
        if let original = obj["original"] { item.data = try bytes(original) }
        if let image = first["image"] { item.thumbnail = try bytes(image) }
        switch kind {
        case .pdf:
            _ = try Documents.document(item.data)
            item.mode = obj["pdfMode"] as? String ?? "single"
        case .epub:
            guard let data = item.data else { throw WebBoardError.invalid }
            let book = try DocumentPackage(data).book()
            item.text = book.pages.joined(separator: "\u{c}")
            for note in obj["notes"] as? [Object] ?? [] {
                guard let i = note["page"] as? Int, i >= 0, i < 100000,
                      let s = note["text"] as? String, s.utf16.count <= 4000 else { throw WebBoardError.invalid }
                item.notes[i] = s
            }
        case .sheet:
            guard let rows = obj["rows"] as? [[Any]], (1...60).contains(rows.count) else { throw WebBoardError.invalid }
            item.rows = try rows.map { row in
                guard (1...12).contains(row.count) else { throw WebBoardError.invalid }
                return try row.map { cell in
                    guard let s = (cell as? String) ?? (cell as? NSNumber)?.stringValue,
                          s.utf16.count <= 240 else { throw WebBoardError.invalid }
                    return s
                }
            }
        case .image: item.data = item.data ?? item.thumbnail
        case .text:
            if let data = item.data, let s = String(data: data, encoding: .utf8) { item.text = s }
            else { item.kind = .image; item.data = item.thumbnail }
        default: break
        }
        guard item.kind == .text || item.kind == .sheet || item.data != nil else { throw WebBoardError.unsupported }
        return item
    }

    @MainActor
    static func export(_ scene: Board, visible: CGRect) throws -> Data {
        var items = try scene.blocks.map(encodeBlock)
        var identifiers = Set(scene.blocks.map(\.id))
        var count = 0
        for stroke in scene.drawing.strokes {
            let marker = stroke.ink.inkType == .marker
            for range in stroke.maskedPathRanges {
                let lo = max(0, Int(ceil(range.lowerBound)))
                let hi = min(stroke.path.count - 1, Int(floor(range.upperBound)))
                guard hi >= lo else { continue }
                let points: [Object] = (lo...hi).map { i in
                    let p = stroke.path[i]
                    let position = p.location.applying(stroke.transform)
                    return ["x": position.x, "y": position.y, "p": min(1, max(0, p.force)),
                            "t": p.timeOffset * 1000, "az": p.azimuth, "alt": p.altitude, "roll": 0]
                }
                count += points.count
                guard count <= 1_500_000 else { throw WebBoardError.large }
                let seed = try JSONSerialization.data(withJSONObject: points, options: [.sortedKeys])
                let digest = SHA256.hash(data: seed).prefix(16).map { String(format: "%02x", $0) }.joined()
                var id = digest, suffix = 0
                while !identifiers.insert(id).inserted { suffix += 1; id = digest + "-\(suffix)" }
                let width = min(1024, max(0.05, stroke.path[lo].size.width * hypot(stroke.transform.a, stroke.transform.b)))
                items.append(["id": id, "tool": marker ? "marker" : "pencil", "points": points, "angle": 0,
                              "size": width, "color": stroke.ink.color.inkHex])
            }
        }
        let tools = scene.tools
        let view: Object = ["camera": ["x": visible.minX, "y": visible.minY, "zoom": scene.zoom],
            "tool": "pencil", "angle": tools.angle, "selectedPdf": "",
            "colors": ["pencil": tools.penColor, "marker": tools.markerColor, "text": "#151716"],
            "sizes": ["pencil": tools.pen, "marker": tools.marker, "eraser": tools.eraser, "text": 22]]
        guard items.count <= 100000 else { throw WebBoardError.large }
        let root: Object = ["format": "miles-write", "version": 4, "view": view, "strokes": items]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= limit else { throw WebBoardError.large }
        return data
    }

    @MainActor
    private static func encodeBlock(_ item: BoardBlock) throws -> Object {
        var obj: Object = ["id": item.id, "tool": "document", "x": item.frame.minX, "y": item.frame.minY]
        if item.rotation != 0 { obj["rotation"] = atan2(sin(item.rotation), cos(item.rotation)) }
        if item.kind == .text {
            guard item.text.utf16.count <= 16000 else { throw WebBoardError.large }
            obj["tool"] = "text"
            obj["text"] = item.text
            obj["color"] = item.color
            obj["width"] = min(4096, max(32, item.frame.width))
            obj["size"] = min(96, max(8, item.size))
            return obj
        }
        obj["kind"] = item.kind.rawValue
        obj["name"] = item.title.isEmpty ? "Miles Write" : String(item.title.prefix(125))
        if let data = item.data, item.kind != .sheet {
            let mime = item.kind == .pdf ? "application/pdf" : "application/octet-stream"
            obj["original"] = "data:" + mime + ";base64," + data.base64EncodedString()
        }
        if item.kind == .pdf {
            guard item.pageInk?.isEmpty != false else { throw WebBoardError.page }
            let document = try Documents.document(item.data)
            obj["pdfMode"] = item.rotation == 0 ? item.mode : "flip"
            var pages = [Object]()
            for i in 0..<document.pageCount {
                guard let page = document.page(at: i) else { throw WebBoardError.invalid }
                let bounds = page.bounds(for: .cropBox)
                let transform = page.transform(for: .cropBox)
                let rect = bounds.applying(transform)
                let inverse = transform.inverted()
                let matrix = CGAffineTransform(scaleX: rect.width, y: rect.height).concatenating(inverse)
                pages.append(["width": rect.width, "height": rect.height,
                              "pdfMatrix": [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty]])
            }
            obj["pages"] = pages
        } else {
            if item.kind == .sheet { obj["rows"] = item.rows }
            if item.kind == .video { obj["videoType"] = item.title.lowercased().hasSuffix(".mov") ? "video/quicktime" : "video/mp4" }
            if item.kind == .epub { obj["notes"] = item.notes.map { ["page": $0.key, "text": $0.value] as Object } }
            var preview = Documents.preview(item, maxSize: CGSize(width: 1024, height: 1400))
            if item.kind == .sheet {
                let renderer = ImageRenderer(content: BlockContent(block: item).frame(width: item.frame.width, height: item.frame.height))
                renderer.scale = min(1, 1500 / max(item.frame.width, item.frame.height))
                preview = renderer.uiImage
            }
            guard let image = preview?.jpegData(compressionQuality: 0.9) else { throw WebBoardError.unsupported }
            obj["pages"] = [["width": item.frame.width, "height": item.frame.height,
                              "image": "data:image/jpeg;base64," + image.base64EncodedString()] as Object]
        }
        return obj
    }
}
