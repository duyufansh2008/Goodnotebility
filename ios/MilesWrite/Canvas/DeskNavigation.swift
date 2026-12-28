import SwiftUI
import PencilKit
import PDFKit

struct Destination {
    var point: CGPoint
    let block: String?
    let page: Int?
    var bounds: CGRect?
    var pageCoordinates = false
    var recording: RecordingLocation?
    var graphFormula: GraphFormulaLocation?
    var reviewInk = false
    var questionSheet: QuestionSheetAnchor?

    func resolvingSheet(in pages: NotePages?) -> Destination? {
        guard let questionSheet else { return self }
        guard block == nil, page == nil, !pageCoordinates, recording == nil, graphFormula == nil,
              let rect = questionSheet.resolve(in: pages) else { return nil }
        var result = self
        result.bounds = rect
        result.point = CGPoint(x: rect.midX, y: rect.midY)
        return result
    }
}

struct NotebookDestination {
    let notebook: Notebook
    let value: Destination
    var questionPlayback: QuestionPlaybackDestination?
}

enum StudyReturn {
    case question(UUID)
    case search(SearchResume)
}

extension WritingDesk {
    func navigate(_ destination: Destination, questionPlayback scope: QuestionPlaybackScope? = nil) {
        board.voice.cancelQuestionPlayback()
        guard let target = destination.resolvingSheet(in: board.pages) else {
            board.issue = String(localized: "找不到原纸页，题卡仍保留在题目本中。", table: "Questions")
            return
        }
        if target.reviewInk {
            guard let scope, questionPlaybackScope == scope, acceptsQuestionPlayback else { return }
            let source = target.block.flatMap { id in board.allBlocks.first(where: { $0.id == id }) }
            if target.block != source?.id || target.bounds == nil ||
                (target.pageCoordinates && (source?.kind != .pdf || source?.data == nil || target.page == nil)) {
                board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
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
                    board.issue = String(localized: "无法确定对应录音，已定位到原题。", table: "Recording")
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

    func openRecording(_ item: BoardBlock, location: RecordingLocation? = nil) {
        let voice = board.voice
        guard voice.selectForReview(item) else { return }
        if let location {
            voice.pause()
            voice.seek(location.time)
            voice.tab = location.summary ? 1 : 0
        }
        voice.expanded = true
    }

    private var currentLiveSource: Bool {
        activeRecordingScene && library.workspaceIsReadable && library.current.id == book.id &&
        library.current.directory == book.directory && !library.current.archived && board.ready &&
        !board.committingNotebookEdit && !board.inkBusy && !board.typingOnCanvas
    }

    func openSearchForInspection() {
        if board.voice.capturing {
            guard currentLiveSource else { return }
            panel = .search
        } else if saveCurrent() { panel = .search }
    }

    func openFullQuestions(_ open: @escaping @MainActor () -> Void) {
        requestRecordingNavigation { if saveCurrent(), beginQuestionPlaybackCover() { open() } }
    }

    private func requestRecordingNavigation(validTarget: @escaping @MainActor () -> Bool = { true },
                                            _ open: @escaping @MainActor () -> Void) {
        guard board.voice.capturing else { open(); return }
        guard currentLiveSource, let take = board.voice.activeTakeForControls else { return }
        liveNavigation = .init(source: NotebookBackupTicket(book: book.id, workspace: library.workspace,
                                                            generation: account.generation),
                               take: take, validTarget: validTarget, action: .open(open))
    }

    func finishRecordingAndNavigate(_ request: LiveRecordingNavigation) {
        guard currentLiveSource, request.matches(book: book.id, workspace: library.workspace,
              generation: account.generation, take: board.voice.activeTakeForControls) else { return }
        guard board.status != .failed else { board.issue = board.saveFailure.guidance; return }
        guard request.validTarget() else {
            board.issue = String(localized: "目标已变化，未结束录音。请重新查找。")
            return
        }
        switch request.action {
        case .open(let open):
            guard board.voice.finish() else { return }
            open()
        case .leave(let destination):
            // The notebook path checks capacity before stopping and can retain an interrupted draft.
            if saveCurrentBeforeNotebookDeparture(to: destination, confirmedTake: request.take) {
                completeNotebookDeparture(to: destination)
            }
        }
    }

    @discardableResult
    func openResult(_ book: Notebook, _ target: Destination, questionPlayback origin: QuestionPlaybackDestination? = nil,
                    didOpen: (@MainActor () -> Void)? = nil) -> Bool {
        if target.reviewInk {
            guard let origin, questionPlaybackScope == origin.scope else { return false }
            guard origin.stillAddresses(target, notebook: book, board: board) else {
                board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
                return false
            }
        } else {
            abandonQuestionPlayback()
        }
        guard !account.workspaceLocked, !book.archived, book.directory == library.current.directory,
              let entry = library.books.first(where: { $0.id == book.id && !$0.archived }) else { return false }
        if board.voice.capturing {
            guard currentLiveSource else { return false }
            if entry.id == self.book.id {
                let block = target.block.flatMap { id in board.blocks.first { $0.id == id } }
                let route = LiveRecordingSearchRoute.resolve(target, block: block, focused: board.isFocused, pages: board.pages)
                switch route {
                case .point(let location, let highlight):
                    board.go(to: location, animated: false)
                    if let highlight { board.highlightSearch(highlight) }
                    didOpen?()
                    return true
                case .missing:
                    board.issue = String(localized: "目标已变化，未结束录音。请重新查找。")
                    return false
                case .needsFullNavigation: break
                }
            }
            // Opening a different editor/player is not a read-only peek. Never
            // stop a take merely because a search suggestion was selected.
            // A packed attachment in another notebook, or an ink-to-audio
            // target, cannot be verified without loading a second document or
            // activating playback. Do not end a take on a guess.
            if target.reviewInk || (entry.id != self.book.id && (target.questionSheet != nil || target.block != nil || target.page != nil ||
                target.recording != nil || target.graphFormula != nil)) {
                board.issue = String(localized: "录音仍在继续。要打开这个跨笔记或播放目标，请先在工具栏结束录音。")
                return false
            }
            let validTarget: @MainActor () -> Bool = {
                guard entry.directory == library.current.directory,
                      library.books.contains(where: { $0.id == entry.id && !$0.archived && $0.directory == entry.directory })
                else { return false }
                if entry.id != self.book.id { return true } // Verified book-only navigation.
                let live = target.block.flatMap { id in board.allBlocks.first { $0.id == id } }
                return LiveRecordingSearchRoute.targetStillExists(target, block: live, pages: board.pages)
            }
            guard validTarget() else {
                board.issue = String(localized: "目标已变化，未结束录音。请重新查找。")
                return false
            }
            requestRecordingNavigation(validTarget: validTarget) { openResult(book, target, didOpen: didOpen) }
            return false
        }
        if origin != nil, board.voice.locked {
            board.issue = String(localized: "请先完成当前录音或转写，再打开另一段录音。", table: "Recording")
            return false
        }
        guard saveCurrent() else { return false }
        do {
            if let origin {
                // Bind a cross-notebook request to the actual newly opened
                // destination, never to the departing desk's canvas.
                let sameBook = library.current.id == entry.id
                if !sameBook { try library.open(entry) }
                guard !account.workspaceLocked, library.workspaceIsReadable,
                      account.generation == origin.scope.generation, library.workspace == origin.scope.workspace,
                      library.current.id == entry.id, library.current.directory == entry.directory else { return false }
                let files = try entry.store.journalFiles()
                // saveCurrent may legitimately advance this desk's own revision.
                // It cannot authorize a change in a different notebook.
                let ownSavePreservesSource = sameBook && origin.liveSource?.matches(target, board: board) == true
                guard files == origin.files || ownSavePreservesSource else {
                    board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
                    return false
                }
                let scope = QuestionPlaybackScope(book: entry.id, directory: entry.directory, workspace: origin.scope.workspace,
                                                  generation: origin.scope.generation, canvas: library.canvasID, editor: origin.scope.editor)
                let admission = QuestionPlaybackDestination(scope: scope, target: origin.target, files: files,
                                                            liveSource: origin.liveSource)
                guard admission.stillAddresses(target, notebook: entry, board: board) else {
                    board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
                    return false
                }
                destination = NotebookDestination(notebook: entry, value: target, questionPlayback: admission)
            } else if library.current.id == entry.id && board.ready { navigate(target) }
            else {
                if library.current.id != entry.id { try library.open(entry) }
                destination = NotebookDestination(notebook: entry, value: target)
            }
            showLibrary = false
            didOpen?()
            return true
        } catch {
            board.issue = error.localizedDescription
            return false
        }
    }
}

struct LiveRecordingNavigation {
    let source: NotebookBackupTicket
    let take: String
    var validTarget: @MainActor () -> Bool = { true }
    enum Action {
        case open(@MainActor () -> Void)
        case leave(Notebook?)
    }
    let action: Action
    func matches(book: UUID, workspace: String, generation: UInt64, take current: String?) -> Bool {
        source == NotebookBackupTicket(book: book, workspace: workspace, generation: generation) && current == take
    }
}

enum LiveRecordingSearchRoute: Equatable {
    case point(CGPoint, CGRect?)
    case needsFullNavigation
    case missing

    static func targetStillExists(_ target: Destination, block: BoardBlock?, pages: NotePages? = nil) -> Bool {
        guard target.resolvingSheet(in: pages) != nil else { return false }
        if let id = target.block, block?.id != id { return false }
        if let page = target.page {
            guard let block, page >= 0, page < Documents.pageCount(block) else { return false }
        }
        if let live = target.recording {
            guard let note = block?.recording, live.time.isFinite, note.duration.isFinite,
                  live.time >= 0, live.time <= note.duration else { return false }
        }
        if let graph = target.graphFormula {
            guard let block, graph.resolves(in: block) else { return false }
        }
        return true
    }

    static func resolve(_ destination: Destination, block: BoardBlock?, focused: Bool, pages: NotePages? = nil) -> Self {
        guard let target = destination.resolvingSheet(in: pages) else { return .missing }
        if let id = target.block, block?.id != id { return .missing }
        guard !focused, target.recording == nil, !target.reviewInk, target.graphFormula == nil else {
            return .needsFullNavigation
        }
        if let page = target.page, let block, block.page != page { return .needsFullNavigation }
        var bounds = target.bounds
        if target.pageCoordinates {
            guard let source = block, let page = target.page, let original = bounds,
                  let world = Documents.annotationBounds(original, page: page, in: source) else { return .missing }
            bounds = world
        }
        if let rect = bounds {
            guard !rect.isEmpty, !rect.isInfinite, rect.midX.isFinite, rect.midY.isFinite else { return .missing }
            return .point(CGPoint(x: rect.midX, y: rect.midY), rect)
        }
        let point = target.point
        guard point.x.isFinite, point.y.isFinite else { return .missing }
        return .point(point, nil)
    }
}
