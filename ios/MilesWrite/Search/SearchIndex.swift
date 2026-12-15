import Foundation
import PencilKit
import CryptoKit
import PDFKit
import Vision

/// Recording cues use fractional seconds and a transcript tab, never a document page.
struct RecordingLocation: Codable, Equatable {
    let time: Double
    let summary: Bool
}

struct SearchHit: Identifiable {
    let id = UUID()
    let book: Notebook
    let snippet: String
    let label: String
    let point: CGPoint
    let block: String?
    let page: Int?
    var approximate = false
    var relevance: Double?
    var bounds: CGRect?
    var recording: RecordingLocation?

    /// Exact results from a later book can displace an earlier approximate hit.
    static func ranked(_ existing: [SearchHit], adding batch: [SearchHit], limit: Int) -> [SearchHit] {
        let all = existing + batch
        let primary = all.filter { !$0.approximate }
        let fuzzy = all.filter { $0.approximate && $0.relevance == nil }
        let related = all.filter { $0.relevance != nil }.sorted { ($0.relevance ?? 0) > ($1.relevance ?? 0) }
        return Array((primary + fuzzy + related).prefix(limit))
    }
}

/// One serial worker limits decoded documents and Vision requests to a single board at a time.
/// Keys include file identity because an autosave atomically replaces the previous file.
actor BoardSearchIndex {
    static let shared = BoardSearchIndex()
    static let resultLimit = 100
    struct Entry: Codable, Equatable {
        let text: String, label: String
        let point: CGPoint
        var block: String?
        var page: Int?
        var localRecording: Bool?
        var recording: RecordingLocation?
        var alternatives: [String] = []
        var bounds: CGRect?
    }
    private var semantic: SemanticSearch?
    func clearRelated() { semantic = nil }
    private var index: SearchStore?
    private var epoch = 0
    private var store: SearchStore {
        get throws {
            if let index { return index }
            let result = try SearchStore()
            index = result
            return result
        }
    }
    private var engine: PaddleSearch?
    private var preparation = 0
    func retireEngine() {
        grouping = nil
        preparation += 1
        engine = nil
    }

    func closeWorkspace() {
        epoch += 1
        grouping = nil
        semantic = nil
        index = nil
    }

    func prepare(_ model: SearchModel, progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        try SearchModel.checkPower()
        if model == .vision {
            engine = nil
            return
        }
        if engine?.model == model, engine?.matchesPreference == true { return }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let attempt = preparation
        engine = nil
        try await SearchAsset.download(model, progress: progress)
        try SearchModel.checkPower()
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        guard preparation == attempt else { throw CancellationError() }
        progress(SearchTransfer(phase: .loading))
        engine = try PaddleSearch(model)
    }

    /// Chat can reuse locally installed image recognition, but never downloads it.
    func prepareForTutor() async throws {
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let model = SearchModel.initial
        try SearchModel.checkPower()
        if engine?.model == model, engine?.matchesPreference == true { return }
        let files = SearchAsset.suite(model)
        guard !files.isEmpty, try files.allSatisfy({ try $0.verified($0.url) }) else { return }
        try Task.checkCancellation()
        engine = try PaddleSearch(model)
    }

    func removeModels() throws {
        try disable()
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

    func transcribe(_ drawing: PKDrawing, rect: CGRect) async throws -> String {
        try SearchModel.checkPower()
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let selected = Self.selection(drawing, rect: rect)
        guard !selected.strokes.isEmpty else { return "" }
        if #available(iOS 27.0, *) {
            let recognizer = PKStrokeRecognizer()
            await recognizer.updateDrawing(selected)
            if let text = await recognizer.recognizedText(), !text.isEmpty { return text }
        }
        return try await recognizeInk(selected).map(\.text).joined(separator: "\n")
    }

    // Keep the old per-workspace deletion action for upgrades. Never sample new strokes.
    func resetCorrections(workspace: String) throws {
        let id = SearchStore.hash(Data(workspace.utf8))
        let folder = URL.applicationSupportDirectory.appending(path: "LocalInkHints")
        for suffix in [".json", ".motion"] {
            let file = folder.appending(path: id + suffix)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }

    private var warming = Set<String>()
    func warm(_ book: Notebook, intake: (scope: String, since: Date)? = nil) async {
        do {
            try SearchModel.checkPower()
            try await LocalWorkScheduler.shared.checkpoint(.indexing)
            // Share one immutable decode across text and ink, but never
            // stamp an older scene with a newer revision after an await.
            guard !book.archived else { return }
            let initial = try revision(book, ink: false)
            let request = key(book, ink: true) + ":" + initial + ":" + String(preparation) + ":" + String(epoch)
            guard warming.insert(request).inserted else { return }
            defer { warming.remove(request) }
            if try store.center(key(book, ink: false), revision: initial) != nil {
                try await update(book, ink: true, background: true, intake: intake)
                return
            }
            let snapshot = (version: initial, board: try book.store.load())
            try await update(book, ink: false, background: true, snapshot: snapshot)
            try await update(book, ink: true, background: true, snapshot: snapshot, intake: intake)
        } catch {
            // A missed prefetch is retried on demand with visible error handling.
        }
    }

    func disable() throws {
        preparation += 1
        engine = nil
        try clearIndex()
    }

    func clearIndex() throws {
        epoch += 1
        grouping = nil
        semantic = nil
        index = nil
        let folder = SearchStore.folder
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func scope(_ book: Notebook) -> String {
        // The iOS app container UUID can change on upgrade.
        let root = URL.applicationSupportDirectory.standardizedFileURL.path
        let path = book.directory.standardizedFileURL.path
        let relative = path == root || path.hasPrefix(root + "/") ? String(path.dropFirst(root.count)) : path
        return SearchStore.hash(Data(relative.utf8))
    }

    private func key(_ book: Notebook, ink: Bool) -> String {
        scope(book) + ":" + book.id.uuidString + (ink ? ":ink" : ":text")
    }

    func prune(_ books: [Notebook], includeInk: Bool) throws {
        guard let first = books.first else { return }
        let active = books.filter { !$0.archived && $0.directory == first.directory }
        let keys = active.flatMap { book in
            includeInk ? [key(book, ink: false), key(book, ink: true)] : [key(book, ink: false)]
        }
        try store.prune(scope: scope(first), keeping: Set(keys))
    }

    private func revision(_ book: Notebook, ink: Bool) throws -> String {
        let path = book.store.url.path
        var stamp = "empty"
        if FileManager.default.fileExists(atPath: path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            stamp = "\(inode)-\(date)-\(attrs[.size] ?? 0)"
        }
        stamp += book.store.journalStamp
        if ink { stamp += "-\(inkVersion)-\(engine?.model.rawValue ?? "none")" }
        if !ink { stamp += "-cue-v2" }
        return stamp + Locale.preferredLanguages.joined(separator: ",")
    }

    private var inkVersion: String {
        if #available(iOS 27.0, *) { return "pk-\(PKStrokeRecognizer.recognitionVersion)" }
        return "vision-black-\(VNRecognizeTextRequest.defaultRevision)"
    }

    func rebuild(_ book: Notebook) async throws {
        guard !book.archived else { return }
        for ink in [false,true] { _ = try await update(book, ink: ink, refresh: true) }
    }

    @discardableResult
    func update(_ book: Notebook, ink: Bool, refresh: Bool = false, background: Bool = false,
                snapshot: (version: String, board: Board)? = nil, intake: (scope: String, since: Date)? = nil) async throws -> CGPoint {
        try Task.checkCancellation()
        guard !book.archived else { throw CancellationError() }
        let generation = epoch
        let modelGeneration = preparation
        if ink { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
        let id = key(book, ink: ink)
        let version = try revision(book, ink: ink)
        if !refresh, let cached = try store.center(id, revision: version) { return cached }
        if let snapshot, try revision(book, ink: false) != snapshot.version { throw SearchModelError.changed }
        let board = try snapshot?.board ?? book.store.load()
        let interval = BoardSignposts.begin("Index update")
        defer { BoardSignposts.end("Index update", interval) }
        var parts = Parts(previous: refresh ? [] : try store.fingerprints(id), since: intake?.since)
        if ink {
            try await recognizeBoard(board, key: refresh ? nil : id, into: &parts)
        } else {
            for (index, item) in board.blocks.enumerated() {
                try Task.checkCancellation()
                if background && (index.isMultiple(of: 16) || item.data != nil) {
                    try await LocalWorkScheduler.shared.checkpoint(.indexing)
                }
                // Avoid parsing untouched PDF and Office files on a handwriting save.
                var content = item
                content.recording?.clips = []
                content.recording?.ink = [:]
                content.recording?.peaks = []
                content.pageInk = nil
                content.documentInk = nil
                let hash = SearchStore.hash(try PropertyListEncoder().encode(content))
                // Refresh legacy time-as-page entries while reusing PDF and Office parts.
                let tag = item.kind == .recording ? "cue-v2-\(Locale.preferredLanguages.first ?? "")-" + hash : hash
                if !parts.reuse(tag) { parts.changes[tag] = try Self.entries(Board(blocks: [item])) }
            }
        }
        if background { try await LocalWorkScheduler.shared.checkpoint(.indexing) }
        try Task.checkCancellation()
        guard generation == epoch, !ink || modelGeneration == preparation else { throw CancellationError() }
        guard try revision(book, ink: ink) == version else { throw SearchModelError.changed }
        if !refresh, let cached = try store.center(id, revision: version) { return cached }
        try store.commit(id, revision: version, center: board.center, keep: parts.keep, changes: parts.changes)
        if let intake, !parts.newRows.isEmpty, QuestionIntake.enabled(intake.scope) {
            for line in parts.newRows {
                try Task.checkCancellation()
                guard QuestionIntake.enabled(intake.scope) else { break }
                let events = line.entries.flatMap { row -> [QuestionEvent] in
                    let source = QuestionSource(book: book.id, block: row.block, page: row.page, bounds: row.bounds)
                    return QuestionIntake.fromText(row.text, source: source, uncertain: true)
                }
                guard !events.isEmpty else { continue }
                let image = QuestionIntake.inkPicture(line.ink)
                try await TutorMistakeStore.shared.collect(events, scope: intake.scope, pictures: image.map { [$0] } ?? [])
            }
        }
        return board.center
    }

    func search(_ book: Notebook, query: String, recognize: Bool, limit: Int, includeRecordings: Bool = true) async throws -> [SearchHit] {
        guard !book.archived, limit > 0, !query.isEmpty else { return [] }
        let center = try await update(book, ink: recognize)
        var hits = [SearchHit](), similar = [SearchHit]()
        if !recognize && Self.fold(book.name).contains(query) {
            hits.append(SearchHit(book: book, snippet: book.name, label: searchText("画板"), point: center, block: nil, page: nil))
        }
        try store.candidates(key(book, ink: recognize), query: query, fuzzy: recognize) { rows in
            for row in rows {
                if !includeRecordings && row.localRecording == true { continue }
                guard hits.count < limit else { return false }
                if let snippet = Self.excerpt(row.text, matching: query) {
                    hits.append(SearchHit(book: book, snippet: snippet, label: row.label, point: row.point,
                                          block: row.block, page: row.page, bounds: row.bounds, recording: row.recording))
                } else if recognize, similar.count < limit,
                          row.alternatives.contains(where: { Self.fold($0).contains(query) }) || Self.near(Self.fold(row.text), query) {
                    similar.append(SearchHit(book: book, snippet: String(row.text.prefix(128)), label: row.label,
                                             point: row.point, block: row.block, page: row.page, approximate: true, bounds: row.bounds, recording: row.recording))
                }
            }
            return hits.count < limit
        }
        hits.append(contentsOf: similar.prefix(limit - hits.count))
        return hits
    }

    // Foreground search includes recordings. Tutor search excludes them before ranking.
    func related(_ book: Notebook, query: String, ink: Bool, includeRecordings: Bool = true) async throws -> [SearchHit] {
        guard !book.archived, query.count >= 2 else { return [] }
        let generation = epoch
        let indexKey = key(book, ink: ink)
        let stamp = try revision(book, ink: ink)
        guard try store.center(indexKey, revision: stamp) != nil else { return [] }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        guard generation == epoch else { throw CancellationError() }
        let engine = semantic ?? SemanticSearch()
        semantic = engine
        let passages = try store.passages(indexKey, excluding: Self.fold(query), recordings: includeRecordings).filter {
            includeRecordings || ($0.localRecording != true && $0.recording == nil)
        }
        let found = try await engine.ranked(passages, query: query,
            scope: indexKey + ":" + stamp + (includeRecordings ? ":all" : ":tutor"))
        guard generation == epoch, semantic === engine, try revision(book, ink: ink) == stamp else {
            throw CancellationError()
        }
        return found.map { row, score in
            SearchHit(book: book, snippet: String(row.text.prefix(128)), label: row.label,
                      point: row.point, block: row.block, page: row.page, approximate: true,
                      relevance: score, bounds: row.bounds, recording: row.recording)
        }
    }

    /// Refine a line hit only when opened. Keep the query path free of PencilKit calls.
    @available(iOS 27.0, *)
    static func refine(_ hit: SearchHit, query: String) async -> CGRect? {
        guard hit.block == nil, let rect = hit.bounds, let board = try? hit.book.store.load() else { return nil }
        let recognizer = PKStrokeRecognizer()
        await recognizer.updateDrawing(selection(board.drawing, rect: rect.insetBy(dx: -2, dy: -2)))
        return await recognizer.search(query).first?.bounds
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
            func add(_ value: String, _ label: String, _ page: Int? = nil, recording: RecordingLocation? = nil) {
                if !value.isEmpty {
                    output.append(Entry(text: value, label: label, point: center, block: item.id, page: page,
                                        localRecording: item.kind == .recording ? true : nil, recording: recording))
                }
            }
            add(item.title, searchText("名称"))
            for (number, note) in item.notes.sorted(by: { $0.key < $1.key }) {
                if (0..<100000).contains(number) { add(note, searchText("笔记"), number) }
            }
            switch item.kind {
            case .recording:
                if let audio = item.recording {
                    let transcript = searchText("录音文稿")
                    let summary = searchText("录音重点")
                    for cue in audio.transcript {
                        add(cue.display, transcript, recording: RecordingLocation(time: cue.time, summary: false))
                    }
                    for cue in audio.summary {
                        add(cue.display, summary, recording: RecordingLocation(time: cue.time, summary: true))
                    }
                }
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

    struct Line {
        var bounds: CGRect
        var strokes: [PKStroke]
        var last: TimeInterval
        var digest: String?
    }

    // Keep at most one bounded, workspace-scoped grouping in insertion order.
    // Only a verified append can extend it. New strokes may still join ANY
    // previous line, invalidating its digest before the recognition lookup.
    private struct Grouping {
        let key: String
        let drawing: PKDrawing
        let rows: [Line]
        let points: Int
    }
    private var grouping: Grouping?

    // A PKDrawing archive contains document identity and is not a stable
    // fingerprint for the same line. Hash geometry and the visible ink.
    private static func lineDigest(_ strokes: [PKStroke]) -> String {
        var buffer = Data()
        func add(_ value: Double) {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { buffer.append(contentsOf: $0) }
        }
        for stroke in strokes {
            buffer.append(contentsOf: String(describing: stroke.ink.inkType).utf8)
            buffer.append(0)
            let t = stroke.transform
            for n in [t.a, t.b, t.c, t.d, t.tx, t.ty] { add(Double(n)) }
            add(Double(stroke.randomSeed))
            add(stroke.path.creationDate.timeIntervalSinceReferenceDate)
            add(Double(stroke.path.count))
            for point in stroke.path {
                add(Double(point.location.x))
                add(Double(point.location.y))
                add(Double(point.size.width))
                add(Double(point.size.height))
                add(Double(point.opacity))
                add(Double(point.force))
                add(Double(point.azimuth))
                add(Double(point.altitude))
                add(point.timeOffset)
            }
            let spans = stroke.mask == nil ? [] : stroke.maskedPathRanges
            add(Double(spans.count))
            for span in spans {
                add(Double(span.lowerBound))
                add(Double(span.upperBound))
            }
        }
        return SearchStore.hash(buffer)
    }

    func lines(_ drawing: PKDrawing, key: String?) async throws -> [Line] {
        let generation = epoch, model = preparation
        let strokes = drawing.strokes
        var rows = [Line]()
        var offset = 0, points = 0
        if let key, let prior = grouping, prior.key == key, BoardStore.hasPrefix(strokes, prior.drawing) {
            rows = prior.rows
            offset = prior.drawing.strokes.count
            points = prior.points
        }
        for index in offset..<strokes.count {
            let stroke = strokes[index]
            points += stroke.path.count
            if index.isMultiple(of: 64) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
            try SearchModel.checkPower()
            let b = stroke.renderBounds
            guard b.midX.isFinite, b.midY.isFinite, b.width > 0, b.height > 0 else { continue }
            let time = stroke.path.creationDate.timeIntervalSinceReferenceDate
            let last = time + (stroke.path.last?.timeOffset ?? 0)
            var best: Int?, cost = CGFloat.infinity
            for i in rows.indices.reversed() {
                let a = rows[i].bounds, h = max(a.height, b.height)
                let gap = max(0, b.minX - a.maxX, a.minX - b.maxX)
                let dy = abs(b.midY - a.midY)
                let recent = abs(time - rows[i].last) < 1.3
                // Two horizontal bars of an equals sign or 二 can be only a
                // pen width high. Use their common width to join that pair.
                let bars = recent && gap == 0 && dy < min(a.width, b.width) * 0.75
                    && a.width > a.height && b.width > b.height && a.width < b.width * 2
                if !bars && (dy > h * 0.53 || gap > h * (recent ? 1.1 : 0.52)) { continue }
                if !bars && a.union(b).width > h * 18 { continue }
                let score = (dy + gap) / h + (recent ? 0 : 0.12)
                if score < cost { best = i; cost = score }
                if score < 0.1 { break }
            }
            if let i = best {
                rows[i].bounds = rows[i].bounds.union(b)
                rows[i].strokes.append(stroke)
                rows[i].last = last
                rows[i].digest = nil
            } else {
                rows.append(Line(bounds: b, strokes: [stroke], last: last))
            }
        }
        for index in rows.indices where rows[index].digest == nil {
            if index.isMultiple(of: 32) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
            try Task.checkCancellation()
            rows[index].digest = Self.lineDigest(rows[index].strokes)
        }
        if let key, generation == epoch, model == preparation {
            grouping = strokes.count <= 8192 && points <= 120_000
                ? Grouping(key: key, drawing: drawing, rows: rows, points: points) : nil
        }
        // Partition rows into horizontal bands before ordering expressions
        // inside a band from left to right (ascenders may differ).
        let sorted = rows.sorted { $0.bounds.midY < $1.bounds.midY }
        var ordered = [Line](), band = [Line]()
        for row in sorted {
            if let anchor = band.first,
               row.bounds.midY - anchor.bounds.midY > 0.45 * max(anchor.bounds.height, row.bounds.height) {
                ordered += band.sorted { $0.bounds.minX < $1.bounds.minX }
                band.removeAll(keepingCapacity: true)
            }
            band.append(row)
        }
        return ordered + band.sorted { $0.bounds.minX < $1.bounds.minX }
    }

    private struct Parts {
        let previous: Set<String>
        var since: Date?
        var newRows = [(entries: [Entry], ink: PKDrawing)]()
        var keep = Set<String>()
        var changes = [String: [Entry]]()
        mutating func reuse(_ id: String) -> Bool {
            if previous.contains(id) { keep.insert(id); return true }
            return changes[id] != nil
        }
    }

    private func handwriting(_ drawing: PKDrawing, key: String? = nil, block: BoardBlock? = nil, page: Int? = nil,
                             into parts: inout Parts) async throws {
        let version = inkVersion + Locale.preferredLanguages.joined(separator: ",")
        for row in try await lines(drawing, key: key) {
            try await LocalWorkScheduler.shared.checkpoint(.recognition)
            try SearchModel.checkPower()
            guard let digest = row.digest else { throw SearchModelError.changed }
            let id = "\(version):\(block?.id ?? ""):\(page ?? -1):\(String(describing: block?.frame)):" +
                digest
            if parts.reuse(id) { continue }
            let line = PKDrawing(strokes: row.strokes)
            let frame = block?.frame ?? row.bounds
            let point = CGPoint(x: frame.midX, y: frame.midY)
            var results = [Entry]()
            if #available(iOS 27.0, *) {
                let reader = PKStrokeRecognizer()
                await reader.updateDrawing(line)
                if let text = await reader.recognizedText(), !text.isEmpty {
                    let variants = await reader.indexableContent
                    results = [Entry(text: text, label: searchText("手写"), point: point,
                                     alternatives: variants.map { [$0] } ?? [], bounds: row.bounds)]
                }
            }
            if results.isEmpty { results = try await recognizeInk(line) }
            if let block {
                results = results.map { Entry(text: $0.text, label: searchText("手写批注"), point: point,
                                             block: block.id, page: page, alternatives: $0.alternatives) }
            }
            // Only consume fresh local handwriting. A cold index must never
            // import a user's old notebook as a side effect of a new stroke.
            if let since = parts.since, row.strokes.allSatisfy({ $0.path.creationDate >= since }) {
                parts.newRows.append((results, line))
            }
            parts.changes[id] = results
            await Task.yield()
        }
    }

    private func recognizeBoard(_ board: Board, key: String?, into parts: inout Parts) async throws {
        try await handwriting(board.drawing, key: key, into: &parts)
        for item in board.blocks {
            try await LocalWorkScheduler.shared.checkpoint(.recognition)
            try SearchModel.checkPower()
            if let annotations = item.markupInk {
                for (page, bytes) in annotations where (0..<1000).contains(page) {
                    guard let drawing = try? PKDrawing(data: bytes) else { continue }
                    try await handwriting(drawing, block: item, page: page, into: &parts)
                }
            }
            guard let engine, item.kind == .image || item.kind == .pdf, let data = item.data else { continue }
            let key = "\(engine.model.rawValue):\(item.id):\(item.frame):" + SearchStore.hash(data)
            if parts.reuse(key) { continue }
            var rows = [Entry]()
            if item.kind == .image {
                if let image = autoreleasepool(invoking: { Documents.thumbnail(data, maxPixel: 1800)?.cgImage }) {
                    rows = try await engine.scan(image, frame: item.frame).map {
                        Entry(text: $0.text, label: searchText("图片"), point: $0.point, block: item.id, alternatives: $0.alternatives)
                    }
                }
            } else if let pdf = try? Documents.document(data) {
                for pageIndex in 0..<pdf.pageCount {
                    try await LocalWorkScheduler.shared.checkpoint(.recognition)
                    try SearchModel.checkPower()
                    let image: CGImage? = autoreleasepool {
                        guard let page = pdf.page(at: pageIndex),
                              page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
                        return page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox).cgImage
                    }
                    if let image {
                        for result in try await engine.scan(image, frame: item.frame) {
                            rows.append(Entry(text: result.text, label: searchText("扫描件"),
                                              point: CGPoint(x: item.frame.midX, y: item.frame.midY), block: item.id,
                                              page: pageIndex, alternatives: result.alternatives))
                        }
                    }
                    await Task.yield()
                }
            }
            parts.changes[key] = rows
        }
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

    private func recognizeInk(_ drawing: PKDrawing) async throws -> [Entry] {
        var entries: [Entry] = []
        for cell in Self.inkTiles(drawing) {
            try await LocalWorkScheduler.shared.checkpoint(.recognition)
            try autoreleasepool {
                let tile = cell.insetBy(dx: -50, dy: -40)
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true
                format.scale = 2
                let image = UIGraphicsImageRenderer(size: tile.size, format: format).image { context in
                    context.cgContext.setFillColor(UIColor.white.cgColor)
                    context.cgContext.fill(CGRect(origin: .zero, size: tile.size))
                    let ink = drawing.image(from: tile, scale: 2)
                    context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
                    ink.draw(at: .zero)
                    context.cgContext.setBlendMode(.sourceIn)
                    context.cgContext.setFillColor(UIColor.black.cgColor)
                    context.cgContext.fill(CGRect(origin: .zero, size: tile.size))
                    context.cgContext.endTransparencyLayer()
                }
                if let bitmap = image.cgImage {
                    entries += try Self.recognize(bitmap, frame: tile).filter { cell.contains($0.point) }
                }
            }
        }
        return entries
    }

    static func tutorText(_ image: CGImage) throws -> String {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return try recognize(image, frame: bounds).map(\.text).joined(separator: " ")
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
            return Entry(text: match.string, label: searchText("手写"), point: point,
                         alternatives: observation.topCandidates(3).dropFirst().map(\.string),
                         bounds: CGRect(x: frame.minX + box.minX * frame.width, y: frame.maxY - box.maxY * frame.height,
                                        width: box.width * frame.width, height: box.height * frame.height))
        }
    }
}
