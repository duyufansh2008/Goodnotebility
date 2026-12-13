import SwiftUI
import AVFoundation
import PDFKit

struct TutorEdit {
    let original: BoardBlock
    let result: BoardBlock
    let summary: String
}

extension Tutor {
    static func cell(_ value: Any?) throws -> String {
        if let value = value as? String, value.utf16.count <= 240,
           value.unicodeScalars.allSatisfy({ $0.value >= 32 || [9, 10, 13].contains($0.value) }) {
            return value
        }
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite {
            return value.stringValue
        }
        throw TutorError()
    }

    static func edit(_ original: BoardBlock, change: TutorJSON) throws -> TutorEdit {
        var result = original
        var summary = ""
        switch change["action"] as? String {
        case "rewrite":
            guard original.kind == .text, let text = change["text"] as? String,
                  text.utf16.count <= 16_000, !text.tutorTrim.isEmpty else { throw TutorError() }
            result.text = text
            summary = text
        case "rename":
            guard let name = change["name"] as? String, name.utf16.count <= 255, !name.tutorTrim.isEmpty,
                  !name.contains("/"), !name.contains("\\"), name.rangeOfCharacter(from: .controlCharacters) == nil else { throw TutorError() }
            result.title = name.tutorTrim
            summary = "\(original.title) → \(result.title)"
        case "cells":
            guard original.kind == .sheet, let edits = change["cells"] as? [TutorJSON],
                  (1...120).contains(edits.count) else { throw TutorError() }
            for value in edits {
                guard let r = value["row"] as? Int, let c = value["column"] as? Int,
                      (1...60).contains(r), (1...12).contains(c), result.rows.indices.contains(r - 1),
                      result.rows[r-1].indices.contains(c-1) else { throw TutorError() }
                let text = try cell(value["value"])
                summary += "\(UnicodeScalar(64 + c)!)\(r)  \(result.rows[r-1][c-1]) → \(text)\n"
                result.rows[r-1][c-1] = text
                let index = (r - 1) * 12 + c - 1
                result.formulaCells?[index] = nil
                if let number = value["value"] as? NSNumber {
                    if result.numberCells == nil { result.numberCells = [:] }
                    result.numberCells?[index] = number.doubleValue
                } else { result.numberCells?[index] = nil }
            }
            SheetFormula.recalculate(&result)
        case "transform":
            guard let scale = change["scale"] as? Double, (0.1...10).contains(scale),
                  let degrees = change["degrees"] as? Double, abs(degrees) <= 360 else { throw TutorError() }
            let w = original.frame.width * scale, h = original.frame.height * scale
            guard (16...4096).contains(w), (16...8192).contains(h) else { throw TutorError() }
            result.frame = CGRect(x: original.frame.midX - w / 2, y: original.frame.midY - h / 2, width: w, height: h)
            result.rotation = (original.rotation + degrees * Double.pi / 180).remainder(dividingBy: 2 * Double.pi)
            if result.kind == .text { result.size = min(96, max(8, result.size * scale)) }
            summary = "\(original.title) ×\(scale) · \(degrees)°"
        default: throw TutorError()
        }
        return TutorEdit(original: original, result: result, summary: summary)
    }

    static func textBlock(_ text: String) throws -> BoardBlock {
        guard !text.tutorTrim.isEmpty, text.utf16.count <= 16_000 else { throw TutorError("文字过长或为空，无法放入画板") }
        let bounds = (text as NSString).boundingRect(with: CGSize(width: 460, height: 8100),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: UIFont.systemFont(ofSize: 20)], context: nil)
        var block = BoardBlock(kind: .text, title: text.tutorTrim.tutorLimit(32))
        block.text = text
        block.size = 20
        block.frame.size = CGSize(width: 480, height: min(8192, max(88, bounds.height * 1.22 + 32)))
        return block
    }

    static func output(_ value: TutorJSON, previous: TutorTurn?) throws -> BoardBlock {
        guard let kind = value["kind"] as? String, value["place"] is Bool else { throw TutorError() }
        if kind == "previous" {
            guard let turn = previous, turn.isEdit != true else { throw TutorError("还没有上一条回答") }
            if var previous = turn.output { previous.id = UUID().uuidString; return previous }
            return try textBlock(turn.answer)
        }
        if kind == "text" { return try textBlock(value["text"] as? String ?? "") }
        guard let name = value["title"] as? String, name.utf16.count <= 64, !name.tutorTrim.isEmpty else { throw TutorError() }
        let title = name.replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: " ", options: .regularExpression)
        if kind == "sheet" {
            guard let rows = value["rows"] as? [[Any]], (1...60).contains(rows.count),
                  rows.allSatisfy({ (1...12).contains($0.count) }) else { throw TutorError() }
            var block = BoardBlock(kind: .sheet, title: title + ".xlsx")
            var numbers = [Int: Double]()
            block.rows = try rows.enumerated().map { r, row in
                try row.enumerated().map { c, entry in
                    let text = try cell(entry)
                    if let value = entry as? NSNumber { numbers[r * 12 + c] = value.doubleValue }
                    return text
                }
            }
            block.numberCells = numbers
            block.frame.size = CGSize(width: max(280, (rows.map(\.count).max() ?? 1) * 144), height: rows.count * 42 + 12)
            return block
        }
        guard kind == "diagram", let diagram = value["diagram"] as? TutorJSON,
              let lines = diagram["lines"] as? [TutorJSON], (1...100).contains(lines.count),
              let labels = diagram["labels"] as? [TutorJSON], labels.count <= 80 else { throw TutorError() }
        let paths = try lines.map { line -> (UIColor, UIBezierPath) in
            guard let color = (line["color"] as? String)?.tutorColor, let points = line["points"] as? [[Double]],
                  (2...160).contains(points.count) else { throw TutorError() }
            let path = UIBezierPath()
            path.lineWidth = 2
            for (i, p) in points.enumerated() {
                guard p.count == 2, (0...640).contains(p[0]), (0...400).contains(p[1]) else { throw TutorError() }
                let point = CGPoint(x: p[0], y: p[1])
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return (color, path)
        }
        let captions = try labels.map { item -> (CGPoint, String) in
            guard let x = item["x"] as? Double, let y = item["y"] as? Double, (0...640).contains(x), (0...400).contains(y),
                  let text = item["text"] as? String, text.utf16.count <= 100 else { throw TutorError() }
            return (CGPoint(x: x, y: y), text)
        }
        var block = BoardBlock(kind: .image, title: title + ".png")
        block.frame.size = CGSize(width: 640, height: 400)
        block.data = UIGraphicsImageRenderer(size: block.frame.size).pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
            for (color, path) in paths { color.setStroke(); path.stroke() }
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.black]
            for (point, text) in captions {
                let width = (text as NSString).size(withAttributes: attributes).width
                let origin = CGPoint(x: max(3, min(637 - width, point.x)), y: max(0, min(380, point.y - 10)))
                (text as NSString).draw(at: origin, withAttributes: attributes)
            }
        }
        return block
    }
}

// The model receives transient 1-based references, never local IDs, file URLs or raw documents.
struct TutorCatalog {
    let items: [BoardBlock]
    let total: Int
    private(set) var reads: [TutorJSON] = []
    private(set) var sources: [String] = []

    private(set) var references: [TutorReference] = []
    private let visible: CGRect?
    private let selectedID: String?

    init(_ values: [BoardBlock], question: String = "", visible: CGRect? = nil, selectedID: String? = nil) {
        self.visible = visible
        self.selectedID = selectedID
        total = values.count
        if total > 100 {
            let ranked = values.reversed().map { item -> (BoardBlock, Int) in
                let name = item.title.isEmpty ? item.text.tutorLimit(42) : (item.title as NSString).deletingPathExtension
                var rank = selectedID == item.id ? 8 : 0
                if !name.isEmpty && question.localizedStandardContains(name) { rank += 4 }
                if item.kind != .text { rank += 2 }
                if visible?.intersects(item.frame) == true { rank += 1 }
                return (item, rank)
            }
            items = ranked.sorted { $0.1 > $1.1 }.prefix(100).map { $0.0 }
        } else { items = Array(values.reversed()) }
    }

    func check(current: [BoardBlock]) throws {
        for ref in references {
            guard let original = items.first(where: { $0.id == ref.blockID }), current.contains(original)
            else { throw TutorError("资料已改变，请重新提问") }
        }
    }

    @MainActor
    var json: TutorJSON {
        let entries = items.enumerated().map { offset, item -> TutorJSON in
            let name = item.title.isEmpty ? String(item.text.prefix(48)) : item.title
            var result: TutorJSON = ["ref": offset + 1, "name": name.tutorLimit(255),
                "kind": item.kind == .text ? "text_block" : item.kind.rawValue,
                "visible": visible?.intersects(item.frame) ?? false, "selected": selectedID == item.id]
            if item.kind != .video {
                result["page"] = max(1, min(99_999, item.page) + 1)
                result["pages"] = max(1, min(100_000, Documents.pageCount(item)))
            }
            return result
        }
        return ["items": entries, "total": total, "reads": reads]
    }

    func target(_ value: TutorJSON, current: [BoardBlock]) throws -> (Int, BoardBlock) {
        try check(current: current)
        guard let ref = value["ref"] as? Int, ref > 0, ref <= items.count else { throw TutorError() }
        let item = items[ref-1]
        guard current.contains(item) else { throw TutorError("资料已改变，请重新提问") }
        return (ref, item)
    }

    @MainActor
    mutating func inspectRequested(_ value: TutorJSON, current: [BoardBlock], allowedVideo: BoardBlock?) async throws {
        let (ref, item) = try target(value, current: current)
        guard item.kind == .video else { try inspect(value, current: current); return }
        guard item == allowedVideo, reads.count < 2, let page = value["page"] as? Int,
              (1...100_000).contains(page), !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page })
        else { throw TutorError("请先指定允许截取画面的视频。") }
        let second = page - 1
        let frame = try await Tutor.videoFrame(item, second: second)
        try Task.checkCancellation()
        let image = try Tutor.image(UIImage(cgImage: frame))
        reads.append(["ref": ref, "page": page, "text": "{\"seconds\":\(second)}", "image": image])
        let label = item.title + " · \(second)s"
        sources.append(label)
        references.append(TutorReference(blockID: item.id, page: 0, label: label))
    }

    @MainActor
    mutating func inspect(_ value: TutorJSON, current: [BoardBlock]) throws {
        let (ref, item) = try target(value, current: current)
        guard reads.count < 2, let page = value["page"] as? Int, page > 0, page <= max(1, Documents.pageCount(item)),
              !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page }) else { throw TutorError() }
        var read: TutorJSON = ["ref": ref, "page": page]
        switch item.kind {
        case .video: throw TutorError("请先指定允许截取画面的视频。")
        case .text: read["text"] = item.text.tutorLimit(16_000)
        case .epub:
            let content = item.text.components(separatedBy: "\u{c}")[page - 1]
            if content.hasPrefix("\u{2}") || item.markupInk?[page - 1] != nil {
                read["image"] = try Tutor.preview(item, page: page)
            } else {
                read["text"] = content.tutorLimit(27_000)
            }
            if let note = item.notes[page - 1], !note.isEmpty {
                read["text"] = (read["text"] as? String ?? "") + "\n" + note.tutorLimit(4000)
            }
        case .sheet:
            var sheet = item.rows
            for (index, formula) in item.formulaCells ?? [:] where (0..<720).contains(index) {
                let row = index / 12, column = index % 12
                if sheet.indices.contains(row), sheet[row].indices.contains(column) {
                    sheet[row][column] += " (" + formula + ")"
                }
            }
            let text = String(decoding: try JSONEncoder().encode(sheet), as: UTF8.self)
            if text.utf16.count <= 32_000 { read["text"] = text }
            else { read["image"] = try Tutor.preview(item, page: page) }
        case .pdf:
            guard let selected = try Documents.document(item.data).page(at: page - 1) else { throw DocumentError.pdf }
            if let text = selected.string?.tutorTrim, !text.isEmpty { read["text"] = text.tutorLimit(32_000) }
            read["image"] = try Tutor.preview(item, page: page)
        case .word, .presentation:
            let pages = item.text.components(separatedBy: "\u{c}")
            if pages.indices.contains(page - 1), !pages[page - 1].tutorTrim.isEmpty {
                read["text"] = pages[page - 1].tutorLimit(32_000)
            }
            if read["text"] == nil || item.webPages != nil || item.markupInk?[page - 1] != nil {
                read["image"] = try Tutor.preview(item, page: page)
            }
        default: read["image"] = try Tutor.preview(item, page: page)
        }
        reads.append(read)
        let title = item.title.isEmpty ? item.text.tutorLimit(42) : item.title
        let label = title + " · " + String(page)
        sources.append(label)
        references.append(TutorReference(blockID: item.id, page: page - 1, label: label))
    }

    func edit(_ value: TutorJSON, current: [BoardBlock]) throws -> TutorEdit {
        let (ref, item) = try target(value, current: current)
        guard reads.contains(where: { $0["ref"] as? Int == ref }), let change = value["change"] as? TutorJSON else {
            throw TutorError("未查看原始资料，无法修改")
        }
        return try Tutor.edit(item, change: change)
    }
}

extension Tutor {
    static func videoFrame(_ item: BoardBlock, second: Int) async throws -> CGImage {
        guard item.kind == .video, (0..<100_000).contains(second), let data = item.data,
              data.count > 12, data.count <= Documents.maxBytes else { throw DocumentError.invalid }
        // Only local binary movie containers. Never resolve a URL supplied by a model or playlist.
        let webm = data.starts(with: [0x1a, 0x45, 0xdf, 0xa3])
        let atom = String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self)
        guard webm || ["ftyp", "moov", "mdat", "wide", "free"].contains(atom) else { throw DocumentError.unsupported }
        let ext = webm ? "webm" : (item.videoType == "video/quicktime" ? "mov" : "mp4")
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + ext)
        try Task.checkCancellation()
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, Double(second) < duration.seconds else { throw TutorError("视频时间超出范围") }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1080, height: 780)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let result = try await generator.image(at: CMTime(value: Int64(second), timescale: 1))
        return result.image
    }
}
