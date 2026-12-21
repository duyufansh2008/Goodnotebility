import PencilKit
import SwiftUI
import PDFKit

/// One self-contained HTML file. User text never appears in markup or executable JavaScript.
enum ClassroomExport {
    private struct Cue: Encodable {
        let time: Double
        let text: String
    }
    private struct Track: Encodable {
        let name: String
        let clips: [Double]
        let rows: [Cue]
    }
    private struct Lesson: Encodable {
        let name: String
        let notes: [String]
        let tracks: [Track]
    }

    // TextKit draws the same Markdown runs and SwiftMath attachments as the
    // board. A separate layout stack per block keeps export off the UI thread.
    static func drawText(_ item: BoardBlock, fallback: UIColor) {
        let inset: CGFloat = item.exerciseCode == nil ? 6 : 14
        let rect = item.frame.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return }
        let text = TutorTextRenderer(source: item.text, size: item.size, color: item.color.tutorColor ?? fallback)
        let storage = NSTextStorage(attributedString: text.attributedText())
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: rect.size)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: glyphs, at: rect.origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: rect.origin)
    }

    static func drawTable(_ item: BoardBlock, in context: CGContext) {
        let grid = BoardTableLayout(rows: item.rows, frame: item.frame)
        let body = UIFont.systemFont(ofSize: grid.fontSize)
        let header = UIFont.systemFont(ofSize: grid.fontSize, weight: .semibold)
        context.setLineWidth(0.55)
        context.setStrokeColor(UIColor.gray.withAlphaComponent(0.36).cgColor)
        for (r, row) in item.rows.enumerated() {
            autoreleasepool {
                let background = BoardTableLayout.background(r).cgColor
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: r == 0 ? header : body, .foregroundColor: UIColor.black
                ]
                for c in 0..<grid.columns {
                    let box = grid.cell(r, c)
                    context.setFillColor(background)
                    context.fill(box)
                    context.stroke(box)
                    guard row.indices.contains(c), !row[c].isEmpty else { continue }
                    let content = grid.content(box)
                    context.saveGState()
                    context.clip(to: box)
                    (row[c] as NSString).draw(with: content, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                              attributes: attributes, context: nil)
                    context.restoreGState()
                }
            }
        }
    }

    private static func overview(_ scene: Board) throws -> Data {
        let items = scene.blocks.filter { $0.kind != .recording }
        var extent = scene.drawing.strokes.isEmpty ? CGRect.null : scene.drawing.bounds
        for item in items {
            let scaled = item.frame.applying(CGAffineTransform(rotationAngle: item.rotation)).standardized.size
            extent = extent.union(CGRect(x: item.frame.midX - scaled.width / 2, y: item.frame.midY - scaled.height / 2,
                                         width: scaled.width, height: scaled.height))
        }
        if extent.isNull { extent = CGRect(x: 0, y: 0, width: 640, height: 360) }
        let box = extent.insetBy(dx: -32, dy: -32)
        let scale = min(3, 3200 / max(box.width, box.height))
        let size = CGSize(width: max(1, ceil(box.width * scale)), height: max(1, ceil(box.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let raster = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let traits = UITraitCollection.current
            context.setFillColor(scene.paper.background.resolvedColor(with: traits).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            for item in items {
                context.saveGState()
                context.translateBy(x: item.frame.midX, y: item.frame.midY)
                context.rotate(by: item.rotation)
                context.translateBy(x: -item.frame.midX, y: -item.frame.midY)
                if item.kind == .text {
                    autoreleasepool { drawText(item, fallback: scene.paper.foreground) }
                } else if item.kind == .sheet {
                    drawTable(item, in: context)
                } else if item.kind == .pdf, item.pdfSizes != nil {
                    let pdf = try? Documents.document(item.data)
                    for page in PDFPageStrip(item).pages {
                        autoreleasepool {
                            var copy = item
                            copy.mode = "single"
                            copy.page = page.index
                            let limit = CGSize(width: max(1, page.rect.width * scale), height: max(1, page.rect.height * scale))
                            Documents.preview(copy, maxSize: limit, cachedPDF: pdf)?.draw(in: page.rect)
                        }
                    }
                } else {
                    let limit = CGSize(width: max(1, item.frame.width * scale), height: max(1, item.frame.height * scale))
                    Documents.preview(item, maxSize: limit)?.draw(in: item.frame)
                }
                context.restoreGState()
            }
            if !scene.drawing.strokes.isEmpty {
                let visible = Paper.displayDrawing(scene.drawing, dark: scene.paper.isDark(in: traits))
                visible.image(from: box, scale: scale).draw(in: box)
            }
        }
        guard let data = raster.jpegData(compressionQuality: 0.93) else { throw DocumentError.invalid }
        return data
    }

    static func write(_ board: Board, name: String, to file: URL) throws {
        guard let template = Bundle.main.url(forResource: "Classroom", withExtension: "html") else { throw DocumentError.invalid }
        let items = board.blocks.compactMap { item in item.recording.map { (item.title, $0) } }
        guard !items.isEmpty else { throw DocumentError.invalid }
        let tracks = items.map { title, recording in
            var rows = recording.transcript.map { Cue(time: $0.time, text: $0.display) }
            rows += recording.summary.map { Cue(time: $0.time, text: "★ " + $0.display) }
            rows += recording.marks.map { Cue(time: $0, text: String(localized: "书签")) }
            return Track(name: title, clips: recording.clips.map(\.duration), rows: rows.sorted { $0.time < $1.time })
        }
        var notes = [String]()
        for block in board.blocks where block.kind != .recording {
            if block.kind == .text { notes.append(block.text) }
            if block.kind == .sheet { notes += block.rows.map { $0.joined(separator: " · ") } }
            notes += block.notes.sorted { $0.key < $1.key }.map(\.value)
        }
        let lesson = Lesson(name: name, notes: notes, tracks: tracks)
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = file.deletingLastPathComponent().appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: temp) }
        try Data(contentsOf: template).write(to: temp, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }
        try handle.seekToEnd()
        func block(_ key: String, _ data: Data) throws {
            try handle.write(contentsOf: Data("<script type=\"application/octet-stream\" id=\"\(key)\">".utf8))
            // All non-final chunks have a length divisible by three.
            let chunk = 3 * 1024 * 64
            for start in stride(from: 0, to: data.count, by: chunk) {
                try Task.checkCancellation()
                let bytes = data.subdata(in: start..<min(start + chunk, data.count))
                try handle.write(contentsOf: bytes.base64EncodedData())
            }
            try handle.write(contentsOf: Data("</script>\n".utf8))
        }
        try block("lesson", JSONEncoder().encode(lesson))
        try block("overview", overview(board))
        for (index, pair) in items.enumerated() {
            for (part, clip) in pair.1.clips.enumerated() {
                try block("clip-\(index)-\(part)", clip.audio)
            }
        }
        try handle.write(contentsOf: Data("</html>\n".utf8))
        try handle.synchronize()
        try handle.close()
        try manager.moveItem(at: temp, to: file)
    }
}

extension WritingDesk {
    func exportLesson() {
        guard board.ready, !busy, !board.voice.capturing, !account.workspaceLocked else { return }
        let name = book.name
        let stem = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: String(stem.prefix(50)) + ".html")
        let session = DeskShareSession(url: file, ownedDirectory: folder)
        let scene = board.scene, workspace = library.workspace
        busy = true
        Task {
            defer { busy = false }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                var handedOff = false
                defer { if !handedOff { session.discardOwnedDirectory() } }
                try await Task.detached(priority: .userInitiated) {
                    try ClassroomExport.write(scene, name: name, to: file)
                }.value
                guard !Task.isCancelled, book.id == library.current.id, workspace == library.workspace,
                      !account.workspaceLocked, panel == nil else { return }
                try showDeskShare(session)
                handedOff = true
            } catch { board.issue = error.localizedDescription }
        }
    }
}
