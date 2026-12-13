import SwiftUI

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
            }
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
            guard let turn = previous else { throw TutorError("还没有上一条回答") }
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
            block.rows = try rows.map { try $0.map { try cell($0) } }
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

    init(_ values: [BoardBlock]) {
        items = Array(values.suffix(100).reversed())
        total = values.count
    }

    @MainActor
    var json: TutorJSON {
        let entries = items.enumerated().map { offset, item -> TutorJSON in
            let name = item.title.isEmpty ? String(item.text.prefix(48)) : item.title
            return ["ref": offset + 1, "name": name.tutorLimit(255), "kind": item.kind == .text ? "text_block" : item.kind.rawValue,
                    "page": max(1, min(99_999, item.page) + 1), "pages": max(1, min(100_000, Documents.pageCount(item)))]
        }
        return ["items": entries, "total": total, "reads": reads]
    }

    func target(_ value: TutorJSON, current: [BoardBlock]) throws -> (Int, BoardBlock) {
        guard let ref = value["ref"] as? Int, ref > 0, ref <= items.count else { throw TutorError() }
        let item = items[ref-1]
        guard current.contains(item) else { throw TutorError("资料已改变，请重新提问") }
        return (ref, item)
    }

    @MainActor
    mutating func inspect(_ value: TutorJSON, current: [BoardBlock]) throws {
        let (ref, item) = try target(value, current: current)
        guard reads.count < 2, let page = value["page"] as? Int, page > 0, page <= max(1, Documents.pageCount(item)),
              !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page }) else { throw TutorError() }
        var read: TutorJSON = ["ref": ref, "page": page]
        switch item.kind {
        case .text: read["text"] = item.text.tutorLimit(16_000)
        case .epub:
            let content = item.text.components(separatedBy: "\u{c}")[page - 1]
            if content.hasPrefix("\u{2}") {
                read["image"] = try Tutor.preview(item, page: page)
            } else {
                read["text"] = content.tutorLimit(27_000)
            }
            if let note = item.notes[page - 1], !note.isEmpty {
                read["text"] = (read["text"] as? String ?? "") + "\n" + note.tutorLimit(4000)
            }
        case .sheet: read["text"] = String(decoding: try JSONEncoder().encode(item.rows), as: UTF8.self).tutorLimit(32_000)
        default: read["image"] = try Tutor.preview(item, page: page)
        }
        reads.append(read)
        sources.append(item.title + " · " + String(page))
    }

    func edit(_ value: TutorJSON, current: [BoardBlock]) throws -> TutorEdit {
        let (ref, item) = try target(value, current: current)
        guard reads.contains(where: { $0["ref"] as? Int == ref }), let change = value["change"] as? TutorJSON else {
            throw TutorError("未查看原始资料，无法修改")
        }
        return try Tutor.edit(item, change: change)
    }
}
