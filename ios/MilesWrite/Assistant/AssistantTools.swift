import SwiftUI
import AVFoundation
import PDFKit

struct TutorEdit {
    let original: BoardBlock
    let result: BoardBlock
    let summary: String
    var overwritesFormula: Bool = false
    let id = UUID()

    // A confirmation belongs to one proposal. Dismissal leaves the preview available.
    static func consume(_ pending: inout TutorEdit?, proposal: UUID, confirmed: Bool,
                        current: [BoardBlock]) throws -> BoardBlock? {
        guard let edit = pending, edit.id == proposal, !edit.overwritesFormula || confirmed else { return nil }
        pending = nil
        guard current.contains(edit.original) else { throw TutorError("画板内容已变化，未应用修改。", table: "Assistant") }
        return edit.result
    }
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
        var overwritesFormula = false
        switch change["action"] as? String {
        case "rewrite":
            guard original.kind == .text, let text = change["text"] as? String,
                  text.utf16.count <= 16_000, !text.tutorTrim.isEmpty else { throw TutorError() }
            result.text = text
            result.exerciseCode = nil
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
                if let formula = original.formulaCells?[index] {
                    overwritesFormula = true
                    summary += String(localized: "将替换公式", table: "Assistant") + " " + formula + "\n"
                }
                result.formulaCells?[index] = nil
                if let number = value["value"] as? NSNumber {
                    if result.numberCells == nil { result.numberCells = [:] }
                    result.numberCells?[index] = number.doubleValue
                } else { result.numberCells?[index] = nil }
            }
            SheetFormula.recalculate(&result)
            for index in (result.formulaCells ?? [:]).keys.sorted() {
                let r = index / 12, c = index % 12
                guard result.rows.indices.contains(r), result.rows[r].indices.contains(c),
                      result.rows[r][c] != original.rows[r][c] else { continue }
                summary += "\(UnicodeScalar(65 + c)!)\(r + 1)  \(original.rows[r][c]) → \(result.rows[r][c])\n"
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
        return TutorEdit(original: original, result: result, summary: summary, overwritesFormula: overwritesFormula)
    }

    static func textBlock(_ text: String) throws -> BoardBlock {
        guard !text.tutorTrim.isEmpty, text.utf16.count <= 16_000 else { throw TutorError("文字过长或为空，无法放入画板", table: "Assistant") }
        let bounds = (text as NSString).boundingRect(with: CGSize(width: 460, height: 8100),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: UIFont.systemFont(ofSize: 20)], context: nil)
        var block = BoardBlock(kind: .text, title: text.tutorTrim.tutorLimit(32))
        block.text = text
        block.size = 20
        block.frame.size = CGSize(width: 480, height: min(8192, max(88, bounds.height * 1.22 + 32)))
        return block
    }

    static func lessonBlock(_ source: String) throws -> BoardBlock {
        let parts = TutorAnswer.split(source)
        guard let code = parts.code, TutorExercise.parse(code) != nil else { return try textBlock(source) }
        var block = try textBlock(parts.body.isEmpty ? String(localized: "交互练习", table: "Assistant") : parts.body)
        block.frame.size = CGSize(width: 440, height: 360)
        block.exerciseCode = code
        return block
    }

    static func output(_ value: TutorJSON, previous: TutorTurn?) throws -> BoardBlock {
        guard let kind = value["kind"] as? String, value["place"] is Bool else { throw TutorError() }
        if kind == "previous" {
            guard let turn = previous, turn.isEdit != true else { throw TutorError("还没有上一条回答", table: "Assistant") }
            if var previous = turn.output { previous.id = UUID().uuidString; return previous }
            return try lessonBlock(turn.answer)
        }
        if kind == "text" { return try lessonBlock(value["text"] as? String ?? "") }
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
struct TutorCitationHistory {
    private(set) var references: [TutorReference] = []
    private var originals: [String: BoardBlock] = [:]

    func validate(_ current: [BoardBlock]) throws {
        guard originals.values.allSatisfy({ current.contains($0) }) else {
            throw TutorError("资料已改变，请重新提问")
        }
    }

    // Retain source identities and labels, never the previous provider's read payload.
    mutating func merge(_ catalog: TutorCatalog) throws -> [Int] {
        var labels: [Int] = []
        for ref in catalog.references {
            guard let item = catalog.items.first(where: { $0.id == ref.blockID }) else {
                throw TutorError("资料已改变，请重新提问")
            }
            if let old = originals[ref.blockID], old != item { throw TutorError("资料已改变，请重新提问") }
            originals[ref.blockID] = item
            if let index = references.firstIndex(where: { $0.id == ref.id }) {
                labels.append(index + 1)
            } else {
                references.append(ref)
                labels.append(references.count)
            }
        }
        return labels
    }
}

struct TutorCatalog {
    let items: [BoardBlock]
    let total: Int
    let photos: TutorPhotos
    var attachmentBytes = 0
    private(set) var reads: [TutorJSON] = []
    private(set) var sources: [String] = []

    private(set) var references: [TutorReference] = []
    private(set) var excerpts: [TutorExcerpt] = []
    let adaptive: Bool
    private var readBytes = 0
    var searchExhausted = false

    // Text extraction is partial and cannot preserve diagrams. Even on a
    // text-heavy PDF page, never silently discard its visual evidence.
    private mutating func appendRead(_ value: TutorJSON) throws {
        let bytes = ((value["image"] as? String)?.utf8.count ?? 0) +
                    ((value["text"] as? String)?.utf8.count ?? 0)
        guard attachmentBytes + readBytes + bytes <= 5 * 1024 * 1024 else {
            throw TutorError("画面和附件超过 5 MB，请减少附件后重试", table: "Assistant")
        }
        reads.append(value)
        readBytes += bytes
    }
    var limit = 2
    var allowedRecordings = Set<String>()
    var recognize = false
    var semantic = false
    var searches: [(ref: Int, key: String, message: String)] = []

    mutating func include(_ snippets: [TutorExcerpt]) {
        guard excerpts.isEmpty else { return }
        let remaining = max(0, limit - reads.count)
        excerpts = Array(snippets.prefix(max(0, min(remaining, (adaptive ? 100_000 : 100) - items.count))))
        for (index, entry) in excerpts.enumerated() {
            reads.append(["ref": items.count + index + 1, "page": 1, "text": entry.text])
        }
    }
    private let visible: CGRect?
    let selectedID: String?

    init(_ values: [BoardBlock], question: String = "", visible: CGRect? = nil, selectedID: String? = nil, adaptive: Bool = false) {
        self.adaptive = adaptive
        if adaptive {
            limit = Int.max
            allowedRecordings = Set(values.filter { $0.kind == .recording }.map(\.id))
        }
        self.visible = visible
        self.selectedID = selectedID
        total = values.count
        if total > 100 && !adaptive {
            let ranked = values.reversed().map { item -> (BoardBlock, Int) in
                let name = item.title.isEmpty ? item.text.tutorLimit(42) : (item.title as NSString).deletingPathExtension
                var rank = selectedID == item.id ? 8 : 0
                if !name.isEmpty && question.localizedStandardContains(name) { rank += 4 }
                if item.kind != .text { rank += 2 }
                if item.isVisible(in: visible) { rank += 1 }
                return (item, rank)
            }
            items = ranked.sorted { $0.1 > $1.1 }.prefix(100).map { $0.0 }
        } else { items = Array(values.reversed()) }
        let entries = items.enumerated().compactMap { offset, file -> TutorPhotos.Item? in
            guard file.kind == .image else { return nil }
            return TutorPhotos.Item(ref: offset + 1, name: TutorSources.displayName(file),
                                    frame: file.frame, visible: file.isVisible(in: visible))
        }
        let selected = items.firstIndex { $0.id == selectedID }.map { $0 + 1 }
        photos = TutorPhotos(entries, question: question, selected: selected)
    }

    func name(at index: Int) -> String {
        let name = TutorSources.displayName(items[index])
        return photos.label(index + 1, name: name, english: Tutor.language == "en")
    }

    /// The adaptive catalog ranks the original blocks and may read them over
    /// several rounds. New, unrelated blocks never join this request.
    @MainActor final class Source {
        private let editor: CanvasController
        let items: [BoardBlock]
        private var verifiedRevision: UInt64?
        var unchanged: Bool { items.isEmpty || editor.blockRevision == verifiedRevision }

        init?(_ editor: CanvasController?, plan: TutorSendPlan) {
            guard plan.fields.contains(.board), let editor else { return nil }
            self.editor = editor
            items = editor.allBlocks
        }

        func check() throws {
            guard !unchanged else { return }
            let current = editor.allBlocks
            var slots = [String: Int]()
            for index in current.indices {
                guard slots.updateValue(index, forKey: current[index].id) == nil else {
                    throw TutorError("资料已改变，请重新提问")
                }
            }
            for item in items {
                guard let index = slots[item.id], current[index] == item else {
                    throw TutorError("资料已改变，请重新提问")
                }
            }
            verifiedRevision = editor.blockRevision
        }
    }

    func check(current: [BoardBlock]) throws {
        for result in searches {
            guard items.indices.contains(result.ref - 1), current.contains(items[result.ref - 1]) else {
                throw TutorError("资料已改变，请重新提问")
            }
        }
        for ref in references {
            guard let original = items.first(where: { $0.id == ref.blockID }), current.contains(original)
            else { throw TutorError("资料已改变，请重新提问") }
        }
    }

    @MainActor
    var json: TutorJSON {
        let entries = items.enumerated().map { offset, item -> TutorJSON in
            let name = self.name(at: offset)
            var result: TutorJSON = ["ref": offset + 1, "name": name.tutorLimit(255),
                "kind": item.kind == .text ? "text_block" : item.kind.rawValue,
                "visible": item.isVisible(in: visible), "selected": selectedID == item.id]
            if item.kind == .recording {
                let count = item.recording?.transcript.count ?? 0
                let allowed = count > 0 && allowedRecordings.contains(item.id)
                result["kind"] = allowed ? "recording" : "audio_locked"
                result["page"] = 1
                result["pages"] = allowed ? min(100_000, count) : 1
            } else if item.kind != .video {
                result["page"] = max(1, min(99_999, item.page) + 1)
                result["pages"] = max(1, min(100_000, Documents.pageCount(item)))
            }
            return result
        }
        let snippets: [TutorJSON] = excerpts.enumerated().map { offset, value in
            ["ref": items.count + offset + 1, "name": value.label, "kind": "excerpt", "page": 1, "pages": 1]
        }
        return ["items": entries + snippets, "total": total + snippets.count, "reads": reads,
                "canSearch": canSearch, "searchContext": searchContext, "adaptive": adaptive, "supportsBatch": adaptive, "inlineReferences": adaptive]
    }

    // Match only a page (or cue) actually opened during this question.
    // An untrusted model cannot create a link to a file by inventing a reference.
    func citedAnswer(_ text: String, labels: [Int]? = nil) -> String {
        guard text.contains("[[cite:"),
              let regex = try? NSRegularExpression(pattern: #"\[\[cite:([0-9]+):([0-9]+)\]\]"#) else { return text }
        let original = text as NSString
        let output = NSMutableString(string: text)
        let files = reads.filter { ($0["ref"] as? Int ?? 0) <= items.count }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            let ref = Int(original.substring(with: match.range(at: 1)))
            let page = Int(original.substring(with: match.range(at: 2)))
            let index = files.firstIndex { $0["ref"] as? Int == ref && $0["page"] as? Int == page }
            let label = index.flatMap { references.indices.contains($0) ? "〔\(labels?[$0] ?? ($0 + 1))〕" : nil }
            output.replaceCharacters(in: match.range, with: label ?? "")
        }
        return output as String
    }

    func target(_ value: TutorJSON, current: [BoardBlock]) throws -> (Int, BoardBlock) {
        try check(current: current)
        guard let ref = value["ref"] as? Int, ref > 0, ref <= items.count else { throw TutorError() }
        let item = items[ref-1]
        guard current.contains(item) else { throw TutorError("资料已改变，请重新提问") }
        return (ref, item)
    }

    // Stage the group atomically. Every image retains its own board ref,
    // payload and navigable citation, including photos sharing the same name.
    @MainActor
    @discardableResult
    mutating func readPhotos(current: [BoardBlock], inspecting ref: Int? = nil,
                             missingEvidence: Bool = false) async throws -> Bool {
        guard adaptive, photos.count > 0 else { return false }
        let read = Set(reads.compactMap { $0["ref"] as? Int })
        let refs = photos.requested(inspecting: ref, missingEvidence: missingEvidence, read: read)
        guard !refs.isEmpty else { return false }
        var staged = self
        for (offset, number) in refs.enumerated() {
            try Task.checkCancellation()
            guard items.indices.contains(number - 1), items[number - 1].kind == .image else { throw TutorError() }
            let file = items[number - 1]
            // Reserve room for the current screenshot, history and tool definitions.
            let room = 4608 * 1024 - attachmentBytes - staged.readBytes
            let share = room / (refs.count - offset)
            let detail = try await TutorSources.preparedPage(file, page: 1, imageBudget: share)
            try Task.checkCancellation()
            try staged.inspect(["ref": number, "page": 1], current: current, prepared: detail)
        }
        self = staged
        return true
    }

    // A single photo request may already have loaded the rest of the group.
    // Verify every ref and stage the batch before publishing any of its reads.
    @MainActor
    mutating func inspectBatch(_ requests: [TutorJSON], current: [BoardBlock]) async throws -> Bool {
        guard !requests.isEmpty else { throw TutorError() }
        var staged = self
        for value in requests {
            try Task.checkCancellation()
            let (ref, file) = try staged.target(value, current: current)
            let known = Set(staged.reads.compactMap { ($0["ref"] as? Int) == ref ? $0["page"] as? Int : nil })
            if value["kind"] as? String == "read_pages" {
                guard adaptive, file.supportsMarkup || file.kind == .recording,
                      let pages = value["pages"] as? [Int], !pages.isEmpty else { throw TutorError() }
                if pages.allSatisfy(known.contains) { continue }
                try await staged.readPages(value, current: current)
            } else {
                guard value["kind"] as? String == "inspect", let page = value["page"] as? Int else { throw TutorError() }
                if known.contains(page) { continue }
                try await staged.inspectRequested(value, current: current, allowedVideo: nil)
            }
        }
        guard staged.reads.count > reads.count else { return false }
        self = staged
        return true
    }

    @MainActor
    mutating func inspectRequested(_ value: TutorJSON, current: [BoardBlock], allowedVideo: BoardBlock?) async throws {
        let (ref, item) = try target(value, current: current)
        if item.kind == .recording {
            guard allowedRecordings.contains(item.id), let transcript = item.recording?.transcript,
                  let page = value["page"] as? Int, (1...100_000).contains(page), page <= transcript.count,
                  reads.count < limit,
                  !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page }) else {
                throw TutorError("请先允许查看这段录音的转写文字。", table: "Assistant")
            }
            let cue = transcript[page - 1]
            guard cue.time.isFinite, (0...86400).contains(cue.time), !cue.display.tutorTrim.isEmpty,
                  TutorWorkspace.safe(cue.display) else { throw TutorError("资料已改变，请重新提问") }
            let stamp = Recording.clock(cue.time)
            let label = item.title + " · " + stamp
            try appendRead(["ref": ref, "page": page, "text": "[" + stamp + "] " + cue.display.tutorLimit(1600)])
            sources.append(label)
            references.append(TutorReference(blockID: item.id, page: 0, label: label, seconds: cue.time))
            return
        }
        if item.kind == .pdf || item.kind == .image {
            guard reads.count < limit, let page = value["page"] as? Int, page > 0,
                  page <= Documents.pageCount(item),
                  !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page }) else { throw TutorError() }
            if item.kind == .image, adaptive {
                guard try await readPhotos(current: current, inspecting: ref) else {
                    throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant")
                }
                return
            }
            let detail = try await TutorSources.preparedPage(item, page: page)
            try Task.checkCancellation()
            try inspect(value, current: current, prepared: detail)
            return
        }
        guard item.kind == .video else { try inspect(value, current: current); return }
        guard adaptive || item == allowedVideo, reads.count < limit, let page = value["page"] as? Int,
              (1...100_000).contains(page), !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page })
        else { throw TutorError("请先指定允许截取画面的视频。", table: "Assistant") }
        let second = page - 1
        let frame = try await Tutor.videoFrame(item, second: second)
        try Task.checkCancellation()
        let image = try Tutor.image(UIImage(cgImage: frame))
        try appendRead(["ref": ref, "page": page, "text": "{\"seconds\":\(second)}", "image": image])
        let label = item.title + " · \(second)s"
        sources.append(label)
        references.append(TutorReference(blockID: item.id, page: 0, label: label, seconds: Double(second)))
    }

    @MainActor
    mutating func inspect(_ value: TutorJSON, current: [BoardBlock],
                          prepared: (text: String?, image: String)? = nil) throws {
        let (ref, item) = try target(value, current: current)
        guard reads.count < limit, let page = value["page"] as? Int, page > 0, page <= max(1, Documents.pageCount(item)),
              !reads.contains(where: { $0["ref"] as? Int == ref && $0["page"] as? Int == page }) else { throw TutorError() }
        var read: TutorJSON = ["ref": ref, "page": page]
        switch item.kind {
        case .recording: throw TutorError("录音仅供本机使用", table: "Assistant")
        case .video: throw TutorError("请先指定允许截取画面的视频。", table: "Assistant")
        case .text: read["text"] = item.text.tutorLimit(16_000)
        case .epub:
            let sections = item.text.components(separatedBy: "\u{c}")
            guard sections.indices.contains(page - 1) else { throw TutorError("资料已改变，请重新提问") }
            let content = sections[page - 1]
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
        case .pdf, .image:
            let detail = try prepared ?? TutorSources.pageDetail(item, page: page)
            if let text = detail.text { read["text"] = text }
            read["image"] = detail.image
        case .word, .presentation:
            let pages = item.text.components(separatedBy: "\u{c}")
            if pages.indices.contains(page - 1), !pages[page - 1].tutorTrim.isEmpty {
                read["text"] = pages[page - 1].tutorLimit(32_000)
            }
            if read["text"] == nil || item.webPages != nil || item.markupInk?[page - 1] != nil {
                read["image"] = try Tutor.preview(item, page: page)
            }
        }
        if let text = read["text"] as? String, !TutorWorkspace.safe(text) { throw TutorError("资料已改变，请重新提问") }
        try appendRead(read)
        let title = name(at: ref - 1)
        let label = item.kind == .image && photos.count > 1 ? title : title + " · " + String(page)
        sources.append(label)
        references.append(TutorReference(blockID: item.id, page: page - 1, label: label))
    }

    @MainActor
    mutating func readPages(_ value: TutorJSON, current: [BoardBlock]) async throws {
        let (ref, file) = try target(value, current: current)
        guard adaptive, file.supportsMarkup || file.kind == .recording,
              let pages = value["pages"] as? [Int], !pages.isEmpty else { throw TutorError() }
        let before = reads.count
        var seen = Set(reads.compactMap { ($0["ref"] as? Int) == ref ? $0["page"] as? Int : nil })
        for page in pages where seen.insert(page).inserted {
            try Task.checkCancellation()
            try await inspectRequested(["ref": ref, "page": page], current: current, allowedVideo: nil)
            await Task.yield()
        }
        guard reads.count > before else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
    }

    func edit(_ value: TutorJSON, current: [BoardBlock]) throws -> TutorEdit {
        let (ref, item) = try target(value, current: current)
        guard item.kind != .recording, reads.contains(where: { $0["ref"] as? Int == ref }), let change = value["change"] as? TutorJSON else {
            throw TutorError("未查看原始资料，无法修改", table: "Assistant")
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
        guard duration.seconds.isFinite, Double(second) < duration.seconds else { throw TutorError("视频时间超出范围", table: "Assistant") }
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

/// Only ephemeral, locally matched excerpts are sent. The source identities and
/// navigation coordinates are retained on-device for opening a citation later.
struct TutorExcerpt: Codable, Equatable, Identifiable {
    let bookID: UUID
    let blockID: String?
    let page: Int?
    let point: CGPoint
    let label: String
    let text: String
    var id: String { "\(bookID)-\(blockID ?? "")-\(page ?? -1)-\(text)" }

    func hit(in books: [Notebook]) -> SearchHit? {
        guard let book = books.first(where: { !$0.archived && $0.id == bookID }) else { return nil }
        return SearchHit(book: book, snippet: text, label: label, point: point, block: blockID, page: page)
    }
}

enum TutorWorkspace {
    private static let sensitive = try? NSRegularExpression(
        pattern: #"(?i)(?:\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|eyJ)[a-z0-9_./+=-]{8,}|-----BEGIN [A-Z ]*PRIVATE KEY|(?:bearer|private[_ -]?key|api[_ -]?key|access[_ -]?token|password|passwd|密钥|密码|口令|私钥|令牌)\s*[:=：]?\s*\S+|[a-z0-9_+-]{36,})"#)
    static func safe(_ text: String) -> Bool {
        guard let sensitive else { return false }
        return sensitive.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil
    }

    static func mentions(_ text: String, in question: String) -> Bool {
        let title = (text as NSString).deletingPathExtension.tutorTrim
        return title.count >= 2 && safe(title) && question.localizedStandardContains(title)
    }

    // Prefer quoted keywords and exact course names. Do not search for generic
    // conversational filler such as "help me" or "explain the current page".
    static func terms(_ question: String) -> [String] {
        let source = question.tutorTrim.tutorLimit(2000).applyingTransform(
            StringTransform("Traditional-Simplified"), reverse: false) ?? question.tutorTrim.tutorLimit(2000)
        guard !source.isEmpty, safe(source) else { return [] }
        let quoted = try? NSRegularExpression(pattern: #"[「『《“"‘]([^」』》”"’\n]{2,80})[」』》”"’]"#)
        let ranges = quoted?.matches(in: source, range: NSRange(location: 0, length: source.utf16.count)) ?? []
        if !ranges.isEmpty {
            return ranges.prefix(4).map { BoardSearchIndex.fold((source as NSString).substring(with: $0.range(at: 1))) }
                .filter { $0.count >= 2 }
        }
        let words = source.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let excluded: Set<String> = ["my","please","this","that","will","what","where","which","about","help","from",
            "the","for","how","with","and","you","can","who","all","page","pages","find","board","boards","look",
            "search","notes","note","explain","summarize","file","files","current","show","workspace","document",
            "open","edit","change","today","hello","ppt","pdf","word","xls","xlsx","docx","pptx","用法",
            "screen","canvas","question","understand","your","our","problem","solve","attached","attachment",
            "image","explanation","what’s","teach","tell","why","see","contents","content"]
        let ignored = ["请帮我理解当前画布上的内容","你好","谢谢","能否","可以","请解释","解题","这是什么","帮忙","解答","看一下","是什么","请总结附件内容","帮我理解","帮我查找","我的画板","所有画板",
                       "其他画板","全部画板","已有资料","请帮我","能不能","我之前","我写过","告诉我","我记录","请问",
                       "帮我","当前","画面","内容","讲解","分析","说明","相关","解释","查询","搜索","查找","找找",
                       "找到","整理","总结","资料","笔记","画板","画布","文档","文件","这个","这里","这份","这张",
                       "看看","这道题","这个问题","问题","我想","之前","所有","有些","如何","哪里","哪些","什么",
                       "怎么","里面","有没有","关于","根据","一下","计算","第一","第二","全部","请","帮","里","中",
                       "的","吗","是","在","和","了","我","要","把","上","第","页"]
        var terms = [String]()
        for word in words {
            let value = String(word)
            guard !excluded.contains(value), value.count <= 96 else { continue }
            if value.unicodeScalars.allSatisfy({ $0.isASCII }) {
                if value.count >= 3 && !value.allSatisfy(\.isNumber) { terms.append(value) }
            } else {
                var filtered = value
                for filler in ignored { filtered = filtered.replacingOccurrences(of: filler, with: " ") }
                let parts = filtered.split(separator: " ").map(String.init).filter { $0.count >= 2 }
                terms.append(contentsOf: parts)
            }
        }
        var seen = Set<String>()
        return Array(terms.map(BoardSearchIndex.fold).filter { $0.count >= 2 && seen.insert($0).inserted }.prefix(5))
    }

    // Older prompts may be pasted as plain text, without the send plan's origin.
    private static func legacyPrompt(_ question: String) -> Bool {
        ["请帮我理解当前画布上的内容", "请总结附件内容", "請幫我理解目前畫布上的內容", "請摘要附件內容",
         "Help me understand the current canvas.", "Summarize the attachment"].contains(question.tutorTrim)
    }

    static func eligible(_ blocks: [BoardBlock], question: String, selected: String?, video: BoardBlock?) -> [BoardBlock] {
        guard !legacyPrompt(question), safe(question) else { return [] }
        let kinds: [(BlockKind, [String])] = [
            (.pdf, ["pdf"]), (.word, ["word", "docx"]), (.sheet, ["excel","表格","试算表","試算表","spreadsheet"]),
            (.presentation, ["ppt","幻灯片","投影片","课件","簡報","slides"]),
            (.epub, ["epub","电子书","電子書"]), (.image, ["图片","照片","圖片","image"]),
            (.text, ["文字块","文字塊","文本框","text box"])
        ]
        let kind = kinds.first { _, words in words.contains(where: { question.localizedStandardContains($0) }) }?.0
        let listing = ["有哪些文件","有哪些文档","列出所有文件","list files","list documents"].contains { question.localizedStandardContains($0) }
        let editing = ["修改","编辑","更改","调整","改成","缩放","移动","旋转","选中","選取","編輯","rename","edit","rewrite","change","selected","rotate","resize"].contains { question.localizedStandardContains($0) }
        let explicit = ["我的","这一","这个","这份","文档","附件","画板","画布","当页","当前","笔记","第","my ","this ","the ","page "].contains {
            question.localizedStandardContains($0)
        }
        let matchingKind = kind.map { requested in blocks.filter { $0.kind == requested }.count } ?? 0
        return Array(blocks.lazy.filter { item in
            if item.kind == .recording { return false }
            if item.kind == .video { return item == video && safe(item.title) }
            let relevant = mentions(item.title, in: question) || (item.id == selected && (explicit || editing)) ||
                (listing && item.kind != .text) || (item.kind == kind && matchingKind == 1 && (explicit || editing)) ||
                (editing && blocks.count == 1)
            guard relevant && safe(item.title) else { return false }
            if item.kind == .text && !safe(item.text) { return false }
            if item.kind == .sheet && !item.rows.allSatisfy({ safe($0.joined(separator: " ")) }) { return false }
            return true
        }.suffix(12))
    }

    // Title matches permit excerpts without a keyword hit. Keep the historical
    // non-reference words, independent of the active UI language. If a mention is
    // ambiguous, never expand a previously limited lookup to the whole workspace.
    static func bookScope(_ available: [Notebook], in query: String) -> (candidates: [Notebook], named: Set<UUID>) {
        let legacyPlaceholders: Set<String> = ["画板", "新建画板", "Board"]
        let mentioned = available.filter { !legacyPlaceholders.contains($0.name) && mentions($0.name, in: query) }
        guard !mentioned.isEmpty else { return (available, []) }

        var exact = Set<UUID>(), partial = Set<UUID>()
        for book in mentioned {
            let title = book.name.tutorTrim
            // An unnumbered generic noun, including traditional Chinese, is not
            // sufficient to select a whole notebook.
            guard !["画板", "新建画板", "board", "newboard"].contains(BoardSearchIndex.fold(title)) else { continue }
            if let range = query.range(of: title, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]),
               !(title.last?.isNumber == true && query[range.upperBound...].first?.isNumber == true) {
                exact.insert(book.id)
            } else if book.waitingForName != true, (title as NSString).deletingPathExtension != title {
                partial.insert(book.id)
            }
        }
        let named = exact.isEmpty ? partial : exact
        return (named.isEmpty ? mentioned : mentioned.filter { named.contains($0.id) }, named)
    }

    /// Use existing local OCR caches/engines only. Never initiate a download or a
    /// cloud request from the tutor's local search pass.
    static func lookup(_ query: String, books: [Notebook], current: Notebook,
                       blocks: [BoardBlock], recognize: Bool, limit: Int, semantic: Bool = false,
                       includeCurrent: Bool = true) async throws -> [TutorExcerpt] {
        guard limit > 0, !current.archived, !legacyPrompt(query), safe(query) else { return [] }
        let tokens = terms(query)
        let available = books.filter { book in
            !book.archived && (includeCurrent || book.id != current.id) &&
            book.directory.standardizedFileURL == current.directory.standardizedFileURL &&
            (book.filename == "Notebook.mwpk" || book.filename == book.id.uuidString + ".mwpk") &&
            book.store.url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path ==
                current.directory.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let (candidates, named) = bookScope(available, in: query)
        let requestedNames = ["有哪些画板","有哪些畫板","列出画板","list boards","list notebooks"].contains {
            query.localizedStandardContains($0)
        }
        guard !tokens.isEmpty || !named.isEmpty || requestedNames else { return [] }
        var ranking = [(Int, TutorExcerpt)]()
        func append(_ book: Notebook, label: String, text: String, point: CGPoint, block: String?, page: Int?, score: Int) {
            guard safe(book.name), safe(text), safe(label), !text.tutorTrim.isEmpty else { return }
            let pageLabel = page.map { " · " + String($0 + 1) } ?? ""
            let name = (book.name.tutorLimit(64) + " · " + label.tutorLimit(48) + pageLabel).tutorLimit(120)
            let item = TutorExcerpt(bookID: book.id, blockID: block, page: page, point: point,
                                    label: name, text: text.tutorLimit(160))
            if ranking.contains(where: { $0.1.bookID == book.id && $0.1.blockID == block && $0.1.page == page && $0.1.text == item.text }) { return }
            ranking.append((score, item))
            if ranking.count > 12 { ranking.sort { $0.0 > $1.0 }; ranking.removeLast() }
        }
        if requestedNames {
            for book in candidates {
                append(book, label: searchText("画板"), text: book.name, point: .zero, block: nil, page: nil, score: 1)
            }
            return Array(ranking.prefix(limit).map { $0.1 })
        }
        for book in candidates {
            try Task.checkCancellation()
            let local = book.id == current.id
            let namedBoard = named.contains(book.id)
            if local || namedBoard {
                let scene: Board
                if local { scene = Board(blocks: blocks.filter { $0.kind != .recording }) }
                else if let saved = try? book.store.load() { scene = saved }
                else { continue }
                var rows = try BoardSearchIndex.entries(scene)
                for item in scene.blocks where item.kind == .presentation || item.kind == .word {
                    for (index, text) in item.text.components(separatedBy: "\u{c}").enumerated() where !text.isEmpty {
                        rows.append(.init(text: text, label: item.title, point: CGPoint(x: item.frame.midX, y: item.frame.midY),
                                          block: item.id, page: index))
                    }
                }
                for row in rows where row.localRecording != true {
                    try Task.checkCancellation()
                    guard safe(row.text) else { continue }
                    let folded = BoardSearchIndex.fold(row.text)
                    let matches = tokens.filter { folded.contains($0) }
                    guard !matches.isEmpty || namedBoard else { continue }
                    let snippet = matches.first.flatMap { BoardSearchIndex.excerpt(row.text, matching: $0) } ?? String(row.text.prefix(128))
                    let score = matches.count * 12 + (namedBoard ? 10 : 0) + (row.isBlockTitle == true ? 0 : 4)
                    append(book, label: row.label, text: snippet, point: row.point, block: row.block, page: row.page, score: score)
                }
            } else {
                do {
                    for token in tokens {
                        let hits = try await BoardSearchIndex.shared.search(book, query: token, recognize: false, limit: 6, includeRecordings: false)
                        for hit in hits {
                            let matches = tokens.filter { BoardSearchIndex.fold(hit.snippet).contains($0) }
                            append(book, label: hit.label, text: hit.snippet, point: hit.point, block: hit.block, page: hit.page,
                                   score: matches.count * 12 + (hit.isBlockTitle ? 0 : 4))
                        }
                    }
                } catch { try Task.checkCancellation() }
            }
        }
        if recognize && ranking.count < limit && !tokens.isEmpty {
            // A tutor query may consult valid local text. It never schedules
            // a second workspace OCR pass while the user is writing.
            for book in candidates {
                try Task.checkCancellation()
                guard (try? SearchModel.checkPower()) != nil else { break }
                do {
                    for token in tokens {
                        let hits = try await BoardSearchIndex.shared.search(book, query: token, recognize: true, limit: 2, includeRecordings: false, cachedOnly: true)
                        for hit in hits where !hit.approximate {
                            append(book, label: hit.label, text: hit.snippet, point: hit.point, block: hit.block, page: hit.page, score: 8)
                        }
                    }
                } catch { try Task.checkCancellation() }
                if ranking.count >= limit { break }
            }
        }
        if semantic && ranking.count < limit && !tokens.isEmpty && (try? SearchModel.checkPower()) != nil {
            // Consult only this workspace's local, revision-checked index. Never include
            // recording titles or transcript passages in a semantic fallback.
            for book in candidates {
                try Task.checkCancellation()
                do {
                    let hits = try await BoardSearchIndex.shared.related(book, query: query, ink: false, includeRecordings: false)
                    for hit in hits where hit.recording == nil {
                        append(book, label: hit.label, text: hit.snippet, point: hit.point, block: hit.block, page: hit.page, score: 2)
                    }
                } catch { try Task.checkCancellation() }
                if ranking.count >= limit { break }
            }
        }
        try Task.checkCancellation()
        return Array(ranking.sorted { $0.0 > $1.0 }.prefix(limit).map { $0.1 })
    }
}
