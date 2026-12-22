import CryptoKit
import Foundation
import PDFKit
import UIKit

/// The directory is scoped to the open board. Search runs on the device.
/// The model sees transient references and page hints, never a storage key or an index.
enum TutorSources {
    // Unknown viewport means there is no safe way to exclude any of its PDF blocks.
    static func permitsCanvasCapture(_ blocks: [BoardBlock], in viewport: CGRect?) -> Bool {
        !blocks.contains { block in
            block.kind == .pdf && (viewport.map { $0.intersects(block.canvasBounds) } ?? true) &&
                (try? Documents.extractionPDF(block.data)) == nil
        }
    }

    static func displayName(_ item: BoardBlock) -> String {
        if !item.title.tutorTrim.isEmpty && TutorWorkspace.safe(item.title) { return item.title.tutorLimit(255) }
        if item.kind == .text { return String(localized: "文字") }
        return item.kind.rawValue
    }

    static func catalog(_ blocks: [BoardBlock], question: String, selected: String?, video: BoardBlock?,
                        visible: CGRect? = nil) -> [BoardBlock] {
        guard !blocks.isEmpty else { return [] }
        let terms = TutorWorkspace.terms(question)
        let wanted = format(in: question)
        var ranked = [(index: Int, score: Int)]()
        for (index, item) in blocks.enumerated() {
            // Reading the directory must not parse unrelated documents or text bodies.
            let name = BoardSearchIndex.fold(item.title.tutorLimit(255))
            var score = item.id == selected ? 100 : 0
            if TutorWorkspace.mentions(item.title, in: question) { score += 80 }
            if item.kind == wanted { score += 20 }
            if item.isVisible(in: visible) { score += 2 }
            for term in terms where name.contains(term) { score += 4 }
            ranked.append((index, score))
        }
        ranked.sort { a, b in a.score == b.score ? a.index > b.index : a.score > b.score }
        // TutorCatalog keeps its public initializer's newest-first convention.
        return ranked.reversed().map { blocks[$0.index] }
    }

    private static func format(in request: String) -> BlockKind? {
        let formats: [(BlockKind, [String])] = [
            (.pdf, ["PDF"]), (.word, ["Word", "docx"]),
            (.epub, ["epub", "电子书", "電子書"]),
            (.presentation, ["PPT", "课件", "課件", "幻灯片", "投影片", "slide"])
        ]
        let matches = formats.filter { entry in entry.1.contains { request.localizedStandardContains($0) } }
        return matches.count == 1 ? matches.first?.0 : nil
    }

    private static func ordinal(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        var value = 0, preceding: Int?, lastUnit = 10000
        for ch in s {
            if let unit = units[ch] {
                guard unit < lastUnit else { return nil }
                value += (preceding ?? 1) * unit
                preceding = nil
                lastUnit = unit
            } else if let number = ch == "两" || ch == "兩" ? 2 : ch.wholeNumberValue {
                preceding = (preceding ?? 0) * 10 + number
            } else { return nil }
        }
        return value + (preceding ?? 0)
    }

    // Positive page references only. A number in a question, year or equation is not a page.
    static func requestedPages(_ question: String) -> [Int] {
        let text = question.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
        let number = #"([0-9]{1,6}|[一二两兩三四五六七八九十百千零〇]{1,10})"#
        let separator = #"\s*(?:和|及|、|,|，|与|與|and|[-–~到至])\s*"#
        let chinese = #"第\s*"# + number + "(?:" + separator + #"(?:第\s*)?"# + number + #")*\s*[页頁]"#
        let english = #"(?:(?<![a-z])(?:pages?|pp?\.?|slides?)\s*#?|#)\s*"# + number + "(?:" + separator + "#?" + number + ")*"
        guard let regex = try? NSRegularExpression(pattern: chinese + "|" + english, options: [.caseInsensitive]),
              let numerals = try? NSRegularExpression(pattern: number) else { return [] }
        var pages = [Int]()
        var seen = Set<Int>()
        for match in regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
            var previous: (value: Int, end: Int)?
            for digit in numerals.matches(in: text, range: match.range) {
                guard let value = ordinal((text as NSString).substring(with: digit.range)), value > 0 else { continue }
                if let last = previous, max(value, last.value) <= 100_000 {
                    let gap = NSRange(location: last.end, length: digit.range.location - last.end)
                    let middle = (text as NSString).substring(with: gap)
                    if middle.contains(where: { "-–~到至".contains($0) }) {
                        for n in stride(from: last.value, to: value, by: value > last.value ? 1 : -1) {
                            if seen.insert(n).inserted { pages.append(n) }
                        }
                    }
                }
                if seen.insert(value).inserted { pages.append(value) }
                previous = (value, NSMaxRange(digit.range))
            }
        }
        return pages
    }

    // A bounded fingerprint, not the PDF or an authority to read/write it.
    struct PDFOriginBytes: Equatable, Sendable {
        let count: Int
        let digest: [UInt8]

        init(_ bytes: Data) {
            count = bytes.count
            digest = Array(SHA256.hash(data: bytes))
        }
    }

    struct PDFLeaf: Equatable {
        struct OriginIdentity: Equatable, Sendable {
            let blockID: String
            let physicalPage: Int
            let original: PDFOriginBytes
            let pageInk: PDFOriginBytes?
        }

        let document: BoardBlock
        let page: Int

        @MainActor
        func originIdentity() async throws -> OriginIdentity? {
            // Keep the optional local proof within the native placement preview's
            // original-PDF size ceiling. A larger PDF can still be answered normally.
            let maxProofBytes = 16 * 1024 * 1024
            guard document.kind == .pdf, page > 0, let bytes = document.data,
                  (1...maxProofBytes).contains(bytes.count) else { return nil }
            let blockID = document.id
            let physicalPage = page - 1
            let ink = document.pageInk?[physicalPage]
            guard (ink?.count ?? 0) <= maxProofBytes - bytes.count else { return nil }
            let hash = Task.detached(priority: .userInitiated) { () throws -> OriginIdentity in
                try Task.checkCancellation()
                let identity = OriginIdentity(blockID: blockID, physicalPage: physicalPage,
                                              original: PDFOriginBytes(bytes), pageInk: ink.map { PDFOriginBytes($0) })
                try Task.checkCancellation()
                return identity
            }
            return try await withTaskCancellationHandler(operation: {
                let identity = try await hash.value
                try Task.checkCancellation()
                return identity
            }, onCancel: { hash.cancel() })
        }

        private struct ArchiveStamp: Sendable {
            let turnID: UUID
            let question: PDFOriginBytes
            let answer: PDFOriginBytes
            let label: PDFOriginBytes
            let providerID: String?
            let isEdit: Bool?
            let excludeFromPractice: Bool?
        }

        // TutorArchive.store intentionally reuses an existing turn file for its ID.
        // This confirms matching stored content, not that a new per-turn file was created.
        @MainActor
        static func archiveContains(_ expected: TutorTurn, source: OriginIdentity, at archive: URL) async -> Bool {
            guard !Task.isCancelled, let reference = expected.references?.first, expected.references?.count == 1,
                  reference.blockID == source.blockID, reference.page == source.physicalPage,
                  reference.seconds == nil, expected.isEdit != true else { return false }
            let stamp = ArchiveStamp(turnID: expected.id, question: PDFOriginBytes(Data(expected.question.utf8)),
                                    answer: PDFOriginBytes(Data(expected.answer.utf8)), label: PDFOriginBytes(Data(reference.label.utf8)),
                                    providerID: expected.providerID, isEdit: expected.isEdit, excludeFromPractice: expected.excludeFromPractice)
            let path = TutorArchive.file(archive, expected.id)
            let read = Task.detached(priority: .userInitiated) {
                matchingStoredTurn(stamp, source: source, path: path)
            }
            return await withTaskCancellationHandler(operation: {
                let matches = await read.value
                return matches && !Task.isCancelled
            }, onCancel: { read.cancel() })
        }

        private static func matchingStoredTurn(_ stamp: ArchiveStamp, source: OriginIdentity, path: URL) -> Bool {
            let maxBytes = 512 * 1024
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
            guard !Task.isCancelled, let resource = try? path.resourceValues(forKeys: keys),
                  resource.isRegularFile == true, resource.isSymbolicLink == false,
                  let size = resource.fileSize, (1...maxBytes).contains(size),
                  let handle = try? FileHandle(forReadingFrom: path) else { return false }
            defer { try? handle.close() }
            guard let file = try? handle.read(upToCount: maxBytes + 1), file.count == size,
                  !Task.isCancelled, let saved = try? PropertyListDecoder().decode(TutorTurn.self, from: file),
                  saved.id == stamp.turnID,
                  PDFOriginBytes(Data(saved.answer.utf8)) == stamp.answer,
                  PDFOriginBytes(Data(saved.question.utf8)) == stamp.question,
                  saved.providerID == stamp.providerID,
                  saved.sources.isEmpty, saved.snippets == nil, saved.output == nil, saved.nativeSteps == nil,
                  saved.publicEvidence == nil, saved.isEdit == stamp.isEdit,
                  saved.excludeFromPractice == stamp.excludeFromPractice,
                  let references = saved.references, references.count == 1,
                  references[0].blockID == source.blockID, references[0].page == source.physicalPage,
                  references[0].seconds == nil,
                  PDFOriginBytes(Data(references[0].label.utf8)) == stamp.label else { return false }
            return !Task.isCancelled
        }

        func isCurrent(in blocks: [BoardBlock]) -> Bool {
            guard document.kind == .pdf, page > 0 else { return false }
            let matches = blocks.filter { $0.id == document.id }
            return matches.count == 1 && matches.first == document
        }

        var caption: String {
            let title = TutorSources.displayName(document)
            return String(localized: "\(title) · PDF 第 \(page) 页", table: "TutorSinglePDF")
        }
    }

    struct PDFLeafPreview: Equatable {
        let leaf: PDFLeaf
        let image: String

        private init(leaf: PDFLeaf, image: String) {
            self.leaf = leaf
            self.image = image
        }

        @MainActor
        static func prepare(_ leaf: PDFLeaf, current: @MainActor () -> Bool) async throws -> Self {
            guard current() else { throw TutorError(String(localized: "选中的 PDF 或问答范围已改变，请重新选页。", table: "TutorSinglePDF")) }
            let detail = try await TutorSources.preparedPage(leaf.document, page: leaf.page)
            try Task.checkCancellation()
            guard current() else { throw TutorError(String(localized: "选中的 PDF 或问答范围已改变，请重新选页。", table: "TutorSinglePDF")) }
            return Self(leaf: leaf, image: detail.image)
        }

        // Construct from an allowlist: never merge a normal composer request into this body.
        func body(question: String, language: String) throws -> TutorJSON {
            guard !question.tutorTrim.isEmpty, image.hasPrefix("data:image/jpeg;base64,") else { throw TutorError() }
            return ["question": question.tutorTrim.tutorLimit(2000), "language": language,
                    "nativeTutor": 2, "intent": "explain", "canvasActions": false,
                    "omitCapture": true, "pages": [image]]
        }
    }

    /// A single page, including only its own annotations. Rendering and JPEG encoding
    /// stay on the cooperative executor in the live asynchronous inspection path.
    static func pageDetail(_ item: BoardBlock, page: Int, imageBudget: Int? = nil) throws -> (text: String?, image: String) {
        try Task.checkCancellation()
        var copy = item
        copy.mode = "single"
        copy.page = page - 1
        var pdf: PDFDocument?
        var text: String?
        if item.kind == .pdf {
            let document = try Documents.extractionPDF(item.data)
            guard let selected = document.page(at: copy.page) else { throw DocumentError.pdf }
            if let content = selected.string?.tutorTrim, !content.isEmpty {
                guard TutorWorkspace.safe(content) else { throw TutorError("资料已改变，请重新提问") }
                text = content.tutorLimit(6000)
            }
            pdf = document
        }
        guard let image = Documents.preview(copy, maxSize: CGSize(width: 1200, height: 1200), cachedPDF: pdf)
        else { throw TutorError("这页没有可用预览", table: "Assistant") }
        try Task.checkCancellation()
        return (text, try Tutor.image(image, budget: imageBudget))
    }

    static func preparedPage(_ item: BoardBlock, page: Int, imageBudget: Int? = nil) async throws -> (text: String?, image: String) {
        try autoreleasepool { try pageDetail(item, page: page, imageBudget: imageBudget) }
    }

    static func target(in files: [BoardBlock], question: String, selected: String?) -> BoardBlock? {
        var documents = files.filter { $0.supportsMarkup }
        if let kind = format(in: question) { documents.removeAll { $0.kind != kind } }
        let named = documents.filter { TutorWorkspace.mentions($0.title, in: question) }
        if !named.isEmpty { documents = named }
        if documents.count == 1 { return documents.first }
        return documents.first { $0.id == selected }
    }
}

extension TutorCatalog {
    private func searchable(_ file: BoardBlock) -> Bool {
        file.supportsMarkup || (file.kind == .recording && allowedRecordings.contains(file.id)
                                  && file.recording?.transcript.isEmpty == false)
    }

    var canSearch: Bool {
        !searchExhausted && reads.count < limit && items.contains(where: searchable)
    }

    var searchContext: String { searches.suffix(2).map { $0.message }.joined(separator: "\n").tutorLimit(900) }

    /// Resolve unambiguous page requests on the device so the first round already has the right page.
    @MainActor
    mutating func prefetch(question: String, current: [BoardBlock]) async throws {
        let pages = TutorSources.requestedPages(question)
        if pages.isEmpty {
            try await readPhotos(current: current)
            return
        }
        guard reads.count < limit,
              !["不要", "不看", "别看", "別看", "不用", "除外", "跳过", "跳過", "exclude", "except", "do not", "don't", "skip"]
                .contains(where: { question.localizedStandardContains($0) }),
              let file = TutorSources.target(in: items, question: question, selected: selectedID),
              let index = items.firstIndex(where: { $0.id == file.id }) else { return }
        for page in pages where reads.count < limit {
            guard page <= Documents.pageCount(file) else {
                throw TutorError("指定的页码超出范围，请检查页码。", table: "Assistant")
            }
            try Task.checkCancellation()
            try await inspectRequested(["ref": index + 1, "page": page], current: current, allowedVideo: nil)
        }
    }

    /// Rank locally. Only short candidate clues leave the device during search.
    @MainActor
    mutating func searchRequested(_ value: TutorJSON, current: [BoardBlock]) async throws {
        let (ref, file) = try target(value, current: current)
        guard canSearch, searchable(file), let query = (value["query"] as? String)?.tutorTrim,
              !query.isEmpty, query.utf16.count <= 96, query.rangeOfCharacter(from: .controlCharacters) == nil, TutorWorkspace.safe(query) else {
            throw TutorError("无法检索这份资料，请检查授权或指定页码。", table: "Assistant")
        }
        let key = BoardSearchIndex.fold(query)
        let prefix = "ref=\(ref) "
        if searches.contains(where: { $0.ref == ref && $0.key == key }) {
            searchExhausted = true
            searches.append((ref, key, prefix + "Duplicate query. Use existing page candidates."))
            return
        }
        let results = try await TutorPageSearch.shared.run(file, query: query, recognize: recognize, semantic: semantic)
        try Task.checkCancellation()
        searches.append((ref, key, prefix + results))
    }
}

// Local to one search of one extraction-approved, immutable PDF. Do not keep PDFKit
// objects or share text between searches. Nil/over-budget entries re-read the whole page.
struct TutorPDFScanPlan {
    struct Page {
        let index: Int
        fileprivate let embedded: String?
        func embeddedText(orRead read: (Int) -> String?) -> String {
            embedded ?? read(index) ?? ""
        }
    }

    private(set) var pages = [Page]()
    private var remainingBytes = 64 * 1024

    mutating func append(_ index: Int, embedded: String?) {
        var saved: String?
        if let embedded {
            // Check only a bounded prefix; never retain or compare a truncated string.
            let limit = min(2 * 1024, remainingBytes)
            let bytes = embedded.utf8.prefix(limit + 1).count
            if bytes <= limit {
                saved = embedded
                remainingBytes -= bytes
            }
        }
        pages.append(Page(index: index, embedded: saved))
    }
}

private actor TutorPageSearch {
    static let shared = TutorPageSearch()
    private struct Hit {
        let score: Int
        let page: Int
        let text: String
    }

    // Manual, text-only lookups must still work on battery saver and while recording.
    private func yieldToInput() async throws {
        try Task.checkCancellation()
        do { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
        catch {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private struct Candidates {
        let phrase: String
        let words: Set<String>
        let semantic: Bool
        var matches = [Hit]()
        var passages = [BoardSearchIndex.Entry]()
        mutating func consider(_ original: String, page: Int, time: Double? = nil) {
            let text = original.tutorLimit(32_000)
            guard !text.isEmpty, TutorWorkspace.safe(text) else { return }
            let folded = BoardSearchIndex.fold(text)
            let exact = folded.contains(phrase)
            let found = words.filter { folded.contains($0) }
            guard exact || !found.isEmpty else {
                if semantic && time == nil && passages.count < 512 {
                    passages.append(.init(text: text.tutorLimit(180), label: "", point: .zero, page: page))
                }
                return
            }
            let score = (exact ? 100 : 0) + found.count
            guard matches.count < 4 || score > (matches.last?.score ?? 0) else { return }
            let term = exact ? phrase : (found.max { $0.count < $1.count } ?? phrase)
            let context = BoardSearchIndex.excerpt(text, matching: term) ?? text
            let clock = time.map { " @" + Recording.clock($0) } ?? ""
            matches.append(Hit(score: score, page: page, text: clock + " " + context.tutorLimit(56)))
            matches.sort { $0.score == $1.score ? $0.page < $1.page : $0.score > $1.score }
            if matches.count > 4 { matches.removeLast() }
        }
    }

    // PDFKit pages and thumbnails stay inside each synchronous borrow; only
    // text and flags leave it. The async scan still yields and checks power.
    private static func pageText(_ pdf: PDFDocument, index: Int, recognize: Bool) -> (text: String, embedded: String?, needsOCR: Bool)? {
        autoreleasepool {
            guard let page = pdf.page(at: index) else { return nil }
            let embedded = page.string
            let needsOCR = recognize && Documents.needsPDFPageOCR(page)
            return (embedded?.tutorTrim ?? "", needsOCR ? embedded : nil, needsOCR)
        }
    }

    private static func recognizedText(_ pdf: PDFDocument, index: Int) -> String? {
        autoreleasepool {
            guard let page = pdf.page(at: index),
                  let image = page.thumbnail(of: CGSize(width: 1000, height: 1320), for: .cropBox).cgImage else { return nil }
            return try? BoardSearchIndex.tutorText(image, separator: "\n")
        }
    }

    func run(_ file: BoardBlock, query: String, recognize: Bool, semantic: Bool) async throws -> String {
        let phrase = BoardSearchIndex.fold(query)
        let terms = TutorWorkspace.terms(query) + SemanticSearch.terms(query)
        let words = Set(terms.filter { $0 != phrase && $0.count >= 2 })
        var candidates = Candidates(phrase: phrase, words: words, semantic: semantic)
        var scanned = false
        switch file.kind {
        case .pdf:
            let pdf = try Documents.extractionPDF(file.data)
            var scans = TutorPDFScanPlan()
            for i in 0..<pdf.pageCount {
                if i.isMultiple(of: 16) { try await yieldToInput() }
                try Task.checkCancellation()
                guard let page = Self.pageText(pdf, index: i, recognize: recognize) else { continue }
                if !page.text.isEmpty { candidates.consider(page.text, page: i + 1) }
                if page.needsOCR { scans.append(i, embedded: page.embedded) }
                else if page.text.isEmpty { scanned = true }
            }
            // Native scanned pages have no text layer. Use installed Vision only with explicit
            // recognition permission, and stop early once there are enough matching pages.
            scanned = scanned || !scans.pages.isEmpty
            if recognize && !candidates.matches.contains(where: { $0.score >= 100 }) {
                for scan in scans.pages {
                    let i = scan.index
                    do { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
                    catch { try Task.checkCancellation(); break }
                    guard (try? SearchModel.checkPower()) != nil else { break }
                    if let text = Self.recognizedText(pdf, index: i) {
                        let embedded = BoardSearchIndex.fold(scan.embeddedText { pdf.page(at: $0)?.string })
                        let novel = text.components(separatedBy: .newlines).filter {
                            let line = BoardSearchIndex.fold($0)
                            return !line.isEmpty && !embedded.contains(line)
                        }.joined(separator: "\n")
                        candidates.consider(novel, page: i + 1)
                    }
                    if candidates.matches.filter({ $0.score >= 100 }).count >= 2 { break }
                }
            }
        case .recording:
            for (i, cue) in (file.recording?.transcript ?? []).enumerated() {
                if i.isMultiple(of: 128) { try await yieldToInput() }
                candidates.consider(cue.display, page: i + 1, time: cue.time)
            }
        case .word, .presentation, .epub:
            let count = Documents.pageCount(file)
            for (i, text) in file.text.components(separatedBy: "\u{c}").prefix(count).enumerated() {
                try Task.checkCancellation()
                guard !text.hasPrefix("\u{2}") else { continue }
                candidates.consider(text + "\n" + (file.notes[i] ?? ""), page: i + 1)
            }
        default: break
        }
        if candidates.matches.isEmpty && !candidates.passages.isEmpty && (try? SearchModel.checkPower()) != nil {
            let ranked = try? await SemanticSearch().ranked(candidates.passages, query: query)
            for (entry, _) in (ranked ?? []).prefix(4) {
                if let page = entry.page {
                    candidates.matches.append(Hit(score: 1, page: page, text: " ~ " + entry.text.tutorLimit(56)))
                }
            }
        }
        try Task.checkCancellation()
        guard !candidates.matches.isEmpty else {
            return scanned ? "No matches in searchable text. Some pages are scans. Ask for a page number." : "No matches."
        }
        return candidates.matches.map { "page=\($0.page)\($0.text)" }.joined(separator: " | ").tutorLimit(396)
    }
}
