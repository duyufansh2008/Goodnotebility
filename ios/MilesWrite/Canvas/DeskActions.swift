import PencilKit
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import VisionKit

/// The external system-URL entry point does not borrow the in-app picker's retry.
enum ExternalEditableBackupAdmission: Equatable {
    case ignore, accept, notifyBusy

    static func evaluate(_ url: URL, ownsDestination: Bool, busy: Bool) -> Self {
        guard ownsDestination, url.isFileURL else { return .ignore }
        guard busy else { return .accept }
        return url.pathExtension.lowercased() == "mwpk" ? .notifyBusy : .ignore
    }

    static func appendingNotice(_ notice: String, to prior: String?) -> String {
        guard let prior, !prior.isEmpty else { return notice }
        let suffix = "\n\n" + notice
        return prior == notice || prior.hasSuffix(suffix) ? prior : prior + suffix
    }
}

struct NotebookPDFExportSurface: Equatable {
    let tutorVisible: Bool
    let tutorCollapsed: Bool
    let staged: String?
    let offeredPDF: String?
    let pendingPDF: UUID?
    let inlineSheet: String?
}

struct NotebookPDFExportTicket: Equatable {
    let id = UUID()
    let book: UUID
    let directory: URL
    let workspace: String
    let generation: UInt64
    let canvas: String
    let surface: NotebookPDFExportSurface
}

struct NotebookPDFExportProgress {
    let ticket: NotebookPDFExportTicket
    let total: Int
    var completed = 0
}

/// The native controller completes this presentation, not whichever URL
/// happens to be on the desk when its callback is delivered.
struct DeskShareSession: Equatable {
    let id = UUID()
    let url: URL
    let ownedDirectory: URL?

    @discardableResult
    static func finish(_ ended: DeskShareSession, active: inout DeskShareSession?, nativeCompleted: Bool,
                       temporaryRoot: URL = FileManager.default.temporaryDirectory) -> Bool {
        let matched = active?.id == ended.id
        if matched { active = nil }
        // Removal of the SwiftUI host only releases state. Native completion
        // is the point where an activity no longer needs the outgoing file.
        if nativeCompleted {
            ended.discardOwnedDirectory(protecting: active?.url, temporaryRoot: temporaryRoot)
        }
        return matched
    }

    func discardOwnedDirectory(protecting current: URL? = nil,
                               temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        guard let directory = ownedDirectory?.standardizedFileURL,
              directory.path == url.standardizedFileURL.deletingLastPathComponent().path,
              directory.path != current?.standardizedFileURL.deletingLastPathComponent().path,
              directory.deletingLastPathComponent().path == temporaryRoot.standardizedFileURL.path,
              UUID(uuidString: directory.lastPathComponent)?.uuidString == directory.lastPathComponent,
              let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

enum NotebookPDFExport {
    case notebook(NotePages)
    case attachment(BoardBlock)

    struct Prepared {
        let directory: URL
        let url: URL
    }

    @MainActor
    static func prepareNotebook(_ scene: Board, pages: NotePages, job: UUID, title: String,
                                parent: URL = FileManager.default.temporaryDirectory,
                                check: () throws -> Void, completed: NotebookPDFPageCompletion) async throws -> Prepared {
        // Show progress and accept cancellation before grouping the snapshot.
        await NoteRenderer.yieldPDFEventTurn()
        try Task.checkCancellation()
        try check()
        let manager = FileManager.default
        let directory = parent.appending(path: job.uuidString, directoryHint: .isDirectory)
        // No other share uses this job directory before it has a final PDF.
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.completeUnlessOpen,
                                                 .posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? manager.removeItem(at: directory) } }
        let draft = directory.appending(path: UUID().uuidString + ".pdf")
        try Data().write(to: draft, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        let renderer = NoteRenderer(scene, pages: pages)
        try await renderer.writePDFPages(to: draft, check: check, completed: completed)
        try Task.checkCancellation()
        try check()
        guard CGPDFDocument(draft as CFURL)?.numberOfPages == pages.sheets.count else {
            throw DocumentError.invalid
        }
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: draft.path)
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let url = directory.appending(path: String(name.prefix(50)) + ".pdf")
        try manager.moveItem(at: draft, to: url)
        try Task.checkCancellation()
        try check()
        keep = true
        return Prepared(directory: directory, url: url)
    }

    private struct ScopeMissing: LocalizedError {
        var errorDescription: String? {
            String(localized: "无限画布没有整本 PDF。请先选择要导出的文档，或使用「保存可编辑备份」保存画布、「分享当前画面（图片）」保存当前视图。")
        }
    }

    static func scope(pages: NotePages?, selected: BoardBlock?) throws -> Self {
        if let pages { return .notebook(pages) }
        if let selected, selected.supportsMarkup { return .attachment(selected) }
        // An infinite board is not a page. Never label a viewport image (or
        // an arbitrary attachment) as the user's canvas PDF.
        throw ScopeMissing()
    }
}

#if DEBUG && targetEnvironment(simulator)
/// One first-page gate, only for the UUID bound to a newly seeded UI-test library.
@MainActor
enum NotebookPDFExportUITestGate {
    private static let key = "MW_UI_PDF_EXPORT_B"
    private static var firstTicket: UUID?

    static var isRequested: Bool { ProcessInfo.processInfo.environment[key] != nil }

    static func matches(_ fixture: OpeningUITestFixture) -> Bool {
        fixture.holdA && ProcessInfo.processInfo.environment[key] == fixture.b.uuidString
    }

    static func claim(_ ticket: UUID, book: Notebook, workspace: String) throws -> Bool {
        guard isRequested else { return false }
        guard let fixture = OpeningUITestFixture.active, matches(fixture), workspace.isEmpty,
              book.id == fixture.b, fixture.matches(book.store, book: fixture.b) else {
            throw CocoaError(.fileReadNoPermission)
        }
        guard firstTicket == nil else { return false }
        firstTicket = ticket
        return true
    }

    private struct Deadline: LocalizedError {
        nonisolated var errorDescription: String? { "PDF UI fixture timed out before cancellation." }
    }

    static func waitForCancel(_ ticket: UUID) async throws {
        guard firstTicket == ticket else { throw CocoaError(.fileReadNoPermission) }
        let (event, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        let expired = Deadline()
        let watchdog = Timer(timeInterval: 20, repeats: false) { _ in
            signal.finish(throwing: expired)
        }
        RunLoop.main.add(watchdog, forMode: .common)
        defer {
            watchdog.invalidate()
            signal.finish()
        }
        // No success on elapsed time. The waiting iterator exits on Cancel,
        // or throws its bounded failure and leaves through normal cleanup.
        for try await _ in event {}
        try Task.checkCancellation()
    }
}
#endif

private struct BackupSelectionError: LocalizedError {
    var errorDescription: String? {
        String(localized: "请选择旧版 .mileswrite 备份。原笔记不会被覆盖。")
    }
}

/// One in-memory PDF, retained only after the user explicitly asks to insert its pages.
struct DeskPDFPageInsertion {
    enum Status: Equatable { case ready, inserting, retry, inserted }

    let candidate: Documents.ImportCandidate
    let selection: DeskFileImportSelection
    let destinationPage: UUID
    let expiresAt: ContinuousClock.Instant
    private(set) var status: Status = .ready

    init?(candidate: Documents.ImportCandidate, selection: DeskFileImportSelection, destinationPage: UUID,
          now: ContinuousClock.Instant = ContinuousClock().now) {
        guard candidate.allowsPDFPageInsertion, candidate.block.kind == .pdf,
              let size = candidate.block.data?.count, (1...Documents.maxBytes).contains(size) else { return nil }
        self.candidate = candidate
        self.selection = selection
        self.destinationPage = destinationPage
        expiresAt = now.advanced(by: .seconds(300))
    }

    func isCurrent(in context: NotebookBackupTicket, canvas: String, offerID: String?, nonce: UUID?,
                   now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        now < expiresAt && offerID == candidate.block.id && nonce == selection.id &&
            selection.ownsDestination(context, canvas: canvas) && selection.context == context
    }

    mutating func begin(canInsert: Bool) -> Bool {
        guard status == .ready || status == .retry else { return false }
        status = canInsert ? .inserting : .retry
        return canInsert
    }

    mutating func commit(canInsert: Bool, insert: () throws -> Bool) rethrows -> Bool {
        guard status == .inserting else { return false }
        guard canInsert, try insert() else {
            status = .retry
            return false
        }
        status = .inserted
        return true
    }
}

struct RecordingNotebookLeaveIntent: Equatable {
    let book: UUID
    let directory: URL
    let workspace: String
    let generation: UInt64
    let canvas: String
    let take: String

    enum Decision: Equatable { case proceed, stale, capacity }

    func decision(current: Self?, count: Int, limit: Int, hasVisibleAppendTarget: Bool) -> Decision {
        guard let current, self == current else { return .stale }
        return count >= limit && !hasVisibleAppendTarget ? .capacity : .proceed
    }
}

extension WritingDesk {
    func perform(_ action: () throws -> Void) {
        do { try action() } catch { board.issue = error.localizedDescription }
    }

    func saveCurrentBeforeNotebookDeparture(to destination: Notebook? = nil, closeMenus: () -> Void = {}) -> Bool {
        let ordinary = !book.store.practiceLayout
        let take = ordinary ? board.voice.activeTakeForControls : nil
        let intent = take.flatMap { recordingLeaveIntent(for: $0, to: destination) }
        guard !ordinary || !board.voice.capturing || intent != nil else { return false }
        closeMenus()
        return saveCurrent(beforeFinishingRecording: {
            guard ordinary else { return true }
            guard let take else { return !board.voice.capturing }
            guard let intent, let current = recordingLeaveIntent(for: take, to: destination) else { return false }
            // Finalization appends only to a block in the live view, not one hidden by Focus.
            let hasVisibleAppendTarget = !board.voice.isCapturing(take) && board.blocks.contains {
                $0.kind == .recording && $0.recording != nil && board.voice.isCapturing($0.id)
            }
            switch intent.decision(current: current, count: board.allBlocks.count, limit: book.store.blockLimit,
                                   hasVisibleAppendTarget: hasVisibleAppendTarget) {
            case .proceed: return true
            case .stale: return false
            case .capacity:
                // Leave the take as it is. An existing checkpoint failure still takes precedence.
                board.issue = board.status == .failed ? board.saveFailure.guidance :
                    String(localized: "画板对象已满，录音尚未结束。请先腾出一个对象位置，或在工具栏点「结束录音」，再决定是否离开。")
                return false
            }
        })
    }

    private func recordingLeaveIntent(for take: String, to destination: Notebook?) -> RecordingNotebookLeaveIntent? {
        guard !take.isEmpty, board.voice.activeTakeForControls == take, activeRecordingScene,
              let generation = inlineSheetOwnerGeneration, generation == account.generation,
              library.workspaceIsReadable, library.current.id == book.id,
              library.current.directory == book.directory, !library.current.archived else { return nil }
        if let destination {
            guard !destination.archived, destination.directory == book.directory,
                  library.books.contains(where: {
                      $0.id == destination.id && $0.directory == destination.directory &&
                          $0.filename == destination.filename && !$0.archived
                  }) else { return nil }
        }
        return .init(book: book.id, directory: book.directory, workspace: library.workspace,
                     generation: generation, canvas: library.canvasID, take: take)
    }

    func saveCurrent() -> Bool {
        saveCurrent(beforeFinishingRecording: { true })
    }

    private func saveCurrent(beforeFinishingRecording: () -> Bool) -> Bool {
        guard !board.committingNotebookEdit else { return false }
        board.finishCanvasText()
        guard beforeFinishingRecording() else { return false }
        board.voice.cancelPendingStart()
        board.voice.finish()
        guard board.ready else { return canLeaveDesk }
        guard !board.inkBusy else { return false }
        let prior = board.savedContentRevision
        board.save()
        if board.status == .failed {
            board.issue = board.saveFailure.guidance
            return false
        }
        if prior != board.savedContentRevision { account.didSave() }
        return true
    }

    func bindSync() {
        let id = book.id
        account.configureSync(id: id, title: book.name, library: library, save: { [weak board] in
            guard let board else { return false }
            guard !board.committingNotebookEdit, !board.inkBusy else { return false }
            board.save()
            return board.status == .saved || board.status == .unreadable
        }, mayReload: { [weak board] in board?.mayReload == true }, savedView: { [weak board] in
            guard let board, board.ready, !board.committingNotebookEdit, !board.inkBusy, !board.hasUnreportedInk, board.status == .saved else { return nil }
            return board.visible
        }) { [weak board, weak library] in
            guard let board, board.ready, !board.committingNotebookEdit,
                  board.lastNotebookEdit == nil || board.lastNotebookEditIsDurable,
                  let library, library.current.id == id else { throw WebBoardError.invalid }
            // Compare the same PencilKit representation after its on-disk quantization.
            let snapshot = board.status == .saved ? try library.current.store.load() : board.scene
            return try WebBoard.export(snapshot, visible: board.visible)
        }
    }

    func collectSelection(_ ink: PKDrawing) {
        guard !collectingQuestion, !account.workspaceLocked, board.ready, !board.inkBusy,
              library.current.id == book.id, let focus = TutorFocus(ink) else { return }
        guard let jpeg = focus.selectionImage.jpegData(compressionQuality: 0.72), jpeg.count <= 1_500_000 else {
            board.issue = String(localized: "选区太大，请缩小圈选后再收录。")
            return
        }
        // Remaining on the page must not finish an ongoing lecture recording.
        let previous = board.savedContentRevision
        board.save()
        guard board.status == .saved else { return }
        if previous != board.savedContentRevision { account.didSave() }
        let scope = library.workspace
        let generation = account.generation
        var draft = TutorMistake(id: UUID(), book: book.id, bounds: ink.bounds,
                                prompt: String(localized: "圈选笔迹"), reason: "", solution: "")
        draft.outcome = .unanswered
        draft.confirmedQuestion = true
        draft.created = .now
        if !board.isFocused, let anchor = Documents.questionPDFAnchor(ink, in: board.blocks) {
            draft.source = QuestionSource(book: book.id, block: anchor.block, page: anchor.page,
                                          bounds: anchor.bounds, pageCoordinates: true)
        } else {
            draft.source = QuestionSource(book: book.id, bounds: ink.bounds)
        }
        let card = draft
        collectingQuestion = true
        Task {
            defer { collectingQuestion = false }
            do {
                let saved = try await TutorMistakeStore.shared.collectSelection(card, scope: scope, image: jpeg)
                guard library.workspace == scope, account.generation == generation,
                      library.current.id == book.id, !account.workspaceLocked else { return }
                collectedQuestion = saved
            } catch {
                if library.current.id == book.id, account.generation == generation, !account.workspaceLocked {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    func undoSelectionCollection() {
        guard !collectingQuestion, !account.workspaceLocked, let card = collectedQuestion else { return }
        let scope = library.workspace
        let generation = account.generation
        collectingQuestion = true
        Task {
            defer { collectingQuestion = false }
            do {
                try await TutorMistakeStore.shared.undoCollectedSelection(card, scope: scope)
                guard library.workspace == scope, account.generation == generation,
                      !account.workspaceLocked else { return }
                collectedQuestion = nil
            } catch {
                if library.current.id == book.id, account.generation == generation, !account.workspaceLocked {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    func create(_ scene: Board, _ name: String = "") throws {
        guard library.current.id == book.id, !account.workspaceLocked, saveCurrent() else { throw CocoaError(.fileWriteUnknown) }
        try library.create(scene, title: name)
    }

    func chooseQuestionPlayback(_ offer: QuestionPlaybackOffer, _ option: QuestionPlaybackOffer.Candidate) {
        guard board.voice.questionPlaybackOffer?.id == offer.id else { return }
        guard acceptsQuestionPlayback, let scope = questionPlaybackScope, scope == offer.scope else {
            board.voice.cancelQuestionPlayback(nonce: offer.id)
            return
        }
        if !board.voice.chooseQuestionPlayback(nonce: offer.id, option: option, scope: scope) {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
        }
    }

    func navigate(_ target: Destination, questionPlayback scope: QuestionPlaybackScope? = nil) {
        board.voice.cancelQuestionPlayback()
        if target.reviewInk {
            guard let scope, questionPlaybackScope == scope, acceptsQuestionPlayback else { return }
            let source = target.block.flatMap { id in board.allBlocks.first(where: { $0.id == id }) }
            if target.block != source?.id || target.bounds == nil ||
                (target.pageCoordinates && (source?.kind != .pdf || source?.data == nil || target.page == nil)) {
                board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
                return
            }
        }
        if board.isFocused && (target.reviewInk || !board.blocks.contains(where: { $0.id == target.block })) {
            board.exitFocus()
            if target.reviewInk && board.isFocused { return }
        }
        if let formula = target.graphFormula {
            guard !account.workspaceLocked, library.current.id == book.id, library.current.directory == book.directory,
                  library.books.contains(where: { $0.id == book.id && !$0.archived }),
                  let id = target.block, let graph = board.blocks.first(where: { $0.id == id }),
                  formula.resolves(in: graph) else {
                board.issue = String(localized: "原公式已更改或移除，请重新搜索。")
                return
            }
            board.instrument = .move
            board.selected = id
            board.go(to: CGPoint(x: graph.frame.midX, y: graph.frame.midY), animated: false)
            graphLaunch = GraphLaunch(target: graph, sourceLayer: formula.layerID)
            return
        }
        // Switching a document page restores its ink into world coordinates.
        // Always read the actual block again after apply, including flip mode.
        if let id = target.block, var source = board.blocks.first(where: { $0.id == id }),
           let page = target.page, (0..<Documents.pageCount(source)).contains(page), source.page != page {
            source.page = page
            board.apply(source, centerNew: false)
        }
        let source = target.block.flatMap { id in board.blocks.first(where: { $0.id == id }) }
        if let bounds = target.bounds, target.reviewInk || target.pageCoordinates {
            let world: CGRect
            if target.pageCoordinates {
                guard let source, let page = target.page, source.page == page,
                      let converted = Documents.annotationBounds(bounds, page: page, in: source) else {
                    board.issue = String(localized: "无法定位原批注，请检查原文档和页码。")
                    return
                }
                world = converted
                if !target.reviewInk {
                    board.instrument = .move
                    board.selected = source.id
                }
            } else { world = bounds }
            board.go(to: CGPoint(x: world.midX, y: world.midY), animated: false)
            board.highlightSearch(world)
            if target.reviewInk {
                guard let scope, questionPlaybackScope == scope, acceptsQuestionPlayback,
                      let anchor = QuestionPlaybackAnchor(target: target, source: source), anchor.world == world,
                      board.voice.reviewInk(at: anchor, scope: scope) else {
                    board.issue = String(localized: "无法确定对应录音，已定位到原题。")
                    return
                }
            }
            return
        }
        guard let id = target.block, let item = source else {
            board.go(to: target.point)
            if let bounds = target.bounds { board.highlightSearch(bounds) }
            return
        }
        board.instrument = .move
        board.selected = id
        if item.kind == .recording {
            board.go(to: target.point)
            openRecording(item, location: target.recording)
            return
        }
        if item.pdfSizes != nil, let actual = board.activeBlock {
            board.tools.selectedPDF = item.id
            let page = PDFPageStrip.currentPlacement(in: actual)?.page ?? actual.frame
            let destination = CGPoint(x: page.midX, y: page.midY).applying(actual.worldToPDF.inverted())
            board.go(to: destination, animated: false)
        } else { board.go(to: CGPoint(x: item.frame.midX, y: item.frame.midY)) }
    }

    func editNew(_ kind: BlockKind) {
        var block = BoardBlock(kind: kind, title: kind == .text ? "文字" : "表格")
        if kind == .sheet {
            block.rows = Array(repeating: Array(repeating: "", count: 4), count: 5)
            block.frame.size = CGSize(width: 480, height: 210)
        }
        block.center(at: board.boardCenter)
        pending = block
        panel = .editor
    }

    private func openRecording(_ item: BoardBlock, location: RecordingLocation? = nil) {
        let voice = board.voice
        guard voice.selectForReview(item) else { return }
        if let location {
            voice.pause()
            voice.seek(location.time)
            voice.tab = location.summary ? 1 : 0
        }
        voice.expanded = true
    }

    func openBlock() {
        guard let item = board.activeBlock else { return }
        if item.kind == .recording { openRecording(item); return }
        if item.mathGraph != nil { graphLaunch = GraphLaunch(target:item); return }
        pending = item
        if item.kind == .sheet { sheetInPlace = item }
        else if item.kind == .text { board.beginCanvasText(item, existing: true) }
        else { perform { try presentReader(item) } }
    }

    func selection(_ item: BoardBlock) -> some View {
        HStack(spacing: 0) {
            Button(action: openBlock) { icon(item.kind == .recording ? "waveform" : item.kind == .text || item.kind == .sheet ? "pencil" : "book") }
                .accessibilityLabel("打开或编辑")
            if [.pdf, .epub, .word, .presentation].contains(item.kind) {
                let count = Documents.pageCount(item)
                let range = Documents.spreadRange(item.page, count: count, mode: item.mode)
                Button { page(item, -1) } label: { icon("chevron.left") }
                    .accessibilityLabel("上一页").disabled(range.lowerBound == 0)
                Text("\(item.page + 1)").monospacedDigit()
                Button { page(item, 1) } label: { icon("chevron.right") }
                    .accessibilityLabel("下一页").disabled(range.upperBound >= count)
            }
            if !item.continuousPDF && item.recording?.locked != true {
                Button { resize(item.id, 0.85) } label: { icon("minus.magnifyingglass") }.accessibilityLabel("缩小")
                Button { resize(item.id, 1/0.85) } label: { icon("plus.magnifyingglass") }.accessibilityLabel("放大")
            }
            Menu {
                if !item.continuousPDF && item.recording?.locked != true {
                    Button("向左旋转 15°") { rotate(item.id, -.pi/12) }
                    Button("向右旋转 15°") { rotate(item.id, .pi/12) }
                    Button("转正") { rotate(item.id, nil) }
                }
                if item.kind == .image || item.kind == .pdf {
                    Button("实况文本与翻译", systemImage: "text.viewfinder") {
                        pending = item
                        panel = .excerpt
                    }
                }
                if #available(iOS 26, *), item.kind == .image, item.mathArchive == nil, item.diagram == nil {
                    Button("图片批注", systemImage: "pencil.tip.crop.circle") {
                        pending = item
                        panel = .paperMarkup
                    }
                }
                if let graph = item.mathGraph {
                    Button("编辑坐标系",systemImage:"chart.xyaxis.line") { graphLaunch = GraphLaunch(target:item) }
                    Button("数学助教",systemImage:"sparkles") { graphLaunch = GraphLaunch(target:item,assistant:true) }
                    Button("导出图形 PDF",systemImage:"doc") {
                        share("pdf") { GraphDrawing(graph:graph,size:graph.outputSize(item.frame)).pdf() }
                    }
                }
                if item.diagram?.plot != nil {
                    Button("编辑函数图", systemImage: "function") {
                        pending = item
                        panel = .plot
                    }
                }
                if item.diagram != nil {
                    Button("拆分为笔迹和文字", systemImage: "square.on.square.dashed") {
                        perform { try board.splitDiagram(item) }
                    }
                }
                Button("复制") {
                    guard var copy = board.canvasBlockForAction(item.id) else { return }
                    copy.id = UUID().uuidString
                    copy.frame = copy.frame.offsetBy(dx: 32, dy: 32)
                    board.apply(copy, centerNew: false)
                }
                if item.supportsMarkup {
                    Button(item.mode == "double" ? "单页" : "双页") {
                        let mode = item.mode == "double" ? "single" : "double"
                        if item.kind == .pdf { changeMode(of: item, to: mode) }
                        else {
                            var copy = item
                            copy.mode = mode
                            board.apply(copy, centerNew: false)
                        }
                    }
                    Button("导出批注 PDF") {
                        let scene = board.scene
                        let above = Documents.blocksAbove(item.id, in: scene.blocks)
                        share("pdf") { try Documents.annotatedPDF(item, drawing: scene.drawing, above: above) }
                    }
                }
                Button("移除", role: .destructive) { board.change(item.id, to: nil) }
            } label: { icon("ellipsis") }.accessibilityLabel("更多操作")
        }.padding(3).deskMaterial()
    }

    func page(_ original: BoardBlock, _ step: Int) {
        var item = original
        let stride = Documents.paired(item.mode) ? 2 : 1
        let next = item.page - item.page % stride + step * stride
        guard next >= 0, next < Documents.pageCount(item) else { return }
        item.page = next
        board.apply(item)
    }

    func resize(_ id: String, _ ratio: CGFloat) {
        guard let original = board.canvasBlockForAction(id) else { return }
        var item = original
        let width = original.frame.width * ratio, height = original.frame.height * ratio
        guard min(width, height) >= 24, max(width, height) <= 8192 else { return }
        item.frame.size = CGSize(width: width, height: height)
        item.center(at: CGPoint(x: original.frame.midX, y: original.frame.midY))
        if item.kind == .text { item.size = min(96, max(8, item.size * ratio)) }
        board.apply(item)
    }

    func rotate(_ id: String, _ radians: CGFloat?) {
        guard var item = board.canvasBlockForAction(id) else { return }
        let angle = radians.map { item.rotation + $0 } ?? 0
        item.rotation = atan2(sin(angle), cos(angle))
        board.apply(item)
    }

    func paste() {
        guard !busy, !account.workspaceLocked, library.current.id == book.id else { return }
        let generation = account.generation
        let clipboard = UIPasteboard.general
        if let provider = clipboard.itemProviders.first,
           let type = provider.registeredContentTypes.first(where: { type in
               guard let ext = type.preferredFilenameExtension else { return false }
               return ["pdf", "xlsx", "pptx", "docx", "epub", "mov", "mp4", "csv", "png", "jpeg", "jpg", "heic"].contains(ext)
           }), let ext = type.preferredFilenameExtension {
            let name = provider.suggestedName ?? "文档"
            discardPendingPDFPages()
            busy = true
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                let base = (name as NSString).lastPathComponent as NSString
                let component = String(base.deletingPathExtension.prefix(90)) + "." + ext
                let local = root.appending(path: component)
                do {
                    guard let url, url.isFileURL else { throw DocumentError.invalid }
                    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          let bytes = info.fileSize, bytes <= Documents.maxBytes else { throw DocumentError.large }
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: local)
                    Task { @MainActor in
                        defer { busy = false; try? FileManager.default.removeItem(at: root) }
                        do {
                            let item = try await Documents.loadForPlacement(local, ownedTemporaryCopy: true)
                            guard !Task.isCancelled, importStillCurrent(generation) else { return }
                            try stageDocument(item)
                        } catch {
                            if importStillCurrent(generation) { board.issue = error.localizedDescription }
                        }
                    }
                } catch {
                    try? FileManager.default.removeItem(at: root)
                    Task { @MainActor in
                        busy = false
                        if importStillCurrent(generation) { board.issue = error.localizedDescription }
                    }
                }
            }
        } else if let data = clipboard.data(forPasteboardType: "com.adobe.pdf") {
            placePDF(data)
        } else if let image = clipboard.image, let data = image.pngData(), data.count <= Documents.maxBytes {
            let size = Documents.fit(image.size, in: CGSize(width: 520, height: 620))
            discardPendingPDFPages()
            staged = BoardBlock(kind: .image, title: "粘贴的图片", frame: CGRect(origin: .zero, size: size), data: data)
        } else if let text = clipboard.string {
            guard text.utf16.count <= 16000 else { board.issue = WebBoardError.large.localizedDescription; return }
            board.apply(BoardBlock(kind: .text, title: "粘贴的文字", text: text))
        } else { board.issue = String(localized: "支持的文档可从文件或剪贴板导入。") }
    }

    func importStillCurrent(_ generation: UInt64) -> Bool {
        library.current.id == book.id && !account.workspaceLocked && account.generation == generation
    }

    func placePDF(_ data: Data) {
        let generation = account.generation
        guard !busy, importStillCurrent(generation) else { return }
        discardPendingPDFPages()
        busy = true
        Task {
            defer { busy = false }
            do {
                let candidate = try await Task.detached(priority: .userInitiated) {
                    guard data.count <= Documents.maxBytes else { throw DocumentError.large }
                    return try Documents.pdfForPlacement(named: "文档.pdf", data: data)
                }.value
                guard !Task.isCancelled, importStillCurrent(generation) else { return }
                try stageDocument(candidate)
            } catch {
                if importStillCurrent(generation) { board.issue = error.localizedDescription }
            }
        }
    }

    func stageDocument(_ candidate: Documents.ImportCandidate, picker: DeskFileImportSelection? = nil) throws {
        discardPendingPDFPages()
        let item = candidate.block
        guard item.kind == .pdf else { staged = item; return }
        if let picker {
            switch try picker.insertToolbarSinglePDF(candidate, into: board, current: backupContext,
                                                     canvas: library.canvasID, writerGeneration: openingOwner()) {
            case .useExistingPlacement: break
            case .inserted: return
            case .retry: showFileImportRetry(); return
            }
        }
        if board.pages != nil && Documents.pageCount(item) <= 1 {
            guard try board.insertPages([NotePages.singleImportPage(item)]) else {
                showFileImportRetry()
                return
            }
            return
        }
        pdfImportOffer = (item.id, DeskFileImportSelection(context: backupContext, canvas: library.canvasID))
        if board.pages != nil { importedPDFChoice = candidate }
        else { staged = item }
    }

    func clearPDFImportOffer(_ id: String) {
        guard pdfImportOffer?.id == id else { return }
        pdfImportOffer = nil
        if pendingPDFPages?.candidate.block.id == id { pendingPDFPages = nil }
        if importedPDFChoice?.block.id == id { importedPDFChoice = nil }
        if staged?.id == id { staged = nil; placementPoint = nil }
    }

    private func currentPDFImportOffer(_ id: String) -> DeskFileImportSelection? {
        guard let offer = pdfImportOffer, offer.id == id, isCurrentImportDestination(offer.selection) else { return nil }
        guard offer.selection.context == backupContext else {
            clearPDFImportOffer(id)
            showFileImportRetry()
            return nil
        }
        return offer.selection
    }

    func canPlaceImportedPDF(_ id: String) -> Bool {
        currentPDFImportOffer(id) != nil
    }

    func placeWholeHandout(_ item: BoardBlock) {
        guard board.ready, currentPDFImportOffer(item.id) != nil else { return }
        importedPDFChoice = nil
        placementPoint = nil
        staged = item
    }

    func insertHandoutPages(_ candidate: Documents.ImportCandidate) {
        guard pendingPDFPages == nil, let selection = currentPDFImportOffer(candidate.block.id),
              let page = board.pdfInsertionPage,
              let pending = DeskPDFPageInsertion(candidate: candidate, selection: selection, destinationPage: page)
        else { return }
        importedPDFChoice = nil
        staged = nil
        pendingPDFPages = pending
        retryPDFPageInsertion(selection.id)
    }

    private func currentPDFPageInsertion(_ nonce: UUID) -> DeskPDFPageInsertion? {
        guard let pending = pendingPDFPages, pending.selection.id == nonce,
              isCurrentImportDestination(pending.selection),
              pending.isCurrent(in: backupContext, canvas: library.canvasID,
                                offerID: pdfImportOffer?.id, nonce: pdfImportOffer?.selection.id)
        else { return nil }
        return pending
    }

    func retryPDFPageInsertion(_ nonce: UUID) {
        guard var pending = currentPDFPageInsertion(nonce) else {
            cancelPDFPageInsertion(nonce)
            return
        }
        guard pending.status != .inserting else { return }
        guard board.containsPDFInsertionPage(pending.destinationPage) else {
            cancelPDFPageInsertion(nonce)
            showFileImportRetry()
            return
        }
        let accepted = pending.begin(canInsert: !busy && fileImportJob == nil &&
                                     acceptsPDFPageInsertion && board.canInsertPendingPDFPages)
        pendingPDFPages = pending
        guard accepted else { return }

        let selection = pending.selection
        let item = pending.candidate.block
        busy = true
        let task = Task {
            defer { endFileImportJob(selection) }
            do {
                let files = try await NotebookBackup.background { try NotePages.splitPDF(item) }
                guard !Task.isCancelled, fileImportJob?.selection.id == nonce,
                      var current = currentPDFPageInsertion(nonce), current.status == .inserting else { return }
                let page = current.destinationPage
                guard board.containsPDFInsertionPage(page) else {
                    clearPDFImportOffer(item.id)
                    showFileImportRetry()
                    return
                }
                let accepted = try current.commit(canInsert: acceptsPDFPageInsertion && board.canInsertPendingPDFPages) {
                    try board.insertPages(files, after: page)
                }
                guard accepted else { pendingPDFPages = current; return }
                clearPDFImportOffer(item.id)
            } catch {
                guard !Task.isCancelled, currentPDFPageInsertion(nonce) != nil else { return }
                clearPDFImportOffer(item.id)
                board.issue = error.localizedDescription
            }
        }
        fileImportJob = (selection, task)
    }

    func expirePDFPageInsertion(_ nonce: UUID) {
        guard let pending = pendingPDFPages, pending.selection.id == nonce else { return }
        let sameDestination = isCurrentImportDestination(pending.selection) && pending.selection.context == backupContext
        cancelPDFPageInsertion(nonce)
        if sameDestination && acceptsPDFPageInsertion { showFileImportRetry() }
    }

    func cancelPDFPageInsertion(_ nonce: UUID) {
        guard let pending = pendingPDFPages, pending.selection.id == nonce,
              pdfImportOffer?.selection.id == nonce else { return }
        if fileImportJob?.selection.id == nonce { fileImportJob?.task.cancel() }
        clearPDFImportOffer(pending.candidate.block.id)
    }

    func discardPendingPDFPages() {
        if let pendingPDFPages { cancelPDFPageInsertion(pendingPDFPages.selection.id) }
    }

    func importPhoto(_ item: PhotosPickerItem) {
        guard !busy else { return }
        discardPendingPDFPages()
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw DocumentError.invalid }
                guard data.count <= Documents.maxBytes else { throw DocumentError.large }
                let block = try await Task.detached(priority: .userInitiated) {
                    guard let source = Documents.imageSource(for: data),
                          let type = CGImageSourceGetType(source),
                          let ext = UTType(type as String)?.preferredFilenameExtension,
                          let image = Documents.thumbnail(from: source, maxPixel: 1600) else { throw DocumentError.invalid }
                    let size = Documents.fit(image.size, in: CGSize(width: 520, height: 620))
                    return BoardBlock(kind: .image, title: String(localized: "照片") + "." + ext,
                                      frame: CGRect(origin: .zero, size: size), data: data)
                }.value
                guard !Task.isCancelled, library.current.id == book.id, !account.workspaceLocked else { return }
                staged = block
            } catch { board.issue = error.localizedDescription }
        }
    }

    func beginDeskFileImport() {
        beginDeskFileImport(fromPageToolbar: false)
    }

    func beginDeskFileImport(fromPageToolbar: Bool) {
        guard panel == nil, fileImportSelection == nil, fileImportJob == nil, !busy, !showLibrary,
              library.current.id == book.id, library.current.directory == book.directory,
              !account.workspaceLocked else { return }
        let origin: DeskFileImportSelection.Origin = fromPageToolbar ? .pageToolbar(board.pdfInsertionPage) : .ordinary
        filesOpen = false
        fileImportSelection = DeskFileImportSelection(context: backupContext, canvas: library.canvasID, origin: origin)
        panel = .importFile
    }

    func cancelDeskFileImport(keepingWorkspace: String? = nil) {
        if let selection = fileImportSelection, Optional(selection.context.workspace) != keepingWorkspace {
            fileImportSelection = nil
            if panel == .importFile { panel = nil }
            if let url = selection.url { discardPickedCopy(url) }
        }
        if let job = fileImportJob, Optional(job.selection.context.workspace) != keepingWorkspace {
            // Keep this slot until the worker drops its buffers and removes its own temporary file.
            job.task.cancel()
        }
        if let offer = pdfImportOffer, Optional(offer.selection.context.workspace) != keepingWorkspace {
            clearPDFImportOffer(offer.id)
        }
    }

    private func endFileImportJob(_ selection: DeskFileImportSelection?) {
        if let selection {
            guard fileImportJob?.selection.id == selection.id else { return }
            fileImportJob = nil
        }
        busy = false
    }

    func finishDeskFileImport() {
        guard let selection = fileImportSelection else { return }
        fileImportSelection = nil
        guard let url = selection.url else { return } // Cancellation is not an import error.
        guard isCurrentImportDestination(selection) else {
            discardPickedCopy(url)
            return
        }
        guard !busy, fileImportJob == nil, selection.context == backupContext, url.isFileURL else {
            discardPickedCopy(url)
            showFileImportRetry()
            return
        }
        loadAcceptedFile(url, importedCopy: true, picker: selection)
    }

    private func isCurrentImportDestination(_ picker: DeskFileImportSelection) -> Bool {
        !showLibrary && !account.workspaceLocked && library.current.directory == book.directory &&
            picker.ownsDestination(backupContext, canvas: library.canvasID)
    }

    private func canFinishFileImport(_ picker: DeskFileImportSelection?, context: NotebookBackupTicket) -> Bool {
        guard !Task.isCancelled else { return false }
        if let picker {
            guard fileImportJob?.selection.id == picker.id, isCurrentImportDestination(picker) else { return false }
            guard context == backupContext else {
                showFileImportRetry()
                return false
            }
            return true
        }
        return context == backupContext && !account.workspaceLocked
    }

    private func showFileImportRetry() {
        board.issue = String(localized: "这次导入未完成。请在当前笔记重新选择文件。")
    }

    private func discardPickedCopy(_ url: URL) {
        guard url.isFileURL,
              url.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // Called only by the system file-URL delivery path. A rejected URL is never
    // retained here, read, or granted a security scope for a later retry.
    func load(_ externalURL: URL) {
        let ownsDestination = !account.workspaceLocked && library.workspaceIsReadable &&
            library.workspace == account.intendedWorkspaceKey &&
            library.current.id == book.id && library.current.directory == book.directory
        switch ExternalEditableBackupAdmission.evaluate(externalURL, ownsDestination: ownsDestination, busy: busy) {
        case .ignore:
            return
        case .notifyBusy:
            let notice = String(localized: "这次没有打开备份。请等当前操作结束，再从「文件」重试。")
            board.issue = ExternalEditableBackupAdmission.appendingNotice(notice, to: board.issue)
        case .accept:
            loadAcceptedFile(externalURL)
        }
    }

    private func loadAcceptedFile(_ url: URL, importedCopy: Bool = false, legacyBackupOnly: Bool = false,
                                  picker: DeskFileImportSelection? = nil) {
        guard url.isFileURL, !busy, !account.workspaceLocked, library.current.id == book.id else { return }
        discardPendingPDFPages()
        busy = true
        let context = backupContext
        let task = Task {
            defer {
                endFileImportJob(picker)
                if importedCopy { discardPickedCopy(url) }
            }
            do {
                let ext = url.pathExtension.lowercased()
                let isBackup = ext == "mwpk" || ext == "mileswrite"
                if legacyBackupOnly && ext != "mileswrite" { throw BackupSelectionError() }
                if isBackup {
                    // Only a dedicated legacy backup extension enters restore;
                    // ordinary JSON files do not silently become notebooks.
                    let legacy = ext == "mileswrite"
                    let limit = legacy ? WebBoard.legacyRecoveryLimit : NotebookBackup.limit
                    let new = try await NotebookBackup.background {
                        let copy = try Documents.importCopy(url, limit: limit, ownedTemporaryCopy: importedCopy)
                        defer { copy?.discard() }
                        let input = copy?.file ?? url
                        let info = try input.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                        guard info.isRegularFile == true, info.isSymbolicLink != true,
                              let size = info.fileSize, size <= limit else { throw WebBoardError.large }
                        let data = try Data(contentsOf: input, options: .mappedIfSafe)
                        try Task.checkCancellation()
                        return legacy ? try WebBoard.readLegacyBackup(data) : try BoardStore.readBackup(data)
                    }
                    guard canFinishFileImport(picker, context: context) else { return }
                    if legacyBackupOnly && (!board.ready || board.inkBusy || board.voice.locked) { return }
                    let name = url.deletingPathExtension().lastPathComponent
                    if legacy {
                        guard saveCurrent() else { throw CocoaError(.fileWriteUnknown) }
                        try account.restoreLegacyBackup(new, title: name, to: library)
                    } else {
                        try create(new, name)
                    }
                } else {
                    let candidate = try await Documents.loadForPlacement(url, ownedTemporaryCopy: importedCopy)
                    guard canFinishFileImport(picker, context: context) else { return }
                    if picker != nil {
                        let file = candidate.block
                        let insertsPage = file.kind == .pdf && board.pages != nil && Documents.pageCount(file) == 1
                        guard board.ready, !insertsPage || board.canEditPages else { showFileImportRetry(); return }
                    }
                    try stageDocument(candidate, picker: picker)
                }
            } catch {
                if canFinishFileImport(picker, context: context) {
                    board.issue = error.localizedDescription
                }
            }
        }
        if let picker { fileImportJob = (picker, task) }
    }

    func sharePDF() {
        guard board.ready else { return }
        perform {
            let requestedNotebook = board.pages != nil
            if requestedNotebook {
                guard !busy else { return }
                board.finishCanvasText()
            }
            let scope = try NotebookPDFExport.scope(pages: board.pages, selected: board.activeBlock)
            let scene = board.scene
            switch scope {
            case let .notebook(pages):
                beginNotebookPDFExport(scene, pages: pages)
            case let .attachment(item):
                guard !requestedNotebook else { throw DocumentError.invalid }
                try shareFile("pdf") { url in
                    let data = try Documents.annotatedPDF(item, drawing: scene.drawing,
                                                         above: Documents.blocksAbove(item.id, in: scene.blocks))
                    try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
                }
            }
        }
    }

    private func beginNotebookPDFExport(_ scene: Board, pages: NotePages) {
        guard !busy, notebookPDFExport == nil else { return }
        let ticket = NotebookPDFExportTicket(book: book.id, directory: book.directory,
                                              workspace: library.workspace, generation: account.generation,
                                              canvas: library.canvasID, surface: notebookPDFExportSurface)
        guard ownsNotebookPDFExport(ticket) else { return }
        #if DEBUG && targetEnvironment(simulator)
        let holdFirstPage: Bool
        do {
            holdFirstPage = try NotebookPDFExportUITestGate.claim(ticket.id, book: book, workspace: library.workspace)
        } catch {
            board.issue = "PDF UI fixture is not authorized for this notebook."
            return
        }
        #endif
        let title = book.name
        notebookPDFExport = NotebookPDFExportProgress(ticket: ticket, total: pages.sheets.count)
        busy = true
        notebookPDFExportTask = Task { @MainActor in
            var unpublished: NotebookPDFExport.Prepared?
            defer {
                if let unpublished { try? FileManager.default.removeItem(at: unpublished.directory) }
                finishNotebookPDFExport(ticket)
            }
            func check() throws {
                try Task.checkCancellation()
                guard notebookPDFExport?.ticket == ticket, ownsNotebookPDFExport(ticket) else {
                    throw CancellationError()
                }
            }
            do {
                let prepared = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: ticket.id,
                                                                          title: title, check: check) { count in
                    guard notebookPDFExport?.ticket == ticket else { return }
                    notebookPDFExport?.completed = count
                    #if DEBUG && targetEnvironment(simulator)
                    if holdFirstPage && count == 1 { try await NotebookPDFExportUITestGate.waitForCancel(ticket.id) }
                    #endif
                }
                unpublished = prepared
                try check()
                // Adopt only this completed job into the existing share sheet
                // and its cleanup. No progress view has a partial URL to share.
                finishNotebookPDFExport(ticket)
                try showDeskShare(DeskShareSession(url: prepared.url, ownedDirectory: prepared.directory))
                unpublished = nil
            } catch is CancellationError {
                // The job-specific staging directory is cleaned at the owner.
            } catch {
                if notebookPDFExport?.ticket == ticket, ownsNotebookPDFExport(ticket) {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    private func finishNotebookPDFExport(_ ticket: NotebookPDFExportTicket) {
        guard notebookPDFExport?.ticket == ticket else { return }
        notebookPDFExport = nil
        notebookPDFExportTask = nil
        busy = false
    }

    func cancelNotebookPDFExport() {
        guard let ticket = notebookPDFExport?.ticket else { return }
        let task = notebookPDFExportTask
        finishNotebookPDFExport(ticket)
        task?.cancel()
    }

    func share(_ ext: String, _ create: () throws -> Data) {
        guard board.ready else { return }
        perform {
            let data = try create()
            try shareFile(ext) { try data.write(to: $0, options: [.atomic, .completeFileProtectionUnlessOpen]) }
        }
    }
    private var backupContext: NotebookBackupTicket {
        NotebookBackupTicket(book: library.current.id, workspace: library.workspace, generation: account.generation)
    }

    func beginFileBackup(_ picker: DeskPanel) {
        guard (picker == .backupFolder || picker == .restoreBackup || picker == .restoreLegacyBackup || picker == .driveV2Backup),
              !busy, board.ready,
              !board.inkBusy, !board.voice.locked, !account.workspaceLocked, library.current.id == book.id else { return }
        filesOpen = false
        backupTicket = backupContext
        backupPickerID = UUID()
        panel = picker
    }

    func cancelFileBackup() {
        backupTicket = nil
        backupPickerID = nil
        backupJob?.cancel()
        if panel == .backupFolder || panel == .restoreBackup || panel == .restoreLegacyBackup || panel == .driveV2Backup { panel = nil }
    }

    private func finishBackupPicker(_ pickerID: UUID?) -> NotebookBackupTicket? {
        guard let pickerID, pickerID == backupPickerID, let expected = backupTicket else { return nil }
        backupPickerID = nil
        backupTicket = nil
        panel = nil
        return expected
    }

    func completeLegacyFileRestore(_ url: URL?, pickerID: UUID?) {
        guard let expected = finishBackupPicker(pickerID), let url, expected == backupContext,
              book.id == expected.book, !busy, board.ready, !board.inkBusy, !board.voice.locked,
              !account.workspaceLocked else { return }
        loadAcceptedFile(url, importedCopy: true, legacyBackupOnly: true)
    }

    func completeFileBackup(_ url: URL?, restore: Bool, pickerID: UUID?) {
        guard let expected = finishBackupPicker(pickerID) else { return }
        guard let url, !busy, expected == backupContext, book.id == expected.book, !account.workspaceLocked,
              board.ready, !board.inkBusy, !board.voice.locked, saveCurrent() else { return }
        let title = book.name
        let snapshot = restore ? nil : board.scene
        busy = true
        backupJob = Task { @MainActor in
            defer { busy = false; backupJob = nil }
            do {
                if let snapshot {
                    let destination = try await NotebookBackup.background {
                        let bytes = try NotebookBackup.archive(snapshot)
                        return try NotebookBackup.withGrant(url) { try NotebookBackup.write(bytes, to: url, title: title) }
                    }
                    try Task.checkCancellation()
                    guard expected == backupContext, !account.workspaceLocked else { return }
                    board.issue = String(localized: "备份已写入所选位置。若选择了 iCloud Drive，请在「文件」中查看上传状态。") + "\n" + destination.lastPathComponent
                } else {
                    let copy = try await NotebookBackup.background {
                        try NotebookBackup.withGrant(url) { try NotebookBackup.read(url) }
                    }
                    try Task.checkCancellation()
                    guard expected == backupContext, !account.workspaceLocked else { return }
                    try create(copy, url.deletingPathExtension().lastPathComponent)
                }
            } catch {
                guard !Task.isCancelled, expected == backupContext, !account.workspaceLocked else { return }
                board.issue = error.localizedDescription
            }
        }
    }


    private func requireDriveV2(_ ticket: NotebookBackupTicket) throws {
        try Task.checkCancellation()
        guard panel == .driveV2Backup, ticket == backupContext, book.id == ticket.book,
              CloudAccount.cloudAccountsEnabled, account.drive, account.inAccountWorkspace,
              !account.workspaceLocked, !account.usesApple, !account.isAdmin,
              board.ready, !board.inkBusy, !board.voice.locked else { throw CloudFailure.identity }
    }

    func driveV2Entries(_ ticket: NotebookBackupTicket, after: String?) async throws -> DriveV2Staging.EntryPage {
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        let entries = try await DriveV2Staging(drive: drive).entries(after: after)
        try requireDriveV2(ticket)
        return entries
    }

    func createDriveV2Backup(_ ticket: NotebookBackupTicket) async throws {
        try requireDriveV2(ticket)
        guard !busy, saveCurrent() else { throw DocumentError.invalid }
        let title = book.name
        let snapshot = board.scene
        let bytes = try await NotebookBackup.background {
            try NotebookBackup.archive(snapshot, limit: DriveV2Lab.maxSize, oversized: DriveV2Staging.Failure.tooLarge)
        }
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        _ = try await DriveV2Staging(drive: drive).backup(bytes, book: ticket.book, title: title,
                                                        privateRoot: DriveV2Staging.userState)
        try requireDriveV2(ticket)
    }

    func restoreDriveV2Backup(_ entry: DriveV2Staging.Entry, ticket: NotebookBackupTicket) async throws {
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        let bytes = try await DriveV2Staging(drive: drive).restore(entry)
        let copy = try await NotebookBackup.background { try BoardStore.readBackup(bytes) }
        try requireDriveV2(ticket)
        guard !busy else { throw DocumentError.invalid }
        // Use the existing safe operation that creates a new notebook with a different ID.
        try create(copy, entry.title.isEmpty ? String(localized: "笔记备份") : entry.title)
        cancelFileBackup()
    }

    func showDeskShare(_ session: DeskShareSession) throws {
        guard sharing == nil else { throw DocumentError.invalid }
        sharing = session
        panel = .share
    }

    private func shareFile(_ ext: String, write: (URL) throws -> Void) throws {
        let name = book.name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        let url = root.appending(path: String(name.prefix(50)) + "." + ext)
        let session = DeskShareSession(url: url, ownedDirectory: root)
        do {
            try write(url)
            try showDeskShare(session)
        } catch {
            session.discardOwnedDirectory()
            throw error
        }
    }

    func finishDeskShare(_ session: DeskShareSession, nativeCompleted: Bool) {
        if DeskShareSession.finish(session, active: &sharing, nativeCompleted: nativeCompleted), panel == .share {
            panel = nil
        }
    }

    func nameFromContent() {
        let id = book.id
        busy = true
        Task {
            defer { busy = false }
            do {
                guard TutorSources.permitsCanvasCapture(board.allBlocks, in: board.visible) else {
                    throw DocumentError.pdfExtraction
                }
                let title = try await Tutor.name(account: account,
                    context: "",
                    snapshot: board.snapshot())
                guard library.current.id == id else { return }
                self.title = title
                rename = true
            } catch { board.issue = error.localizedDescription }
        }
    }
}

struct ScanCamera: UIViewControllerRepresentable {
    let finished: (Result<Data, Error>?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finished: finished) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scan = VNDocumentCameraViewController()
        scan.delegate = context.coordinator
        return scan
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    final class Delegate: NSObject, VNDocumentCameraViewControllerDelegate {
        let finished: (Result<Data, Error>?) -> Void
        init(finished: @escaping (Result<Data, Error>?) -> Void) { self.finished = finished }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finished(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finished(.failure(error))
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let document = PDFDocument()
            for i in 0..<scan.pageCount {
                guard let page = PDFPage(image: scan.imageOfPage(at: i)) else { finished(.failure(DocumentError.invalid)); return }
                document.insert(page, at: i)
            }
            guard let data = document.dataRepresentation() else { finished(.failure(DocumentError.invalid)); return }
            finished(.success(data))
        }
    }
}


/// Import a provider-owned copy, including cloud files and custom notebook extensions.
/// Presented through the desk's single sheet so an earlier hidden picker cannot consume the event.
struct BoardFilePicker: UIViewControllerRepresentable {
    var types: [UTType] = [.data, .content]
    var asCopy = true
    let finish: (URL?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Delegate: NSObject, UIDocumentPickerDelegate {
        let finish: (URL?) -> Void
        init(_ finish: @escaping (URL?) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
    }
}
