import Foundation
import PencilKit
import PDFKit
import Vision

/// One serial worker limits decoded documents and Vision requests to a single board at a time.
/// Keys include file identity because an autosave atomically replaces the previous file.
actor BoardSearchIndex {
    static let shared = BoardSearchIndex()
    static let resultLimit = 100

    enum Runtime: Hashable, Sendable { case ocr, related }
    private var uses = [Runtime: SearchRuntimeUse]()
    private var timers = [Runtime: Task<Void, Never>]()
    private var retirementRequested = Set<Runtime>()
    private var discardOCRWhenIdle = false

    private func cancelDeadline(_ runtime: Runtime) {
        timers.removeValue(forKey: runtime)?.cancel()
        uses[runtime, default: SearchRuntimeUse()].invalidate()
    }

    func beginRuntime(_ runtime: Runtime) {
        timers.removeValue(forKey: runtime)?.cancel()
        uses[runtime, default: SearchRuntimeUse()].enter()
    }

    func endRuntime(_ runtime: Runtime) {
        uses[runtime, default: SearchRuntimeUse()].leave()
        guard uses[runtime]?.users == 0 else { return }
        if retirementRequested.remove(runtime) != nil { releaseRuntime(runtime) }
        else { scheduleDeadline(runtime) }
    }

    private func scheduleDeadline(_ runtime: Runtime) {
        cancelDeadline(runtime)
        let loaded = runtime == .ocr ? engine != nil : semantic != nil
        guard loaded, let state = uses[runtime], state.users == 0 else { return }
        let ticket = state.generation
        timers[runtime] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180), tolerance: .seconds(15)) }
            catch { return }
            await self?.retireIdle(runtime, ticket: ticket)
        }
    }

    private func retireIdle(_ runtime: Runtime, ticket: UInt64) {
        guard uses[runtime]?.canRetire(ticket) == true else { return }
        timers[runtime] = nil
        releaseRuntime(runtime)
    }

    private func retireWhenIdle(_ runtime: Runtime) {
        cancelDeadline(runtime)
        if uses[runtime]?.users == 0 { releaseRuntime(runtime) }
        else { retirementRequested.insert(runtime) }
    }

    private func releaseRuntime(_ runtime: Runtime) {
        switch runtime {
        case .ocr:
            if discardOCRWhenIdle {
                engine = nil
                discardOCRWhenIdle = false
            } else { engine?.park() }
        case .related: clearRelated()
        }
    }

    private var semantic: SemanticSearch?
    private var semanticPassages = [(scope: String, entries: [Entry])]()
    func clearRelated() {
        cancelDeadline(.related)
        retirementRequested.remove(.related)
        semantic = nil
        semanticPassages.removeAll()
    }
    private var index: SearchStore?
    private var epoch = 0
    var workspaceEpoch: Int { epoch }
    // A single bounded, disposable map of object IDs to SQLite part keys.
    // No pages, recognition results, attachment bytes or strokes are retained.
    private struct BodyAnchor {
        let key: String
        let version: String
        let languages: [String]
        let files: BoardStore.JournalFiles
        let checkpoint: UUID?
        let owners: [String: String]
        let selfContained: Bool
    }
    private var bodyAnchor: BodyAnchor?
    private struct RecognitionAnchor {
        let key: String
        var version: String
        let configuration: String
        let modelGeneration: Int
        let deferred: Bool
        var files: BoardStore.JournalFiles
        var checkpoint: UUID?
        let hasMarkup: Bool
        var selfContained: Bool
    }
    private var recognitionAnchor: RecognitionAnchor?
    // Only two aliases. A proven row-preserving advance has the same semantic
    // corpus (including destinations); normal commits receive a new identity.
    private var rowsByLane = [Bool: (key: String, stamp: String, rows: String)]()
    private func rowID(_ key: String, _ stamp: String, ink: Bool) -> String {
        guard let value = rowsByLane[ink], value.key == key, value.stamp == stamp else { return stamp }
        return value.rows
    }
    private func carryRows(_ key: String, from: String, to: String, ink: Bool) {
        let rows = rowID(key, from, ink: ink)
        rowsByLane[ink] = (key, to, rows)
    }
    private var store: SearchStore {
        get throws {
            if let index { return index }
            let result = try SearchStore()
            index = result
            return result
        }
    }
    var engine: PaddleSearch?
    var manualInk = SearchManualInkActivity()
    private var attachments = SearchAttachmentDigests()
    private var preparation = 0

    struct HandwritingPass {
        let workspace: Int
        let model: Int
    }

    // A manual selection does not require opting in to automatic indexing.
    // A suspended indexer may outlive its originating correction or settings task.
    func checkHandwriting(_ pass: HandwritingPass?) throws {
        try SearchModel.checkPower()
        guard let pass else { return }
        guard pass.workspace == epoch, pass.model == preparation, InkOptions.enabled else {
            throw CancellationError()
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private(set) var lineReaderForTesting: (@Sendable (Bool) -> Reading)?

    func installTestReader(in folder: URL, read: @escaping @Sendable (Bool) -> Reading) throws {
        index = try SearchStore(folder: folder)
        lineReaderForTesting = read
    }
    #endif
    func retireEngine() {
        // Reject outdated index commits immediately. Do not pull the graph out
        // from under an interleaved foreground/manual recognition request.
        preparation += 1
        discardOCRWhenIdle = true
        retireWhenIdle(.ocr)
        retireWhenIdle(.related)
        attachments.removeAll()
        cachedLines = nil
    }

    func memoryWarning(until deadline: ContinuousClock.Instant) {
        attachments.memoryWarning(until: deadline)
        // In-flight native recognition cannot be forcibly interrupted. Drop
        // existing idle working sets now, and active ones on the last exit.
        retireWhenIdle(.ocr)
        retireWhenIdle(.related)
    }

    func closeWorkspace() {
        retireWhenIdle(.ocr)
        epoch += 1
        bodyAnchor = nil
        recognitionAnchor = nil
        rowsByLane.removeAll()
        attachments.removeAll()
        cachedLines = nil
        clearRelated()
        index = nil
    }

    func prepare(_ model: SearchModel, source: OCRAssetSource = .automatic, includesImages: Bool = InkOptions.images,
                 progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        try SearchModel.checkPower()
        if model == .vision {
            engine = nil
            return
        }
        if engine?.model == model, engine?.needsRepair == false, engine?.matchesPreference == true,
           !includesImages || engine?.includesImages == true {
            // Foreground resumed before the suspended job let go.
            if discardOCRWhenIdle {
                discardOCRWhenIdle = false
                retirementRequested.remove(.ocr)
            }
            return
        }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        let attempt = preparation
        engine = nil
        try await SearchAsset.download(model, recognitionOnly: !includesImages, source: source, progress: progress)
        try SearchModel.checkPower()
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        guard preparation == attempt else { throw CancellationError() }
        progress(SearchTransfer(phase: .loading))
        engine = try PaddleSearch(model)
        discardOCRWhenIdle = false
        retirementRequested.remove(.ocr)
        scheduleDeadline(.ocr)
    }

    func removeModels() throws {
        try disable()
        let folder = SearchAsset.directory
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    func transcribe(_ drawing: PKDrawing, rect: CGRect, book: Notebook? = nil) async throws -> String {
        try await readings(drawing, rect: rect, book: book, review: false).first ?? ""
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
    private func warmRequest(_ book: Notebook) throws -> String {
        key(book, ink: true) + ":" + (try revision(book, ink: true)) + ":" + String(preparation) + ":" + String(epoch)
    }

    func warm(_ book: Notebook, intake: (scope: String, since: Date)? = nil,
              changes: [NotebookChangeSet] = [], workspaceTicket: Int? = nil) async {
        let generation = epoch
        guard workspaceTicket == nil || workspaceTicket == generation else { return }
        do {
            try SearchModel.checkPower()
            try await LocalWorkScheduler.shared.checkpoint(.indexing)
            try Task.checkCancellation()
            guard generation == epoch, !book.archived, InkOptions.enabled || InkOptions.images else { return }
            let request = try warmRequest(book)
            guard warming.insert(request).inserted else { return }
            defer { warming.remove(request) }
            // Coalesce repeats before entering the common queue; only the
            // admitted request opens its Board, even across multiple windows.
            try await LocalWorkScheduler.shared.withAutomaticNotebook {
                try await self.warmAdmitted(book, request: request, generation: generation, intake: intake, changes: changes)
            }
        } catch {
            // A missed prefetch is retried on demand with visible error handling.
        }
    }

    private func warmAdmitted(_ book: Notebook, request: String, generation: Int,
                              intake: (scope: String, since: Date)?, changes: [NotebookChangeSet]) async throws {
        try await LocalWorkScheduler.shared.checkpoint(.indexing)
        try Task.checkCancellation()
        try SearchModel.checkPower()
        guard generation == epoch, !book.archived, InkOptions.enabled || InkOptions.images,
              try warmRequest(book) == request else { return }
        // Share one immutable decode across text and ink, but never
        // stamp an older scene with a newer revision after an await.
        let initial = try revision(book, ink: false)
        if try store.center(key(book, ink: false), revision: initial) != nil {
            try await update(book, ink: true, background: true, intake: intake, changes: changes)
            return
        }
        let snapshot = IndexSnapshot(bookKey: key(book, ink: false), revision: initial, files: try? book.store.journalFiles())
        try await update(book, ink: false, background: true, snapshot: snapshot, changes: changes)
        try Task.checkCancellation()
        guard generation == epoch else { return }
        try await update(book, ink: true, background: true, snapshot: snapshot, intake: intake, changes: changes)
    }

    func disable() throws {
        cancelDeadline(.ocr)
        preparation += 1
        engine = nil
        try clearIndex()
    }

    func clearIndex() throws {
        epoch += 1
        bodyAnchor = nil
        recognitionAnchor = nil
        rowsByLane.removeAll()
        attachments.removeAll()
        cachedLines = nil
        clearRelated()
        index = nil
        let folder = SearchStore.folder
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func scope(_ book: Notebook) -> String {
        InkOptions.scope(book)
    }

    private func key(_ book: Notebook, ink: Bool) -> String {
        scope(book) + ":" + book.id.uuidString + (ink ? ":ink" : ":text")
    }

    #if DEBUG && targetEnvironment(simulator)
    // Exercise cache lookups without starting any recognizer or touching the shared index.
    func seedForegroundRecognition(_ book: Notebook, rows: [Entry], fixture: UUID) throws {
        precondition(self !== Self.shared)
        let folder = URL.temporaryDirectory.appending(path: fixture.uuidString).appending(path: "Index")
        let cache = try SearchStore(folder: folder)
        try cache.commit(key(book, ink: true), revision: revision(book, ink: true), center: .zero,
                         keep: [], changes: ["synthetic": rows])
        index = cache
    }
    #endif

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
        if ink {
            stamp += recognitionConfiguration(book)
        }
        stamp += ink ? "-image-v2" : "-cue-v2-pdf-permissions-graph1"
        return stamp + Locale.preferredLanguages.joined(separator: ",")
    }

    private func recognitionConfiguration(_ book: Notebook) -> String {
        "-" + profile(book) + (InkOptions.enabled ? "-ink" : "") + (InkOptions.images ? "-images" : "") +
            (UserDefaults.standard.string(forKey: "inkRevision." + scope(book)) ?? "")
    }

    private func profile(_ book: Notebook) -> String {
        let language = InkOptions.language(book)
        let pack = InkOptions.mode == "google" ? UserDefaults.standard.string(forKey: "inkPackRevision") ?? "" : ""
        return ["layout4", inkVersion, language, InkOptions.mode, pack, Locale.preferredLanguages.joined(separator: ",")].joined(separator: "-")
    }

    private var inkVersion: String {
        if #available(iOS 27.0, *) { return "pk-\(PKStrokeRecognizer.recognitionVersion)" }
        return "vision-black-\(VNRecognizeTextRequest.defaultRevision)"
    }

    func spotlightText(_ book: Notebook, includeHandwriting: Bool) async -> String {
        do {
            // Only text extraction here. Recognition requires its own opt-in.
            try Task.checkCancellation()
            guard !book.archived else { return "" }
            if try !cached(book, ink: false) {
                let generation = epoch
                try await LocalWorkScheduler.shared.withAutomaticNotebook {
                    try await LocalWorkScheduler.shared.checkpoint(.indexing)
                    try await self.refreshSpotlightText(book, generation: generation)
                }
            }
            try Task.checkCancellation()
            var output = try store.spotlightText(key(book, ink: false))
            if includeHandwriting && InkOptions.enabled {
                let id = key(book, ink: true)
                if try cached(book, ink: true) {
                    output += try store.spotlightText(id, handwritingOnly: true)
                }
            }
            return output
        } catch { return "" }
    }

    private func refreshSpotlightText(_ book: Notebook, generation: Int) async throws {
        guard epoch == generation else { throw CancellationError() }
        try await update(book, ink: false, background: true)
    }

    // Save-triggered prefetch may race a download. A system-only result must
    // never be committed under the selected recognizer's line fingerprints.
    func requireInkEngine() throws {
        guard InkOptions.enabled, ["small", "medium"].contains(InkOptions.mode) else { return }
        guard let engine, engine.model == InkOptions.model, engine.matchesPreference else {
            throw SearchModelError.unavailable
        }
    }

    func rebuild(_ book: Notebook) async throws {
        guard !book.archived else { return }
        for ink in [false,true] { _ = try await update(book, ink: ink, refresh: true) }
    }

    @discardableResult
    func update(_ book: Notebook, ink: Bool, refresh: Bool = false, background: Bool = false,
                snapshot: IndexSnapshot? = nil, intake: (scope: String, since: Date)? = nil,
                changes: [NotebookChangeSet] = []) async throws -> CGPoint {
        try Task.checkCancellation()
        guard !book.archived else { throw CancellationError() }
        let generation = epoch
        let modelGeneration = preparation
        if ink { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
        guard generation == epoch, !ink || modelGeneration == preparation else { throw CancellationError() }
        let id = key(book, ink: ink)
        let version = try revision(book, ink: ink)
        let deferImages = ink && InkOptions.images && (engine?.includesImages != true || engine?.model != InkOptions.model)
        let stamp = deferImages ? version + "-handwriting-only" : version
        if !refresh, let cached = try store.center(id, revision: version) { return cached }
        if !refresh, deferImages, let cached = try store.center(id, revision: stamp) { return cached }
        if deferImages && !InkOptions.enabled { throw SearchModelError.unavailable }
        if ink { try requireInkEngine() }
        // The exact pair is sampled on each side of indexing. Partial proofs
        // are intentionally memory-only: after relaunch use normal fingerprints.
        let disk = try? book.store.journalFiles()
        if let snapshot {
            guard snapshot.bookKey == key(book, ink: false), snapshot.files == disk,
                  try revision(book, ink: false) == snapshot.revision
            else { throw SearchModelError.changed }
        }
        // The publish-side file pair witnesses both the change and its saved
        // center. Don't reopen the PKDrawing/attachments merely to read it.
        if !refresh, !ink, let anchor = bodyAnchor, anchor.key == id, anchor.selfContained, let disk,
           anchor.languages == Locale.preferredLanguages, anchor.files.base == disk.base,
           let proof = NotebookChangeSet.coverage(changes, book: book, from: anchor.files, through: disk),
           NotebookChangeSet.preserves(.bodyRows, across: proof.scope),
           !Task.isCancelled, try book.store.journalFiles() == disk, try revision(book, ink: false) == version,
           try store.advanceProjection(id, from: anchor.version, to: version, center: proof.center) {
            carryRows(id, from: anchor.version, to: version, ink: false)
            bodyAnchor = BodyAnchor(key: id, version: version, languages: anchor.languages,
                                    files: disk, checkpoint: anchor.checkpoint, owners: anchor.owners,
                                    selfContained: anchor.selfContained)
            return proof.center
        }
        if !refresh, ink, var anchor = recognitionAnchor, anchor.key == id, anchor.selfContained, let disk,
           anchor.configuration == recognitionConfiguration(book), anchor.deferred == deferImages,
           anchor.modelGeneration == modelGeneration, anchor.files.base == disk.base,
           let proof = NotebookChangeSet.coverage(changes, book: book, from: anchor.files, through: disk),
           proof.scope == .viewport, !Task.isCancelled, try book.store.journalFiles() == disk,
           try revision(book, ink: true) == version,
           try store.advanceProjection(id, from: anchor.version, to: stamp, center: proof.center) {
            carryRows(id, from: anchor.version, to: stamp, ink: true)
            anchor.version = stamp
            anchor.files = disk
            recognitionAnchor = anchor
            NotificationCenter.default.post(name: .inkIndexReady, object: book.id)
            return proof.center
        }
        let board = try snapshot?.load(book) ?? book.store.load()
        let interval = BoardSignposts.begin("Index update")
        defer { BoardSignposts.end("Index update", interval) }
        if ink, !refresh, var anchor = recognitionAnchor, anchor.key == id,
           anchor.configuration == recognitionConfiguration(book), anchor.deferred == deferImages,
           anchor.modelGeneration == preparation, let disk,
           let proof = NotebookChangeSet.coverage(changes, book: book, from: anchor.files, through: disk) {
            let unchanged: Bool
            switch proof.scope {
            case .textObjects:
                // Moving ordinary text over a markup document may change which
                // strokes are attributed to that document. Never shortcut it.
                unchanged = !anchor.hasMarkup && !board.blocks.contains(where: { $0.supportsMarkup }) &&
                    proof.previousCheckpoint != nil && proof.previousCheckpoint == anchor.checkpoint &&
                    disk.suffix == nil && board.baseline != nil && board.baseline == changes.last?.commit.checkpoint
            default:
                unchanged = false
            }
            if unchanged, generation == epoch, modelGeneration == preparation, !Task.isCancelled,
               try book.store.journalFiles() == disk, try revision(book, ink: true) == version,
               try store.advanceProjection(id, from: anchor.version, to: stamp, center: board.center) {
                carryRows(id, from: anchor.version, to: stamp, ink: true)
                anchor.version = stamp
                anchor.files = disk
                anchor.checkpoint = board.baseline ?? anchor.checkpoint
                anchor.selfContained = board.isSelfContained
                recognitionAnchor = anchor
                NotificationCenter.default.post(name: .inkIndexReady, object: book.id)
                NotificationCenter.default.post(name: .studyContentChanged, object: book.id)
                return board.center
            }
        }
        var restricted: Set<String>?
        var expectedBodyRevision: String?
        var owners = [String: String]()
        let previous: Set<String>
        if !ink, !refresh, let anchor = bodyAnchor, anchor.key == id, let disk,
           anchor.languages == Locale.preferredLanguages,
           let coverage = NotebookChangeSet.coverage(changes, book: book, from: anchor.files, through: disk),
           try store.center(id, revision: anchor.version) != nil {
            switch coverage.scope {
            case let .textObjects(region):
                // The decoded base must be the writer's own new checkpoint;
                // a replacement under the same path or an unproven replay
                // can never inherit the previous materialized text parts.
                if let prior = coverage.previousCheckpoint, anchor.checkpoint == prior, disk.suffix == nil,
                   let last = changes.last, board.baseline == last.commit.checkpoint {
                    restricted = region.objectIDs
                }
            default: break
            }
            if let restricted {
                expectedBodyRevision = anchor.version
                owners = anchor.owners.filter { !restricted.contains($0.key) }
                previous = Set(anchor.owners.values)
            } else { previous = try store.fingerprints(id) }
        } else { previous = refresh ? [] : try store.fingerprints(id) }
        var parts = Parts(previous: previous, since: intake?.since)
        if restricted != nil { parts.keep = Set(owners.values) }
        if ink {
            beginRuntime(.ocr)
            defer { endRuntime(.ocr) }
            let pass = HandwritingPass(workspace: generation, model: modelGeneration)
            try await recognizeBoard(board, book: book, key: id, snapshot: disk == nil ? nil : snapshot,
                                     pass: pass, into: &parts)
        } else {
            for (index, item) in board.blocks.enumerated() {
                if let restricted, !restricted.contains(item.id) { continue }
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
                let attachment = content.data.map { attachments.digest($0) } ?? ""
                content.data = nil
                content.thumbnail = nil
                content.milesPaper = nil
                // Text extraction is independent of the PDF viewport. Reuse
                // page text on a move and update only its destination points.
                if item.kind == .pdf {
                    content.frame = .zero
                    content.rotation = 0
                    content.page = 0
                    content.pdfSizes = nil
                    content.mode = ""
                    content.bookmarks = nil
                }
                let hash = attachment + SearchStore.hash(try PropertyListEncoder().encode(content))
                // Refresh legacy time-as-page entries while reusing PDF and Office parts.
                let tag: String
                if item.kind == .recording { tag = "cue-v2-\(Locale.preferredLanguages.first ?? "")-" + hash }
                else if item.mathGraph != nil { tag = "graph-formula-v1:" + hash }
                else { tag = hash }
                if item.kind == .pdf {
                    let prefix = "pdf-copyable:" + tag + ":"
                    let positioned = prefix + String(describing: item.frame)
                    owners[item.id] = positioned
                    guard !parts.reuse(positioned) else { continue }
                    if let previous = parts.previous.first(where: { $0.hasPrefix(prefix) }) {
                        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
                        parts.changes[positioned] = try store.payload(id, fingerprint: previous).map { entry in
                            var copy = entry
                            copy.point = point
                            return copy
                        }
                    } else if background {
                        let share = snapshot != nil && disk != nil && InkOptions.images && engine?.includesImages == true && engine?.model == InkOptions.model
                        parts.changes[positioned] = try await backgroundPDFEntries(item, capture: share ? snapshot.map { ($0, index) } : nil) {
                            try await LocalWorkScheduler.shared.checkpoint(.indexing)
                            guard generation == self.epoch else { throw CancellationError() }
                            guard try self.revision(book, ink: false) == version else { throw SearchModelError.changed }
                        }
                    } else { parts.changes[positioned] = try Self.entries(Board(blocks: [item])) }
                } else {
                    owners[item.id] = tag
                    if !parts.reuse(tag) {
                        parts.changes[tag] = try Self.entries(Board(blocks: [item]), includeGraphFormulas: true)
                    }
                }
            }
        }
        if background { try await LocalWorkScheduler.shared.checkpoint(.indexing) }
        try Task.checkCancellation()
        guard generation == epoch, !ink || modelGeneration == preparation else { throw CancellationError() }
        guard try revision(book, ink: ink) == version else { throw SearchModelError.changed }
        if !refresh, let cached = try store.center(id, revision: version) { return cached }
        if ink { try requireInkEngine() }
        if let disk, try book.store.journalFiles() != disk { throw SearchModelError.changed }
        try store.commit(id, revision: stamp, center: board.center, keep: parts.keep, changes: parts.changes,
                         expectedRevision: expectedBodyRevision)
        rowsByLane[ink] = (id, stamp, UUID().uuidString)
        if ink {
            let prior = recognitionAnchor
            let sameBase = prior?.key == id && prior?.files.base == disk?.base
            recognitionAnchor = disk.map { files in
                RecognitionAnchor(key: id, version: stamp, configuration: recognitionConfiguration(book),
                    modelGeneration: modelGeneration, deferred: deferImages, files: files,
                    checkpoint: board.baseline ?? (sameBase ? prior?.checkpoint : nil),
                    hasMarkup: board.blocks.contains { $0.supportsMarkup }, selfContained: board.isSelfContained)
            }
        }
        if !ink {
            let sameBase = bodyAnchor?.key == id && bodyAnchor?.files.base == disk?.base
            let checkpoint = board.baseline ?? (sameBase ? bodyAnchor?.checkpoint : nil)
            bodyAnchor = disk.map { BodyAnchor(key: id, version: stamp, languages: Locale.preferredLanguages,
                                               files: $0, checkpoint: checkpoint, owners: owners,
                                               selfContained: board.isSelfContained) }
        }
        if ink {
            NotificationCenter.default.post(name: .inkIndexReady, object: book.id)
            NotificationCenter.default.post(name: .studyContentChanged, object: book.id)
        }
        if let intake, !parts.newRows.isEmpty, QuestionIntake.enabled(intake.scope) {
            for line in parts.newRows {
                try Task.checkCancellation()
                guard QuestionIntake.enabled(intake.scope) else { break }
                let events = line.entries.flatMap { row -> [QuestionEvent] in
                    guard !row.text.isEmpty else { return [] } // Search-only alternatives are not authoritative ink.
                    let source = QuestionSource(book: book.id, block: row.block, page: row.page, bounds: row.bounds, pageCoordinates: row.block != nil)
                    return QuestionIntake.fromText(row.text, source: source, uncertain: true)
                }
                guard !events.isEmpty else { continue }
                let image = QuestionIntake.inkPicture(line.ink)
                try await TutorMistakeStore.shared.collect(events, scope: intake.scope, pictures: image.map { [$0] } ?? [])
            }
        }
        return board.center
    }

    enum CacheCoverage: Equatable {
        case missing, handwritingOnly, complete

        static func location(revision: String, allowHandwritingOnly: Bool,
                             center: (String) throws -> CGPoint?) rethrows -> (center: CGPoint, coverage: Self)? {
            if let point = try center(revision) { return (point, .complete) }
            guard allowHandwritingOnly, let point = try center(revision + "-handwriting-only") else { return nil }
            return (point, .handwritingOnly)
        }
    }

    func cached(_ book: Notebook, ink: Bool) throws -> Bool {
        try cacheCoverage(book, ink: ink) != .missing
    }

    func cacheCoverage(_ book: Notebook, ink: Bool) throws -> CacheCoverage {
        try cachedLocation(book, ink: ink)?.coverage ?? .missing
    }

    private func cachedLocation(_ book: Notebook, ink: Bool) throws -> (center: CGPoint, coverage: CacheCoverage)? {
        let id = key(book, ink: ink)
        let version = try revision(book, ink: ink)
        return try CacheCoverage.location(revision: version, allowHandwritingOnly: ink && InkOptions.enabled && InkOptions.images) {
            try store.center(id, revision: $0)
        }
    }

    func search(_ book: Notebook, query: String, recognize: Bool, limit: Int, includeRecordings: Bool = true,
                includeGraphFormulas: Bool = false, cachedOnly: Bool = false, source: Source = .all, block: String? = nil, page: Int? = nil) async throws -> [SearchHit] {
        guard !book.archived, limit > 0, !query.isEmpty else { return [] }
        let center: CGPoint
        if cachedOnly {
            guard let cached = try cachedLocation(book, ink: recognize) else { return [] }
            center = cached.center
        } else { center = try await update(book, ink: recognize) }
        var hits = [SearchHit](), similar = [SearchHit]()
        if !recognize && block == nil && (source == .all || source == .body) && Self.fold(book.name).contains(query) {
            hits.append(SearchHit(book: book, snippet: book.name, label: searchText("画板"), point: center, block: nil, page: nil))
        }
        try store.candidates(key(book, ink: recognize), query: query, fuzzy: recognize) { rows in
            for row in rows {
                guard source.accepts(row, ink: recognize), block == nil || row.block == block,
                      page == nil || row.page == page else { continue }
                if !includeRecordings && row.localRecording == true { continue }
                if !includeGraphFormulas && row.graphFormula != nil { continue }
                if let boundary = row.boundary {
                    guard Self.fold(row.text).contains(query),
                          !Self.fold(String(row.text.prefix(boundary))).contains(query),
                          !Self.fold(String(row.text.dropFirst(boundary))).contains(query) else { continue }
                }
                guard hits.count < limit else { return false }
                if let snippet = Self.excerpt(row.text, matching: query) {
                    hits.append(SearchHit.indexed(row, book: book, snippet: snippet, recognize: recognize))
                } else if recognize, similar.count < limit {
                    let alternative = row.alternatives.lazy.compactMap { Self.excerpt($0, matching: query) }.first
                    guard alternative != nil || Self.near(Self.fold(row.text), query) else { continue }
                    let snippet = row.text.isEmpty ? (alternative ?? "") : String(row.text.prefix(128))
                    similar.append(SearchHit.indexed(row, book: book, snippet: snippet,
                                                     recognize: recognize, approximate: true))
                }
            }
            return hits.count < limit
        }
        hits.append(contentsOf: similar.prefix(limit - hits.count))
        return hits
    }

    // Foreground search includes recordings. Tutor search excludes them before ranking.
    func related(_ book: Notebook, query: String, ink: Bool, includeRecordings: Bool = true,
                 includeGraphFormulas: Bool = false) async throws -> [SearchHit] {
        guard !book.archived, query.count >= 2 else { return [] }
        let generation = epoch
        let indexKey = key(book, ink: ink)
        let stamp = try revision(book, ink: ink)
        guard try store.center(indexKey, revision: stamp) != nil else { return [] }
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        guard generation == epoch, try revision(book, ink: ink) == stamp,
              try store.center(indexKey, revision: stamp) != nil else { throw CancellationError() }
        beginRuntime(.related)
        defer { endRuntime(.related) }
        let engine = semantic ?? SemanticSearch()
        semantic = engine
        let scope = SemanticSearch.NotebookScope(indexKey: indexKey, rowID: rowID(indexKey, stamp, ink: ink),
            configuration: ink ? recognitionConfiguration(book) : Locale.preferredLanguages.joined(separator: ","),
            recordings: includeRecordings, formulas: includeGraphFormulas)
        let passages: [Entry]
        if let cached = semanticPassages.firstIndex(where: { $0.scope == scope.corpus }) {
            passages = semanticPassages.remove(at: cached).entries
        } else {
            passages = try store.passages(indexKey, recordings: includeRecordings, graphFormulas: includeGraphFormulas)
        }
        semanticPassages.append((scope.corpus, passages))
        if semanticPassages.count > 4 { semanticPassages.removeFirst() }
        let extra = try store.relatedCandidates(indexKey, query: query, recordings: includeRecordings, graphFormulas: includeGraphFormulas)
        let found = try await engine.ranked(passages, query: query, notebookScope: scope,
                                            extra: extra, excluding: Self.fold(query))
        guard generation == epoch, semantic === engine, try revision(book, ink: ink) == stamp else {
            throw CancellationError()
        }
        return found.map { row, score in
            SearchHit.indexed(row, book: book, snippet: String(row.text.prefix(128)),
                              recognize: ink, approximate: true, relevance: score)
        }
    }

    // Keep at most one bounded, workspace-scoped grouping in insertion order.
    // Only a verified append can extend it. New strokes may still join ANY
    // previous line, invalidating its digest before the recognition lookup.
    private struct CachedLines {
        let key: String
        let drawing: PKDrawing
        let rows: [Line]
        let points: Int
    }
    private var cachedLines: CachedLines?

    func lines(_ drawing: PKDrawing, key: String?) async throws -> [Line] {
        let generation = epoch, model = preparation
        let strokes = drawing.strokes
        var pass: LineGrouping
        var offset = 0, points = 0
        if let key, let prior = cachedLines, prior.key == key, BoardStore.hasPrefix(strokes, prior.drawing) {
            pass = LineGrouping(rows: prior.rows)
            offset = prior.drawing.strokes.count
            points = prior.points
        } else {
            pass = LineGrouping()
        }
        for index in offset..<strokes.count {
            let stroke = strokes[index]
            points += stroke.path.count
            if index.isMultiple(of: 64) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
            try SearchModel.checkPower()
            pass.append(stroke)
        }
        for index in pass.rows.indices where pass.rows[index].digest == nil {
            if index.isMultiple(of: 32) { try await LocalWorkScheduler.shared.checkpoint(.recognition) }
            try Task.checkCancellation()
            pass.computeDigest(at: index)
        }
        if let key, generation == epoch, model == preparation {
            cachedLines = strokes.count <= 8192 && points <= 120_000
                ? CachedLines(key: key, drawing: drawing, rows: pass.rows, points: points) : nil
        }
        return pass.orderedLines()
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

    private func handwriting(_ drawing: PKDrawing, book: Notebook, id key: String, hints: InkCorrections,
                             pass: HandwritingPass, block: BoardBlock? = nil, page: Int? = nil, into parts: inout Parts) async throws {
        guard !drawing.strokes.isEmpty else { return }
        try checkHandwriting(pass)
        let version = profile(book)
        let language = InkOptions.language(book)
        let lines = try await lines(drawing, key: block == nil ? key : nil)
        var previous: (String, CGRect)?
        func entry(_ id: String) throws -> Entry? {
            if let rows = parts.changes[id] { return rows.first }
            return try store.payload(key, fingerprint: id).first
        }
        for row in lines {
            try checkHandwriting(pass)
            guard let digest = row.digest else { throw SearchModelError.changed }
            let correction = hints.lines.isEmpty ? nil : hints.lines[InkCorrections.key(book, row.strokes)]
            let id = "\(version):\(block?.id ?? ""):\(page ?? -1):" + digest + ":" + (correction.map { SearchStore.hash(Data($0.utf8)) } ?? "")
            let frame = block?.frame ?? row.bounds
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let label = searchText(block == nil ? "手写" : "手写批注")
            if !parts.reuse(id) {
                // Check and register on this actor without suspending in between.
                // A new foreground request may have arrived before we resume.
                while let wait = manualInk.registerIfBusy() {
                    defer { manualInk.remove(wait.id) }
                    for await _ in wait.signal {}
                    try checkHandwriting(pass)
                }
                let line = PKDrawing(strokes: row.strokes)
                let result: Reading
                if correction != nil { result = Reading() }
                else { result = try await readLine(line, language: language, automatic: pass, review: false) }
                let text = correction ?? hints.rank(result.choices).first ?? ""
                let variants = result.searchVariants.filter { $0 != text }
                let results = text.isEmpty && variants.isEmpty ? [] : [
                    Entry(text: text, label: label, point: point, block: block?.id,
                          page: page, alternatives: variants, bounds: row.bounds)
                ]
                if let since = parts.since, row.strokes.allSatisfy({ $0.path.creationDate >= since }) {
                    parts.newRows.append((results, line))
                }
                parts.changes[id] = results
                await Task.yield()
            }
            // Index a narrow text overlap only when the baseline and gap agree.
            // This lets a query cross a chunk boundary without OCR on either side.
            defer { previous = (id, row.bounds) }
            guard let (before, a) = previous else { continue }
            let b = row.bounds, h = max(a.height, b.height)
            let gap = b.minX - a.maxX
            guard abs(a.midY - b.midY) <= h * 0.38, gap >= -h * 0.2, gap <= h * 1.35 else { continue }
            let pair = "pair:" + before + "|" + id
            guard !parts.reuse(pair), let left = try entry(before), let right = try entry(id),
                  !left.text.isEmpty, !right.text.isEmpty else { continue }
            let prefix = String(left.text.suffix(16)), suffix = String(right.text.prefix(16))
            let box = a.union(b)
            let location = block == nil ? CGPoint(x: box.midX, y: box.midY) : point
            parts.changes[pair] = [Entry(text: prefix + suffix, label: label, point: location,
                                         block: block?.id, page: page, bounds: box, boundary: prefix.count)]
        }
    }

    private func recognizeBoard(_ board: Board, book: Notebook, key: String, snapshot: IndexSnapshot?,
                                pass: HandwritingPass, into parts: inout Parts) async throws {
        let hints = try InkCorrections.load(book)
        var world = InkOptions.enabled ? board.drawing : PKDrawing()
        var documents = board.blocks
        for index in documents.indices.reversed() where documents[index].supportsMarkup && !world.strokes.isEmpty {
            if !documents[index].canvasBounds.intersects(world.bounds) { continue }
            try await LocalWorkScheduler.shared.checkpoint(.indexing)
            // A broken embedded file cannot block indexing unrelated board handwriting.
            let above = Documents.blocksAbove(documents[index].id, in: board.blocks)
            do { try Documents.collectPageInk(&documents[index], drawing: &world, above: above) }
            catch { continue }
        }
        try await handwriting(world, book: book, id: key, hints: hints, pass: pass, into: &parts)
        for (blockIndex, item) in documents.enumerated() {
            try SearchModel.checkPower()
            if InkOptions.enabled, let annotations = item.markupInk {
                for (page, bytes) in annotations where (0..<1000).contains(page) {
                    guard let drawing = try? PKDrawing(data: bytes) else { continue }
                    try await handwriting(drawing, book: book, id: key, hints: hints, pass: pass, block: item, page: page, into: &parts)
                }
            }
            guard InkOptions.images, let engine, engine.includesImages, engine.model == InkOptions.model, item.kind == .image || item.kind == .pdf, let data = item.data else { continue }
            let imageKey = "image-v2:\(engine.model.rawValue):\(item.id):" + attachments.digest(data)
            if parts.reuse(imageKey) { continue }
            var rows = [Entry]()
            if item.kind == .image {
                if let image = autoreleasepool(invoking: { Documents.thumbnail(data, maxPixel: 1800)?.cgImage }) {
                    rows = try await engine.scan(image, frame: item.frame).map {
                        Entry(text: $0.text, label: searchText("图片"), point: $0.point, block: item.id, alternatives: $0.alternatives)
                    }
                }
            } else if let pdf = try? Documents.extractionPDF(data) {
                for pageIndex in 0..<pdf.pageCount {
                    try await LocalWorkScheduler.shared.checkpoint(.recognition)
                    try SearchModel.checkPower()
                    let image: CGImage? = autoreleasepool {
                        guard let page = pdf.page(at: pageIndex),
                              Documents.needsPDFPageOCR(page) else { return nil }
                        return page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox).cgImage
                    }
                    if let image {
                        // Both lanes use this snapshot's block order; collecting markup changes only its ink.
                        // The OCR lane above still opens and authorizes the PDF and inspects the actual page.
                        let text = snapshot?.pdfText(block: blockIndex, page: pageIndex) ?? pdf.page(at: pageIndex)?.string ?? ""
                        let embedded = Self.fold(text)
                        for result in try await engine.scan(image, frame: item.frame) {
                            let match = Self.fold(result.text)
                            guard !match.isEmpty, !embedded.contains(match) else { continue }
                            rows.append(Entry(text: result.text, label: searchText("扫描件"),
                                              point: CGPoint(x: item.frame.midX, y: item.frame.midY), block: item.id,
                                              page: pageIndex, alternatives: result.alternatives))
                        }
                    }
                    await Task.yield()
                }
            }
            parts.changes[imageKey] = rows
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

    func recognizeInk(_ drawing: PKDrawing, language: String, automatic pass: HandwritingPass?) async throws -> [Entry] {
        let ticket = epoch
        var entries: [Entry] = []
        for cell in Self.inkTiles(drawing) {
            try await LocalWorkScheduler.shared.checkpoint(.recognition)
            try await LocalInferenceGate.recognition(pass == nil ? .interactive : .background) {
                try self.checkHandwriting(pass)
                guard self.epoch == ticket else { throw CancellationError() }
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
                        entries += try Self.recognize(bitmap, frame: tile, language: language).filter { cell.contains($0.point) }
                    }
                }
            }
        }
        return entries
    }

    /// Reuse the local recognizer only on a scanned, already inspected page.
    /// Positions stay on the device in crop-box display coordinates.
    static func tutorLines(_ data: Data, page index: Int) async throws -> [String:[CGRect]] {
        try Task.checkCancellation()
        let document = try Documents.extractionPDF(data)
        guard let page = document.page(at:index), page.string?.tutorTrim.isEmpty != false else { return [:] }
        try SearchModel.checkPower()
        let size = Documents.pageSize(page)
        let factor = min(2,1400 / max(1,size.width,size.height))
        guard let image = page.thumbnail(of:CGSize(width:size.width*factor,height:size.height*factor),for:.cropBox).cgImage else { return [:] }
        let entries = try recognize(image,frame:CGRect(origin:.zero,size:size))
        var lines = [String:[CGRect]]()
        for entry in entries {
            if let bounds = entry.bounds { lines[entry.text.tutorTrim,default:[]].append(bounds) }
        }
        return lines
    }

    static func tutorText(_ image: CGImage, separator: String = " ") throws -> String {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return try recognize(image, frame: bounds).map(\.text).joined(separator: separator)
    }

    private static func recognize(_ image: CGImage, frame: CGRect, language: String = "mixed") throws -> [Entry] {
        try SearchModel.checkPower()
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        else { throw CancellationError() }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        let codes: [String]
        switch language {
        case "mixed": codes = ["zh-Hans", "zh-Hant", "en-US"]
        case "auto": codes = []
        case "en", "en-US": codes = ["en-US"]
        default: codes = [language, "en-US"]
        }
        let preferred = codes.filter { supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        if language == "auto" { request.automaticallyDetectsLanguage = true }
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

extension Notification.Name {
    static let studyContentChanged = Notification.Name("bar.miles.studyContentChanged")
    static let inkIndexReady = Notification.Name("bar.miles.inkIndexReady")
}
