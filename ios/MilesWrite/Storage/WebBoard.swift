import CryptoKit
import PDFKit
import PencilKit
import UIKit

enum WebBoardError: String, LocalizedError {
    case invalid = "画板格式无效或数据不完整，原文件未更改。"
    case large = "内容超过跨端格式限制，请使用原生备份。"
    case erase = "部分擦除的笔迹无法完整转换，请导出 .mwpk 原生备份。"
    case page = "文档包含独立的页面笔迹。请使用原生备份或导出带批注的 PDF。"
    case recording = "含录音的画板仅保存在本机，请使用 .mwpk 原生备份。跨端同步已暂停。"
    case unsupported = "画板包含暂不支持的对象，原文件未更改。"
    var errorDescription: String? { rawValue }
}

/// The browser's portable interchange schema. Use .mwpk for a lossless PencilKit backup.
enum WebBoard {
    private typealias Object = [String: Any]
    private static let limit = 256 * 1024 * 1024
    private static let signature = Data("MilesWrite/5\n".utf8)

    // Same batch boundaries as src/storage/board-file.ts. Only one unencoded batch is retained,
    // even when the document contains thousands of PencilKit paths and attachments.
    private struct ArchiveWriter {
        private var chunks = [Data]()
        private var batch = [Object]()
        private var weight = 0, points = 0, count = 0, size = 0
        private let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]

        mutating func append(_ item: Object, weight n: Int) throws {
            guard n <= 1_500_000, count < 500_000 else { throw WebBoardError.large }
            let document = item["tool"] as? String == "document"
            if document || weight + n > 32_000 || batch.count >= 1024 { try flush() }
            batch.append(item)
            weight += n
            points += n
            count += 1
            if document { try flush() }
        }

        private mutating func flush() throws {
            guard !batch.isEmpty else { return }
            let data = try autoreleasepool { try JSONSerialization.data(withJSONObject: batch, options: options) }
            size += data.count
            guard data.count <= limit, size <= 2_147_483_648, chunks.count < 100_000 else { throw WebBoardError.large }
            chunks.append(data)
            batch.removeAll(keepingCapacity: true)
            weight = 0
        }

        // A one-batch snapshot has no independent subtrees to reuse. Keep
        // its bytes identical to the regular portable export when possible.
        mutating func finish(view: Object, forceVersion5: Bool, preferSegments: Bool) throws -> Data {
            try flush()
            if !forceVersion5 && (!preferSegments || chunks.count <= 1)
                && size + 4096 <= limit && count <= 100_000 && points <= 1_500_000 {
                var result = Data(#"{"format":"miles-write","version":4,"strokes":["#.utf8)
                result.reserveCapacity(size + 4096)
                for (index, chunk) in chunks.enumerated() {
                    if index > 0 { result.append(44) }
                    result.append(chunk.dropFirst().dropLast())
                }
                result.append(contentsOf: #"],"view":"#.utf8)
                result.append(try JSONSerialization.data(withJSONObject: view, options: options))
                result.append(125)
                guard result.count <= limit else { throw WebBoardError.large }
                return result
            }
            let metadata: Object = ["view": view, "sizes": chunks.map(\.count)]
            let header = try JSONSerialization.data(withJSONObject: metadata, options: options)
            let total = signature.count + 8 + header.count + size
            guard header.count <= 1_048_576, total <= 2_147_483_648 else { throw WebBoardError.large }
            var result = Data(capacity: total)
            result.append(signature)
            result.append(contentsOf: String(format: "%08d", header.count).utf8)
            result.append(header)
            for chunk in chunks { result.append(chunk) }
            return result
        }
    }

    static func value(_ any: Any?, _ range: ClosedRange<Double> = -1e8...1e8) throws -> CGFloat {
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

    static let legacyRecoveryLimit = limit

    static func readLegacyBackup(_ data: Data) throws -> Board {
        guard data.count <= legacyRecoveryLimit else { throw WebBoardError.large }
        return try read(data, viewport: .zero)
    }

    static func read(_ data: Data, viewport: CGSize) throws -> Board {
        guard data.count <= 2 * 1024 * 1024 * 1024 else { throw WebBoardError.large }
        var view: Object?
        var scene = Board()
        var seen = Set<String>()
        var ink = WebInk()
        func consume(_ items: [Object]) throws {
            guard items.count <= 100_000 else { throw WebBoardError.large }
            ink.beginChunk()
            for item in items {
                guard seen.count < 500000, let id = item["id"] as? String,
                      id.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil,
                      seen.insert(id).inserted, let tool = item["tool"] as? String else { throw WebBoardError.invalid }
                if tool == "notePages" {
                    guard scene.pages == nil, id == "gn-pages", let value = item["layout"] as? Object else {
                        throw WebBoardError.invalid
                    }
                    let bytes = try JSONSerialization.data(withJSONObject: value)
                    guard bytes.count <= 2_000_000 else { throw WebBoardError.large }
                    let pages = try JSONDecoder().decode(NotePages.self, from: bytes)
                    guard pages.valid else { throw WebBoardError.invalid }
                    scene.pages = pages
                    scene.paper = Paper(pattern: .blank, tone: Paper.Tone(rawValue: item["tone"] as? String ?? "") ?? .white)
                } else if tool == "text" || tool == "document" {
                    let block = try readBlock(item, id: id, text: tool == "text")
                    if tool == "text" { try ink.charge(block.text.utf16.count) }
                    guard block.valid, scene.blocks.count < 10000 else { throw WebBoardError.invalid }
                    scene.blocks.append(block)
                } else {
                    try ink.add(item, id: id, tool: tool)
                }
            }
        }

        if data.starts(with: signature) {
            let start = signature.count + 8
            guard data.count >= start, data[signature.count..<start].allSatisfy({ (48...57).contains($0) }),
                  let length = Int(String(decoding: data[signature.count..<start], as: UTF8.self)),
                  (1...1048576).contains(length), start + length <= data.count,
                  let header = try JSONSerialization.jsonObject(with: data[start..<(start+length)]) as? Object,
                  let sizes = header["sizes"] as? [NSNumber], sizes.count <= 100000 else { throw WebBoardError.invalid }
            view = header["view"] as? Object
            var offset = start + length
            for number in sizes {
                let size = number.intValue
                guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == Double(size),
                      (3...limit).contains(size), size <= data.count - offset else { throw WebBoardError.invalid }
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
        try ink.finish(&scene)
        if let camera = view?["camera"] as? Object {
            scene.zoom = try value(camera["zoom"], 0.125...8)
            scene.center = try CGPoint(x: value(camera["x"]) + viewport.width / (2 * scene.zoom),
                                       y: value(camera["y"]) + viewport.height / (2 * scene.zoom))
        } else if scene.pages != nil {
            scene.center = .zero
        } else if let rect = scene.blocks.first?.frame ?? scene.drawing.strokes.first?.renderBounds {
            scene.center = CGPoint(x: rect.midX, y: rect.midY)
        }
        if let sizes = view?["sizes"] as? Object, let colors = view?["colors"] as? Object {
            scene.tools.pen = try value(sizes["pencil"], 0.6...18)
            scene.tools.marker = try value(sizes["marker"], 3...48)
            scene.tools.eraser = try value(sizes["eraser"], 4...80)
            let pencil = colors["pencil"] as? String ?? "#000000"
            scene.tools.penColor = pencil == "#282828" && view?["customGray"] as? Bool != true ? "#000000" : pencil
            scene.tools.markerColor = colors["marker"] as? String ?? "#F4CB37"
            scene.tools.textSize = try value(sizes["text"] ?? 20, 10...72)
            if let id = view?["selectedPdf"] as? String, !id.isEmpty { scene.tools.selectedPDF = id }
            scene.tools.textColor = colors["text"] as? String ?? "#282828"
            if let current = view?["tool"] as? String {
                scene.tools.lastTool = current
            }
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
            var block = BoardBlock(id: id, kind: .text, title: "文字", frame: CGRect(origin: pos, size: CGSize(width: width, height: max(64, h + size))),
                              rotation: rotation, text: string, color: obj["color"] as? String ?? "#151716", size: size)
            if let raw = obj["milesMemo"] {
                guard let data = raw as? String, data.utf8.count <= 131072, let bytes = Data(base64Encoded:data),
                      let tag = try? JSONDecoder().decode(LiveMemoTag.self,from:bytes), tag.valid,
                      obj["milesExercise"] == nil else { throw WebBoardError.invalid }
                block.liveMemo = tag
                block.frame.size.height = try value(obj["milesMemoHeight"] ?? 56, 0.01...32768)
            }
            if let raw = obj["milesExercise"] {
                guard let code = raw as? String, code.utf8.count <= 21_336,
                      let bytes = Data(base64Encoded: code), bytes.count < 16_000,
                      let value = String(data: bytes, encoding: .utf8) else { throw WebBoardError.invalid }
                block.exerciseCode = value
                block.frame.size.height = max(360, block.frame.height)
            }
            return block
        }
        guard let raw = obj["kind"] as? String, let kind = BlockKind(rawValue: raw),
              let pages = obj["pages"] as? [Object], let first = pages.first, pages.count <= 1000,
              let title = obj["name"] as? String, title.utf16.count <= 255 else { throw WebBoardError.invalid }
        var item = BoardBlock(id: id, kind: kind, title: title, rotation: rotation)
        item.frame = try CGRect(origin: pos, size: CGSize(width: value(first["width"], 0.01...32768),
                                                         height: value(first["height"], 0.01...32768)))
        if let original = obj["original"] { item.data = try bytes(original) }
        guard !title.isEmpty else { throw WebBoardError.invalid }
        if kind != .pdf {
            guard pages.count <= 120 else { throw WebBoardError.large }
            var length = 0
            let previews = try pages.map { page -> DocumentPreviewPage in
                guard let url = page["image"] as? String,
                      url.hasPrefix("data:image/png;base64,") || url.hasPrefix("data:image/jpeg;base64,")
                else { throw WebBoardError.invalid }
                length += url.utf8.count
                guard length <= 72 * 1024 * 1024 else { throw WebBoardError.large }
                let image = try bytes(url)
                guard Documents.thumbnail(image, maxPixel: 16) != nil else { throw WebBoardError.invalid }
                return try DocumentPreviewPage(width: value(page["width"], 0.01...32768),
                                               height: value(page["height"], 0.01...32768),
                                               image: image, png: url.hasPrefix("data:image/png;"))
            }
            if [.word, .presentation, .text].contains(kind) { item.webPages = previews }
            else { item.thumbnail = previews.first?.image }
        }
        switch kind {
        case .pdf:
            let document = try Documents.document(item.data)
            guard document.pageCount == pages.count else { throw WebBoardError.invalid }
            item.pdfSizes = try pages.map { page in
                guard let matrix = page["pdfMatrix"] as? [Any], matrix.count == 6 else { throw WebBoardError.invalid }
                for v in matrix { _ = try value(v, -1e10...1e10) }
                return try CGSize(width: value(page["width"], 0.01...32768), height: value(page["height"], 0.01...32768))
            }
            item.mode = obj["pdfMode"] as? String ?? "single"
            guard ["single", "double", "flip"].contains(item.mode) else { throw WebBoardError.invalid }
            if item.rotation != 0 { item.mode = "flip" }
            item.updatePDFFrame()
        case .epub:
            guard pages.count == 1, let data = item.data else { throw WebBoardError.invalid }
            let book = try DocumentPackage(data).book()
            item.text = book.pages.joined(separator: "\u{c}")
            for note in obj["notes"] as? [Object] ?? [] {
                guard let i = note["page"] as? Int, i >= 0, i < 100000, item.notes[i] == nil,
                      let s = note["text"] as? String, s.utf16.count <= 4000 else { throw WebBoardError.invalid }
                item.notes[i] = s
            }
        case .sheet:
            guard let rows = obj["rows"] as? [[Any]], (1...60).contains(rows.count) else { throw WebBoardError.invalid }
            var numbers = [Int: Double]()
            item.rows = try rows.enumerated().map { rowIndex, row in
                guard (1...12).contains(row.count) else { throw WebBoardError.invalid }
                return try row.enumerated().map { column, cell in
                    if let number = cell as? NSNumber {
                        guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { throw WebBoardError.invalid }
                        numbers[rowIndex * 12 + column] = number.doubleValue
                        return number.stringValue
                    }
                    guard let string = cell as? String, string.utf16.count <= 240,
                          !string.utf16.contains(where: { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 })
                    else { throw WebBoardError.invalid }
                    return string
                }
            }
            item.numberCells = numbers.isEmpty ? nil : numbers
        case .image:
            if let payload = obj["milesPaper"] {
                guard let encoded = payload as? String, encoded.utf8.count <= 22_369_624,
                      let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= 16 * 1024 * 1024
                else { throw WebBoardError.invalid }
                item.milesPaper = bytes
            }
            if let payload = obj["milesGraph"] {
                guard let encoded = payload as? String, encoded.utf8.count <= 1_398_104,
                      let raw = Data(base64Encoded: encoded),
                      let archive = try? GraphArchive(raw: raw) else { throw WebBoardError.invalid }
                item.mathArchive = archive
            }
            if let payload = obj["milesDiagram"] {
                guard let encoded = payload as? String, encoded.utf8.count <= 1_500_000,
                      let bytes = Data(base64Encoded: encoded),
                      let diagram = try? JSONDecoder().decode(TutorDiagram.self, from: bytes),
                      diagram.valid else { throw WebBoardError.invalid }
                item.diagram = diagram
            }
            item.data = item.data ?? item.thumbnail
            guard let data = item.data, Documents.thumbnail(data, maxPixel: 16) != nil else { throw WebBoardError.invalid }
        case .text:
            // Rasterised web documents differ from editable "text" tool objects.
            item.kind = .word
            item.webTextDocument = true
        case .recording: throw WebBoardError.recording
        case .video:
            guard item.data != nil, pages.count == 1, let type = obj["videoType"] as? String,
                  ["video/mp4", "video/webm", "video/ogg", "video/quicktime"].contains(type)
            else { throw WebBoardError.invalid }
            item.videoType = type
        case .word, .presentation: break
        }
        return item
    }

    static func partitionPDFInk(_ scene: Board) throws -> Board {
        var copy = scene
        for i in copy.blocks.indices.reversed() where copy.blocks[i].kind == .pdf {
            let above = Documents.blocksAbove(copy.blocks[i].id, in: copy.blocks)
            try Documents.collectPageInk(&copy.blocks[i], drawing: &copy.drawing, above: above)
        }
        return copy
    }

    @MainActor
    static func export(_ scene: Board, visible: CGRect, forceVersion5: Bool = false,
                       preferSegments: Bool = false) throws -> Data {
        try encode(scene, visible: visible, forceVersion5: forceVersion5, preferSegments: preferSegments) { item in
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            format.scale = min(1, 1500 / max(item.frame.width, item.frame.height))
            return UIGraphicsImageRenderer(size: item.frame.size, format: format).image { output in
                let context = output.cgContext
                context.translateBy(x: -item.frame.minX, y: -item.frame.minY)
                context.setFillColor(UIColor.white.cgColor)
                context.fill(item.frame)
                ClassroomExport.drawTable(item, in: context)
            }
        }
    }

    // Background checkpoints provide their own sheet policy.
    static func encode(_ scene: Board, visible: CGRect, forceVersion5: Bool = false, preferSegments: Bool = false,
                       sheetPreview: (BoardBlock) throws -> UIImage?) throws -> Data {
        guard !scene.blocks.contains(where: { $0.kind == .recording }) else { throw WebBoardError.recording }
        var writer = ArchiveWriter()
        var identifiers = Set(scene.blocks.map(\.id))
        guard scene.blocks.count == identifiers.count else { throw WebBoardError.invalid }
        // Drive merges records, not view settings. Give the page order a stable
        // record of its own, including when there are no strokes or documents.
        if let pages = scene.pages {
            guard pages.valid, identifiers.insert("gn-pages").inserted else { throw WebBoardError.invalid }
            let layout = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pages))
            try writer.append(["id": "gn-pages", "tool": "notePages", "layout": layout, "tone": scene.paper.tone.rawValue], weight: 0)
        }
        let snapshot = try partitionPDFInk(scene)
        let blocks = snapshot.blocks
        let drawing = snapshot.drawing
        for block in blocks {
            // Web v5 cannot restore embedded page ink, formulae or reader bookmarks.
            guard !block.needsNativeArchive else { throw WebBoardError.page }
            guard block.valid else { throw WebBoardError.invalid }
            try autoreleasepool {
                try writer.append(encodeBlock(block, sheetPreview: sheetPreview), weight: block.kind == .text ? block.text.utf16.count : 0)
            }
        }
        func appendInk(_ drawing: PKDrawing, book: Object? = nil) throws {
            // Lexical paint order on both clients. A timestamp normally stays
            // stable across deletions. Clamp ties and reordered/pasted paths.
            var lastOrder: UInt64 = 0
            for (index, stroke) in drawing.strokes.enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                let marker = stroke.ink.inkType == .marker
                guard !stroke.path.isEmpty else { throw WebBoardError.invalid }
                let last = CGFloat(stroke.path.count - 1)
                let ranges = stroke.visibleCenterline
                // A visible rim can survive without any part of its centerline.
                if ranges.isEmpty, !stroke.renderBounds.isEmpty { throw WebBoardError.erase }
                for range in ranges {
                    guard range.lowerBound.isFinite, range.upperBound.isFinite,
                          range.lowerBound <= last, range.upperBound >= 0 else { throw WebBoardError.erase }
                    let lower = max(CGFloat.zero, range.lowerBound)
                    let upper = min(last, range.upperBound)
                    // PencilKit can leave multiple disjoint visible fractions in one
                    // spline interval. Never round across a gap or join the pieces.
                    var samples = [PKStrokePoint]()
                    if stroke.mask == nil || stroke.path.count == 1 {
                        samples = Array(stroke.path)
                    } else {
                        samples.append(stroke.path.interpolatedPoint(at: lower))
                        var t = floor(lower) + 1
                        while t < upper {
                            samples.append(stroke.path.interpolatedPoint(at: t))
                            t += 1
                        }
                        if upper > lower { samples.append(stroke.path.interpolatedPoint(at: upper)) }
                    }
                    guard samples.count <= 1_500_000 else { throw WebBoardError.large }
                    let rotation = atan2(stroke.transform.b, stroke.transform.a)
                    let points: [Object] = samples.map { p in
                        let point = p.location.applying(stroke.transform)
                        let angle = p.azimuth + rotation - (marker ? samples[0].azimuth : 0)
                        let pose = (angle + 4 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
                        return ["x": point.x, "y": point.y, "p": min(1, max(0, p.force)),
                                "t": p.timeOffset * 1000, "az": marker ? 0 : pose, "alt": p.altitude,
                                "roll": marker ? pose : 0]
                    }
                    let seed = try JSONSerialization.data(withJSONObject: points, options: [.sortedKeys])
                    let digest = SHA256.hash(data: seed).prefix(16).map { String(format: "%02x", $0) }.joined()
                    let ms = stroke.path.creationDate.timeIntervalSince1970 * 1000
                    guard ms.isFinite else { throw WebBoardError.invalid }
                    lastOrder = max(lastOrder + 1, UInt64(max(0, min(ms.rounded(), 1e15))) * 1000)
                    let prefix = String(format: "mw%019llu-", lastOrder)
                    var id = prefix + digest, suffix = 0
                    while !identifiers.insert(id).inserted { suffix += 1; id = prefix + digest + "-\(suffix)" }
                    let unit = InkModel(zoom: 1, size: 1, angle: 0, instrument: marker ? .marker : .pen)
                    let first = samples[0]
                    let tip = unit.nib(InkSample(point: first.location, time: 0, force: first.force,
                                                 altitude: first.altitude, azimuth: first.azimuth, roll: 0))
                    let width = min(1024, max(0.05, first.size.width * hypot(stroke.transform.a, stroke.transform.b) / (2 * tip.rx)))
                    var item: Object = ["id": id, "tool": marker ? "marker" : "pencil", "points": points,
                                        "angle": 0, "size": width, "color": stroke.ink.color.inkHex]
                    if marker { item["angle"] = first.azimuth }
                    else if stroke.ink.color.inkHex.lowercased() == "#282828" { item["customGray"] = true }
                    if let group = scene.inkGroups[stroke.groupKey] {
                        guard group.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil else { throw WebBoardError.invalid }
                        item["group"] = group
                    }
                    if let book { item["book"] = book }
                    try writer.append(item, weight: points.count)
                }
            }
        }
        try appendInk(drawing)
        for block in blocks {
            guard let pages = block.pageInk, !pages.isEmpty else { continue }
            guard block.kind == .pdf else { throw WebBoardError.page }
            let pdf = try Documents.document(block.data)
            for index in pages.keys.sorted() {
                guard index >= 0, index < pdf.pageCount, let page = pdf.page(at: index),
                      let data = pages[index] else { throw WebBoardError.invalid }
                let width = Documents.pageSize(page).width
                guard width >= 0.01, width <= 32768 else { throw WebBoardError.invalid }
                try appendInk(PKDrawing(data: data), book: [
                    "id": block.id, "page": index + 1, "x": 0, "y": 0, "rotation": 0, "scale": width / 640
                ])
            }
        }
        let tools = scene.tools
        guard tools.valid else { throw WebBoardError.invalid }
        var view: Object = ["camera": ["x": visible.minX, "y": visible.minY, "zoom": scene.zoom],
            "tool": tools.lastTool ?? "pencil", "angle": tools.angle, "selectedPdf": tools.selectedPDF ?? "",
            "colors": ["pencil": tools.penColor, "marker": tools.markerColor, "text": tools.textColor ?? "#282828"],
            "sizes": ["pencil": tools.pen, "marker": tools.marker, "eraser": tools.eraser, "text": tools.textSize ?? 20]]
        if tools.penColor == "#282828" { view["customGray"] = true }
        return try writer.finish(view: view, forceVersion5: forceVersion5, preferSegments: preferSegments)
    }

    private static func encodeBlock(_ item: BoardBlock, sheetPreview: (BoardBlock) throws -> UIImage?) throws -> Object {
        var obj: Object = ["id": item.id, "tool": "document", "x": item.frame.minX, "y": item.frame.minY]
        if item.rotation != 0 { obj["rotation"] = atan2(sin(item.rotation), cos(item.rotation)) }
        if item.kind == .text {
            guard item.text.utf16.count <= 16000 else { throw WebBoardError.large }
            obj["tool"] = "text"
            obj["text"] = item.text
            if let memo = item.liveMemo {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(memo).base64EncodedString()
                guard memo.valid, data.utf8.count <= 131072 else { throw WebBoardError.large }
                obj["milesMemo"] = data
                obj["milesMemoHeight"] = item.frame.height
            }
            if let exercise = item.exerciseCode {
                obj["milesExercise"] = Data(exercise.utf8).base64EncodedString()
            }
            obj["color"] = item.color
            obj["width"] = min(4096, max(32, item.frame.width))
            obj["size"] = min(96, max(8, item.size))
            return obj
        }
        obj["kind"] = item.webTextDocument == true ? "text" : item.kind.rawValue
        var name = String(item.title.prefix(255))
        while name.utf16.count > 255 { name.removeLast() }
        obj["name"] = name.isEmpty ? "Goodnotebility" : name
        // Native peers restore editable paths. Older clients still receive
        // the ordinary image fields and need no new document kind.
        if let raw = item.milesPaper { obj["milesPaper"] = raw.base64EncodedString() }
        if let archive = item.mathArchive { obj["milesGraph"] = archive.raw.base64EncodedString() }
        if let diagram = item.diagram {
            let encoded = try JSONEncoder().encode(diagram).base64EncodedString()
            guard encoded.utf8.count <= 1_500_000 else { throw WebBoardError.large }
            obj["milesDiagram"] = encoded
        }
        if let data = item.data, item.kind != .sheet {
            let mime = item.kind == .pdf ? "application/pdf" : "application/octet-stream"
            obj["original"] = "data:" + mime + ";base64," + data.base64EncodedString()
        }
        if item.kind == .pdf {
            let document = try Documents.document(item.data)
            let mode = item.rotation == 0 ? item.mode : "flip"
            obj["pdfMode"] = mode
            // Keep the user's display scale separate from the PDF's unit-square
            // transform, which maps overlays back to the original PDF points.
            guard let first = document.page(at: 0) else { throw WebBoardError.invalid }
            var dimensions = Documents.pageSize(first)
            var available = item.frame.size
            if mode != "single", let second = document.page(at: 1) {
                let size = Documents.pageSize(second)
                dimensions.width += size.width
                dimensions.height = max(dimensions.height, size.height)
                available.width -= mode == "flip" ? 2 : 12
            }
            let scale = item.pdfSizes == nil ? min(available.width / dimensions.width, available.height / dimensions.height) : 1
            guard item.pdfSizes == nil || item.pdfSizes?.count == document.pageCount else { throw WebBoardError.invalid }
            guard scale.isFinite, scale > 0 else { throw WebBoardError.invalid }
            var pages = [Object]()
            for i in 0..<document.pageCount {
                guard let page = document.page(at: i) else { throw WebBoardError.invalid }
                let bounds = page.bounds(for: .cropBox)
                let transform = page.transform(for: .cropBox)
                let rect = bounds.applying(transform)
                let inverse = transform.inverted()
                let matrix = CGAffineTransform(scaleX: rect.width, y: rect.height).concatenating(inverse)
                let width = item.pdfSizes?[i].width ?? rect.width * scale
                let height = item.pdfSizes?[i].height ?? rect.height * scale
                guard (0.01...32768).contains(width), (0.01...32768).contains(height) else { throw WebBoardError.large }
                pages.append(["width": width, "height": height,
                              "pdfMatrix": [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty]])
            }
            obj["pages"] = pages
        } else {
            if let previews = item.webPages, let first = previews.first {
                var length = 0
                obj["pages"] = try previews.map { page -> Object in
                    let width = page.width * item.frame.width / first.width
                    let height = page.height * item.frame.height / first.height
                    let url = (page.png ? "data:image/png;base64," : "data:image/jpeg;base64,") + page.image.base64EncodedString()
                    length += url.utf8.count
                    guard length <= 72 * 1024 * 1024, (0.01...32768).contains(width), (0.01...32768).contains(height)
                    else { throw WebBoardError.large }
                    return ["image": url, "width": width, "height": height]
                }
                return obj
            }
            if (item.kind == .word || item.kind == .presentation), Documents.pageCount(item) > 1 {
                let count = Documents.pageCount(item)
                guard count <= 120 else { throw WebBoardError.large }
                var length = 0
                obj["pages"] = try (0..<count).map { index -> Object in
                    try autoreleasepool {
                        var current = item
                        current.page = index
                        guard let image = Documents.preview(current, maxSize: CGSize(width: 1024, height: 1400)),
                              let jpeg = image.jpegData(compressionQuality: 0.86) else { throw WebBoardError.unsupported }
                        let url = "data:image/jpeg;base64," + jpeg.base64EncodedString()
                        length += url.utf8.count
                        guard length <= 72 * 1024 * 1024 else { throw WebBoardError.large }
                        return ["width": item.frame.width, "height": item.frame.height, "image": url]
                    }
                }
                return obj
            }
            if item.kind == .sheet {
                obj["rows"] = item.rows.enumerated().map { index, row in
                    row.enumerated().map { column, cell -> Any in
                        if let value = item.numberCells?[index * 12 + column], Double(cell) == value { return value }
                        return cell
                    }
                }
            }
            if item.kind == .video {
                obj["videoType"] = item.videoType ?? (item.title.lowercased().hasSuffix(".mov") ? "video/quicktime" : "video/mp4")
            }
            if item.kind == .epub {
                obj["notes"] = item.notes.keys.sorted().map { ["page": $0, "text": item.notes[$0] ?? ""] as Object }
            }
            let preview = item.kind == .sheet ? try sheetPreview(item)
                : Documents.preview(item, maxSize: CGSize(width: 1024, height: 1400))
            guard let image = preview?.jpegData(compressionQuality: 0.9) else { throw WebBoardError.unsupported }
            obj["pages"] = [["width": item.frame.width, "height": item.frame.height,
                              "image": "data:image/jpeg;base64," + image.base64EncodedString()] as Object]
        }
        return obj
    }
}
