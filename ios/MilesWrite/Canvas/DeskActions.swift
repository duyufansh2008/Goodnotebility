import SwiftUI
import PencilKit
import PDFKit

struct RecordingDraftDeparture {
    let source: RecordingNotebookLeaveIntent
    let destination: Notebook?
    let failure: RecordingSession.CommitFailure
    let message: String
}

struct RecordingNotebookLeaveIntent: Equatable {
    let book: UUID
    let directory: URL
    let workspace: String
    let generation: UInt64
    let canvas: String
    let take: String

    static func permitsSave(capturing: Bool, activeTake: String?, confirmedTake: String?) -> Bool {
        if !capturing { return confirmedTake == nil }
        guard let activeTake, !activeTake.isEmpty else { return false }
        return activeTake == confirmedTake
    }

    enum Decision: Equatable { case proceed, stale, capacity }

    func decision(current: Self?, count: Int, limit: Int, hasVisibleAppendTarget: Bool) -> Decision {
        guard let current, self == current else { return .stale }
        return count >= limit && !hasVisibleAppendTarget ? .capacity : .proceed
    }
}

// Creating another notebook has the same recording boundary as any
// unconfirmed departure, but it reports a typed reason to throwing callers.
enum NotebookCreationAdmission: LocalizedError, Equatable {
    case recordingActive

    var errorDescription: String? {
        String(localized: "请先在工具栏结束录音，再切换笔记。", table: "Recording")
    }

    @MainActor
    static func require(current: Bool, workspaceLocked: Bool, capturing: Bool, save: () -> Bool) throws {
        guard current, !workspaceLocked else { throw CocoaError(.fileWriteUnknown) }
        guard !capturing else { throw Self.recordingActive }
        guard save() else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension WritingDesk {
    func perform(_ action: () throws -> Void) {
        do { try action() } catch { board.issue = error.localizedDescription }
    }

    func requestNotebookDeparture(to destination: Notebook? = nil) {
        if board.voice.capturing {
            guard !board.inkBusy, !board.committingNotebookEdit, let take = board.voice.activeTakeForControls,
                  let intent = recordingLeaveIntent(for: take, to: destination) else { return }
            closePopups()
            liveNavigation = .init(source: NotebookBackupTicket(book: book.id, workspace: library.workspace,
                                                                generation: account.generation),
                                   take: take, validTarget: {
                intent == recordingLeaveIntent(for: take, to: destination)
            }, action: .leave(destination))
        } else if saveCurrentBeforeNotebookDeparture(to: destination, closeMenus: closePopups) {
            completeNotebookDeparture(to: destination)
        }
    }

    func saveCurrentBeforeNotebookDeparture(to destination: Notebook? = nil, confirmedTake: String? = nil,
                                            closeMenus: () -> Void = {}) -> Bool {
        guard RecordingNotebookLeaveIntent.permitsSave(capturing: board.voice.capturing,
              activeTake: board.voice.activeTakeForControls, confirmedTake: confirmedTake) else { return false }
        let ordinary = !book.store.practiceLayout
        let take = ordinary ? board.voice.activeTakeForControls : nil
        let intent = take.flatMap { recordingLeaveIntent(for: $0, to: destination) }
        guard !ordinary || !board.voice.capturing || intent != nil else { return false }
        closeMenus()
        let saved = saveCurrent(beforeFinishingRecording: {
            guard !board.inkBusy, RecordingNotebookLeaveIntent.permitsSave(capturing: board.voice.capturing,
                  activeTake: board.voice.activeTakeForControls, confirmedTake: confirmedTake) else { return false }
            guard ordinary else { return true }
            guard let take else { return !board.voice.capturing }
            guard board.voice.activeTakeForControls == take, let intent,
                  let current = recordingLeaveIntent(for: take, to: destination) else { return false }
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
                    String(localized: "画板对象已满，录音尚未结束。请先腾出一个对象位置，或在工具栏点「结束录音」，再决定是否离开。", table: "Recording")
                return false
            }
        }, checkDraftOnDeparture: ordinary)
        guard saved else { return false }
        guard ordinary, let failure = board.voice.pendingDraftFailure else { return true }
        guard let source = recordingLeaveIntent(for: failure.take, to: destination),
              failure.book == book.id, take == nil || take == failure.take else { return false }
        board.voice.error = ""
        recordingDraftDeparture = .init(source: source, destination: destination, failure: failure,
            message: String(format: String(localized: "录音草稿仍保留在「%@」。%@", table: "Recording"),
                            book.name, failure.message))
        return false
    }

    func confirmRecordingDeparture(_ request: RecordingDraftDeparture) {
        guard !board.voice.capturing, !board.voice.preparing,
              board.voice.pendingDraftFailure == request.failure,
              request.source == recordingLeaveIntent(for: request.source.take, to: request.destination),
              saveCurrent(), board.voice.pendingDraftFailure == request.failure else { return }
        completeNotebookDeparture(to: request.destination, failure: request.failure)
    }

    func completeNotebookDeparture(to destination: Notebook?, failure: RecordingSession.CommitFailure? = nil) {
        let departingTutor = tutorUI
        perform {
            if let destination { try library.open(destination) }
            if let failure {
                library.noteRecordingDraft(take: failure.take, failure: failure.message, book: book)
                board.voice.clearCommitFailure(failure.take)
            }
            if let next = TutorPDFQuestion.DeskOwner.newVisit(succeeded: true, leavesDesk: true) {
                departingTutor.pdfDeskVisit = next
            }
            if destination == nil { showLibrary = true }
        }
    }

    private func recordingLeaveIntent(for take: String, to destination: Notebook?) -> RecordingNotebookLeaveIntent? {
        guard !take.isEmpty, activeRecordingScene,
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
        // Backup imports and creating a whiteboard can also replace the desk.
        // Only an explicitly confirmed departure may stop a live microphone.
        guard !board.voice.capturing else {
            board.issue = NotebookCreationAdmission.recordingActive.localizedDescription
            return false
        }
        return saveCurrent(beforeFinishingRecording: { !board.voice.capturing })
    }

    private func saveCurrent(beforeFinishingRecording: () -> Bool, checkDraftOnDeparture: Bool = false) -> Bool {
        guard !board.committingNotebookEdit else { return false }
        board.finishCanvasText()
        guard beforeFinishingRecording() else { return false }
        board.voice.cancelPendingStart()
        let finished = board.voice.finish()
        guard finished || (checkDraftOnDeparture && board.status != .failed &&
                           board.voice.pendingDraftFailure != nil) else { return false }
        guard checkpointNotebook() else { return false }
        board.voice.reconcileCommitFailure()
        return true
    }

    var recordingInSameNotebook: Bool {
        board.voice.capturing && !account.workspaceLocked && !showLibrary &&
            library.workspaceIsReadable && library.current.id == book.id &&
            library.current.directory == book.directory && board.editorOwnerGeneration == account.generation
    }

    func saveReturningFromSettings() -> Bool {
        guard recordingInSameNotebook else { return saveCurrent() }
        guard !board.committingNotebookEdit else { return false }
        // Returning to the same surface must not finish the active take.
        return checkpointNotebook()
    }

    private func checkpointNotebook() -> Bool {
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

    func create(_ scene: Board, _ name: String = "", category: String? = nil) throws {
        try NotebookCreationAdmission.require(current: library.current.id == book.id,
            workspaceLocked: account.workspaceLocked, capturing: board.voice.capturing, save: saveCurrent)
        try library.create(scene, title: name, category: category)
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
                resizeButton(item, enlarge:false)
                resizeButton(item, enlarge:true)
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
                if item.diagram?.solid != nil {
                    Button {
                        pending = item
                        panel = .plot
                    } label: { Label { Text("旋转立体图", tableName: "Assistant") } icon: { Image(systemName:"rotate.3d") } }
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
        if original.kind == .pdf {
            board.turnPDFCardPage(original, step: step)
            return
        }
        var item = original
        let stride = Documents.paired(item.mode) ? 2 : 1
        let next = item.page - item.page % stride + step * stride
        guard next >= 0, next < Documents.pageCount(item) else { return }
        item.page = next
        board.apply(item)
    }

    private func resizeButton(_ item: BoardBlock, enlarge: Bool) -> some View {
        let ratio: CGFloat = enlarge ? 1/0.85 : 0.85
        let label = item.resizeLabel(enlarge:enlarge)
        return Button { resize(item.id, ratio) } label: {
            icon(enlarge ? "plus.magnifyingglass" : "minus.magnifyingglass")
        }.disabled(item.resizeTarget(by: ratio, pages: board.pages) == nil)
            .accessibilityLabel(Text(verbatim:label)).help(Text(verbatim:label))
    }

    func resize(_ id: String, _ ratio: CGFloat) {
        guard let original = board.canvasBlockForAction(id),
              let item = original.resizeTarget(by: ratio, pages: board.pages) else { return }
        board.apply(item)
    }

    func rotate(_ id: String, _ radians: CGFloat?) {
        guard var item = board.canvasBlockForAction(id) else { return }
        let angle = radians.map { item.rotation + $0 } ?? 0
        item.rotation = atan2(sin(angle), cos(angle))
        board.apply(item)
    }
}

extension BoardBlock {
    func resizeTarget(by ratio: CGFloat, pages: NotePages?) -> BoardBlock? {
        guard !continuousPDF, recording?.locked != true, ratio.isFinite, ratio > 0 else { return nil }
        var target = self
        target.frame.size = CGSize(width: frame.width * ratio, height: frame.height * ratio)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        target.center(at: center)
        guard min(target.frame.width, target.frame.height) >= 24,
              max(target.frame.width, target.frame.height) <= 8192 else { return nil }
        if let pages {
            if kind == .pdf, mode == "flip", let pdfSizes {
                // CanvasDocuments applies the real leaf scaling once, on commit.
                let gap: CGFloat = pdfSizes.count > page - page % 2 + 1 ? 2 : 0
                let factor = (target.frame.width - gap) / (frame.width - gap)
                var preview = target
                preview.pdfSizes = pdfSizes.map { CGSize(width: $0.width * factor, height: $0.height * factor) }
                preview.updatePDFFrame()
                preview.center(at: center)
                if ratio > 1 && pages.fitted(preview).frame.width <= frame.width + 0.001 { return nil }
            } else {
                target = pages.fitted(target)
                if ratio > 1 && target.frame.width <= frame.width + 0.001 { return nil }
            }
        }
        if kind == .text { target.size = min(96, max(8, size * target.frame.width / frame.width)) }
        return target
    }

    func resizeLabel(enlarge: Bool) -> String {
        switch kind {
        case .image: return enlarge ? String(localized:"放大此图片",table:"Canvas") : String(localized:"缩小此图片",table:"Canvas")
        case .text: return enlarge ? String(localized:"放大此文字",table:"Canvas") : String(localized:"缩小此文字",table:"Canvas")
        case .sheet: return enlarge ? String(localized:"放大此表格",table:"Canvas") : String(localized:"缩小此表格",table:"Canvas")
        case .recording: return enlarge ? String(localized:"放大录音卡",table:"Canvas") : String(localized:"缩小录音卡",table:"Canvas")
        default: return enlarge ? String(localized:"放大此对象",table:"Canvas") : String(localized:"缩小此对象",table:"Canvas")
        }
    }
}
