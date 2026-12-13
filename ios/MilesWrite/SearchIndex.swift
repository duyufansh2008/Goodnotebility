import Foundation
import PencilKit
import PDFKit
import Vision

struct SearchHit: Identifiable {
    let id = UUID()
    let book: Notebook
    let snippet: String
    let label: String
    let point: CGPoint
    let block: String?
    let page: Int?
    var approximate = false
}

/// One serial worker limits decoded documents and Vision requests to a single board at a time.
/// Keys include file identity because an autosave atomically replaces the previous file.
actor BoardSearchIndex {
    static let shared = BoardSearchIndex()
    static let resultLimit = 100
    struct Entry {
        let text: String, label: String
        let point: CGPoint
        var block: String?
        var page: Int?
        var folded: String?
        var alternatives: [String] = []
        var signatures: [Data] = []
    }
    private final class Snapshot {
        let entries: [Entry]
        let center: CGPoint
        var cost = 0
        init(entries: [Entry], center: CGPoint) {
            self.entries = entries.map { entry in
                var indexed = entry
                // Bound secondary strings even for exceptionally long OCR results.
                if !Task.isCancelled && entry.text.utf8.count <= 65536 {
                    indexed.folded = BoardSearchIndex.fold(entry.text)
                }
                indexed.alternatives = entry.alternatives.map(BoardSearchIndex.fold)
                return indexed
            }
            self.center = center
            for entry in self.entries {
                cost += entry.alternatives.reduce(0) { $0 + $1.utf8.count }
                cost += entry.text.utf8.count + (entry.folded?.utf8.count ?? 0) + 192
            }
        }
    }
    private let cache = NSCache<NSString, Snapshot>()
    init() {
        cache.totalCostLimit = 20 * 1024 * 1024
        cache.countLimit = 100
    }
    private var engine: PaddleSearch?
    func clear() {
        cache.removeAllObjects()
        engine = nil
    }

    func prepare(_ model: SearchModel, progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        try SearchModel.checkPower()
        if model == .vision {
            engine = nil
            return
        }
        if engine?.model == model { return }
        engine = nil
        try await SearchAsset.download(model, progress: progress)
        try SearchModel.checkPower()
        progress(SearchTransfer(phase: .loading))
        engine = try PaddleSearch(model)
    }

    /// Chat can reuse locally installed image recognition, but never downloads it.
    func prepareForTutor(_ model: SearchModel) throws -> SearchModel {
        try SearchModel.checkPower()
        if model == .vision || engine?.model == model { return model }
        let files = SearchAsset.suite(model)
        guard !files.isEmpty, try files.allSatisfy({ try $0.verified($0.url) }) else { return .vision }
        try Task.checkCancellation()
        engine = try PaddleSearch(model)
        return model
    }

    func removeModels() throws {
        clear()
        let folder = SearchAsset.directory
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    // One substituted character, restricted to non-trivial OCR queries like search/index.ts.
    static func near(_ text: String, _ query: String) -> Bool {
        let pattern = Array(query.utf16)
        guard pattern.count >= 3 && pattern.count <= 128 else { return false }
        let source = Array(text.utf16)
        guard source.count >= pattern.count else { return false }
        for offset in 0...(source.count - pattern.count) {
            var mismatches = 0
            for index in pattern.indices where source[offset + index] != pattern[index] {
                mismatches += 1
                if mismatches > 1 { break }
            }
            if mismatches <= 1 { return true }
        }
        return false
    }

    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                  locale: Locale(identifier: "zh_Hans"))
        let compact = String(folded.filter { !$0.isWhitespace })
        if compact.utf8.allSatisfy({ $0 < 128 }) { return compact }
        return compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact
    }

    static func selection(_ drawing: PKDrawing, rect: CGRect) -> PKDrawing {
        let box = rect.standardized.insetBy(dx: -0.001, dy: -0.001)
        return PKDrawing(strokes: drawing.strokes.filter {
            let bounds = $0.renderBounds
            return box.contains(CGPoint(x: bounds.midX, y: bounds.midY))
        })
    }

    func transcribe(_ drawing: PKDrawing, rect: CGRect, model: SearchModel) throws -> String {
        try transcript(drawing, rect: rect, model: model, mode: .mixed, workspace: "").text
    }

    func transcript(_ drawing: PKDrawing, rect: CGRect, model: SearchModel,
                    mode: SearchTemporal.Mode, workspace: String) throws -> InkTranscript {
        try SearchModel.checkPower()
        let selected = Self.selection(drawing, rect: rect)
        guard !selected.strokes.isEmpty else { return InkTranscript() }
        let entries: [Entry]
        if model == .vision {
            entries = try Self.recognizeInk(selected)
        } else {
            guard let engine, engine.model == model else { throw SearchModelError.unavailable }
            let trainer = model == .temporal ? InkTrainer(workspace: workspace) : nil
            entries = try engine.recognizeInk(selected, mode: mode, trainer: trainer, editing: true)
            trainer?.persist()
        }
        return InkTranscript(lines: entries.filter { !$0.text.isEmpty }.map {
            InkTranscript.Line(text: $0.text, choices: $0.alternatives, signatures: $0.signatures)
        })
    }

    func memorize(_ transcript: InkTranscript, revised: String, workspace: String) throws {
        let file = InkCorrections.file(workspace: workspace)
        var hints = InkCorrections.read(file)
        for (key, text) in transcript.changedGlyphs(revised) { hints.remember(key, as: text) }
        try hints.write(file)
        cache.removeAllObjects()
    }

    func resetCorrections(workspace: String) throws {
        for file in [InkCorrections.file(workspace: workspace), InkTiming.file(workspace: workspace)] {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        cache.removeAllObjects()
    }

    /// Called after a committed stroke. No model or network request is needed.
    func sampleMotion(_ points: [InkSample], workspace: String) {
        guard InkTrainer.enabled, !Task.isCancelled else { return }
        var profile = InkTiming.read(workspace: workspace)
        guard profile.update(points), InkTrainer.enabled else { return }
        try? InkCorrections.save(profile, to: InkTiming.file(workspace: workspace))
    }

    func accepted(_ transcript: InkTranscript, revised: String, workspace: String) {
        guard InkTrainer.enabled, revised.utf16.count <= 16_000 else { return }
        let trainer = InkTrainer(workspace: workspace)
        let rows = revised.components(separatedBy: "\n")
        guard rows.count == transcript.lines.count else { return }
        for (line, row) in zip(transcript.lines, rows) {
            let labels = row.filter { !$0.isWhitespace }
            guard line.signatures.count == labels.count,
                  line.text.filter({ !$0.isWhitespace }).count == labels.count else { continue }
            for (key, label) in zip(line.signatures, labels) {
                trainer.collect(key, label: String(label), confirmed: true)
            }
        }
        if trainer.persist() { cache.removeAllObjects() }
    }

    func rebuild(_ book: Notebook, model: SearchModel) throws {
        guard !book.archived else { return }
        try SearchModel.checkPower()
        _ = try snapshot(book, recognize: false, model: model, refresh: true)
        _ = try snapshot(book, recognize: true, model: model, refresh: true)
    }

    private func snapshot(_ book: Notebook, recognize: Bool, model: SearchModel, refresh: Bool = false) throws -> Snapshot {
        try Task.checkCancellation()
        if recognize && model != .vision && engine?.model != model { throw SearchModelError.unavailable }
        let path = book.store.url.path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let identity = attributes?[.systemFileNumber] as? NSNumber
        let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheKey = "\(path):\(book.id):\(identity?.uint64Value ?? 0):\(date):\(recognize ? model.rawValue : "text")" as NSString
        if !refresh, let cached = cache.object(forKey: cacheKey) { return cached }
        let board = try book.store.load()
        let workspace = book.directory.deletingLastPathComponent().lastPathComponent == "Workspaces"
            ? book.directory.lastPathComponent : ""
        let trainer = recognize && model == .temporal ? InkTrainer(workspace: workspace) : nil
        let rows = try recognize ? Self.inkEntries(board, paddle: model == .vision ? nil : engine, trainer: trainer) : Self.entries(board)
        trainer?.persist()
        let result = Snapshot(entries: rows, center: board.center)
        try Task.checkCancellation()
        if result.cost < cache.totalCostLimit { cache.setObject(result, forKey: cacheKey, cost: result.cost) }
        return result
    }

    func search(_ book: Notebook, query: String, recognize: Bool, limit: Int,
                model: SearchModel = .vision) throws -> [SearchHit] {
        guard !book.archived, limit > 0, !query.isEmpty else { return [] }
        let snapshot = try self.snapshot(book, recognize: recognize, model: model)
        var hits: [SearchHit] = [], similar: [SearchHit] = []
        if !recognize && Self.fold(book.name).contains(query) {
            hits.append(SearchHit(book: book, snippet: book.name, label: searchText("画板"), point: snapshot.center, block: nil, page: nil))
        }
        for row in snapshot.entries {
            try Task.checkCancellation()
            if hits.count >= limit { break }
            if let indexed = row.folded, !indexed.contains(query) {
                if recognize, similar.count < limit,
                   row.alternatives.contains(where: { $0.contains(query) }) || Self.near(indexed, query) {
                    similar.append(SearchHit(book: book, snippet: String(row.text.prefix(128)), label: row.label,
                                             point: row.point, block: row.block, page: row.page, approximate: true))
                }
                continue
            }
            if let snippet = Self.excerpt(row.text, matching: query) {
                hits.append(SearchHit(book: book, snippet: snippet, label: row.label,
                                      point: row.point, block: row.block, page: row.page))
            }
        }
        hits.append(contentsOf: similar.prefix(limit - hits.count))
        return hits
    }

    static func excerpt(_ text: String, matching query: String) -> String? {
        guard !text.isEmpty, !query.isEmpty else { return nil }
        var start = text.startIndex
        while start < text.endIndex {
            if Task.isCancelled { return nil }
            let end = text.index(start, offsetBy: 1024, limitedBy: text.endIndex) ?? text.endIndex
            let part = String(text[start..<end]).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let normalized = fold(part)
            if let range = normalized.range(of: query) {
                let offset = normalized.distance(from: normalized.startIndex, to: range.lowerBound)
                let chars = Array(part)
                var index = 0, seen = 0
                while index < chars.count && seen < offset {
                    if !chars[index].isWhitespace { seen += 1 }
                    index += 1
                }
                let begin = max(0, index - 24)
                return (begin > 0 || start != text.startIndex ? "…" : "") + String(chars.dropFirst(begin).prefix(128))
            }
            if end == text.endIndex { break }
            start = text.index(end, offsetBy: -128)
        }
        return nil
    }

    static func entries(_ board: Board) throws -> [Entry] {
        var output: [Entry] = []
        for item in board.blocks {
            try Task.checkCancellation()
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
            func add(_ value: String, _ label: String, _ page: Int? = nil) {
                if !value.isEmpty {
                    output.append(Entry(text: value, label: label, point: center, block: item.id, page: page))
                }
            }
            add(item.title, searchText("名称"))
            for (number, note) in item.notes.sorted(by: { $0.key < $1.key }) {
                if (0..<100000).contains(number) { add(note, searchText("笔记"), number) }
            }
            switch item.kind {
            case .text: add(item.text, searchText("文字"))
            case .sheet:
                for (index, row) in item.rows.enumerated() { add(row.joined(separator: " · "), searchText("表格 · 行 %d", index + 1)) }
            case .pdf:
                if let pdf = try? Documents.document(item.data) {
                    for i in 0..<pdf.pageCount {
                        try Task.checkCancellation()
                        autoreleasepool { add(pdf.page(at: i)?.string ?? "", "PDF", i) }
                    }
                }
            case .epub:
                let text: String
                if item.text.isEmpty, let data = item.data {
                    text = (try? DocumentPackage(data).book().pages.joined(separator: "\u{c}")) ?? ""
                } else { text = item.text }
                for (i, page) in text.components(separatedBy: "\u{c}").enumerated() where !page.hasPrefix("\u{2}") {
                    add(page, searchText("电子书"), i)
                }
            case .word, .presentation:
                if let data = item.data, let package = try? DocumentPackage(data) {
                    let pages = (try? package.officeText(slides: item.kind == .presentation)) ?? []
                    try Task.checkCancellation()
                    for (index, page) in pages.enumerated() { add(page, item.kind == .word ? "Word" : searchText("幻灯片 %d", index + 1)) }
                }
            default: break
            }
        }
        return output
    }

    private static func inkEntries(_ board: Board, paddle: PaddleSearch?, trainer: InkTrainer?) throws -> [Entry] {
        func handwriting(_ drawing: PKDrawing) throws -> [Entry] {
            if let paddle { return try paddle.recognizeInk(drawing, trainer: trainer) }
            return try recognizeInk(drawing)
        }
        func read(_ image: CGImage, frame: CGRect) throws -> [Entry] {
            if let paddle { return try paddle.scan(image, frame: frame) }
            return try recognize(image, frame: frame)
        }
        var output = try handwriting(board.drawing)
        for item in board.blocks {
            try Task.checkCancellation()
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
            if let annotations = item.pageInk {
                for (number, bytes) in annotations where (0..<1000).contains(number) {
                    guard let drawing = try? PKDrawing(data: bytes) else { continue }
                    for result in try handwriting(drawing) {
                        output.append(Entry(text: result.text, label: searchText("手写批注"), point: center, block: item.id, page: number,
                                            alternatives: result.alternatives))
                    }
                }
            }
            if item.kind == .image, let data = item.data {
                try autoreleasepool {
                    if let image = Documents.thumbnail(data, maxPixel: 1800)?.cgImage {
                        for entry in try read(image, frame: item.frame) {
                            output.append(Entry(text: entry.text, label: searchText("图片"), point: entry.point, block: item.id,
                                                alternatives: entry.alternatives))
                        }
                    }
                }
            } else if item.kind == .pdf, let pdf = try? Documents.document(item.data) {
                for i in 0..<pdf.pageCount {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard let page = pdf.page(at: i), page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
                              let image = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox).cgImage else { return }
                        for entry in try read(image, frame: item.frame) {
                            output.append(Entry(text: entry.text, label: searchText("扫描件"), point: center, block: item.id, page: i,
                                                alternatives: entry.alternatives))
                        }
                    }
                }
            }
        }
        return output
    }

    /// Render only occupied cells. A sparse infinite board never becomes a single large bitmap.
    static func inkTiles(_ drawing: PKDrawing) -> [CGRect] {
        let cells = Set(drawing.strokes.compactMap { stroke -> Cell? in
            let r = stroke.renderBounds
            guard r.midX.isFinite, r.midY.isFinite, abs(r.midX) < 1e9, abs(r.midY) < 1e9 else { return nil }
            return Cell(x: Int(floor(r.midX / 800)), y: Int(floor(r.midY / 480)))
        })
        return cells.map { CGRect(x: $0.x * 800, y: $0.y * 480, width: 800, height: 480) }
            .sorted { $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY }
    }
    private struct Cell: Hashable { let x: Int, y: Int }

    private static func recognizeInk(_ drawing: PKDrawing) throws -> [Entry] {
        var entries: [Entry] = []
        for cell in inkTiles(drawing) {
            try Task.checkCancellation()
            try autoreleasepool {
                let tile = cell.insetBy(dx: -50, dy: -40)
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true
                format.scale = 2
                let image = UIGraphicsImageRenderer(size: tile.size, format: format).image { context in
                    context.cgContext.setFillColor(UIColor.white.cgColor)
                    context.cgContext.fill(CGRect(origin: .zero, size: tile.size))
                    drawing.image(from: tile, scale: 2).draw(at: .zero)
                }
                if let bitmap = image.cgImage {
                    entries += try recognize(bitmap, frame: tile).filter { cell.contains($0.point) }
                }
            }
        }
        return entries
    }

    private static func recognize(_ image: CGImage, frame: CGRect) throws -> [Entry] {
        try Task.checkCancellation()
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        else { throw CancellationError() }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        let preferred = ["zh-Hans", "zh-Hant", "en-US"].filter { supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        request.preferBackgroundProcessing = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let match = observation.topCandidates(1).first, !match.string.isEmpty else { return nil }
            let box = observation.boundingBox
            let point = CGPoint(x: frame.minX + box.midX * frame.width,
                                y: frame.maxY - box.midY * frame.height)
            return Entry(text: match.string, label: searchText("手写"), point: point)
        }
    }
}
