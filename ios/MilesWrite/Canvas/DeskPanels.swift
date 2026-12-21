import SwiftUI
import UniformTypeIdentifiers
import PencilKit

extension WritingDesk {
    @ViewBuilder
    func sheet(_ target: DeskPanel) -> some View {
        switch target {
        case .journal: WebJournal(account: account, notebooks: library.books.filter { !$0.archived })
        case .tidy:
            if let ink = board.inkSelection {
                TidySelection(layout: board.layoutForSelection(ink)) { result in
                    board.arrangeSelection(ink, result: result)
                }
            }
        case .plot:
            if let plot = pending.diagram?.plot {
                TutorPlotEditor(plot: plot) { updated in
                    guard !account.workspaceLocked, library.current.id == book.id,
                          board.ready, board.blocks.contains(pending) else { throw TutorError("资料已改变，请重新提问") }
                    var replacement = pending
                    replacement.diagram = updated.diagram
                    replacement.data = updated.data
                    replacement.thumbnail = nil
                    guard replacement.valid else { throw TutorError() }
                    board.apply(replacement, centerNew: false)
                }
            }
        case .equation:
            if let ink = board.inkSelection {
                EquationSheet(ink: ink, book: book, explain: {
                    if let focus = TutorFocus(ink) { showTutor(auto: false, focus: focus) }
                }, insert: { source in
                    let box = ink.bounds
                    let frame = CGRect(x: box.minX, y: box.maxY + 16, width: max(330, min(box.width, 680)), height: 138)
                    board.apply(BoardBlock(kind: .text, title: String(source.prefix(36)), frame: frame,
                                           text: "$$" + source + "$$", size: 24), centerNew: false)
                }, graph: { source in
                    graphLaunch = GraphLaunch(formula:source)
                })
            }
        case .recognition:
            if let selected = board.inkSelection {
                let box = selected.bounds
                InkRecognition(book: book, drawing: selected, rect: box, title: { suggestedTitle = $0 }) { text in
                    let rect = CGRect(x: box.minX, y: box.maxY + 14,
                                      width: max(220, min(760, box.width)), height: max(60, box.height))
                    board.apply(BoardBlock(kind: .text, title: String(text.prefix(32)), frame: rect,
                                           text: text, color: board.tools.textColor ?? "#282828",
                                           size: board.tools.textSize ?? 20), centerNew: false)
                }
            }
        case .search, .searchCurrentBook:
            BoardSearch(books: library.books, current: book, document: board.activeBlock, navigate: { book, destination, resume in
                searchSelection = (book, destination, resume)
            }, ask: { showLibrary = false; showTutor(auto: false) }, initialQuery: shortcutQuery, resume: searchResume,
               initialArea: target == .searchCurrentBook ? .current : .all)
                .safeAreaInset(edge: .top, spacing: 0) { LiveSearchRecordingStatus(voice: board.voice) }
        case .editor:
            NavigationStack {
                BlockEditor(block: $pending)
                    .safeAreaInset(edge: .bottom) {
                        if pending.kind == .text && pending.text.utf16.count > 16_000 {
                            Text("文字超过 16000 字符").font(.footnote).foregroundStyle(.red).padding()
                        }
                    }
                    .navigationTitle(pending.kind == .text ? "文字" : "表格")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { panel = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                if pending.kind == .text && pending.title.tutorTrim.isEmpty { pending.title = String(pending.text.prefix(32)) }
                                board.apply(pending)
                                panel = nil
                            }.disabled(!pending.valid || (pending.kind == .text && (pending.text.isEmpty || pending.text.utf16.count > 16_000)))
                        }
                    }
            }
        case .pages: NotePageList(board: board)
        case .importFile:
            if let selection = fileImportSelection {
                BoardFilePicker { url in
                    guard panel == .importFile, var pending = fileImportSelection,
                          pending.receive(url, id: selection.id) else { return }
                    fileImportSelection = pending
                    panel = nil
                }.ignoresSafeArea()
            }
        case .backupFolder, .restoreBackup:
            let restore = target == .restoreBackup
            let pickerID = backupPickerID
            BoardFilePicker(types: restore ? [UTType(exportedAs: "bar.miles.write.board")] : [.folder], asCopy: false) { url in
                completeFileBackup(url, restore: restore, pickerID: pickerID)
            }.ignoresSafeArea()
        case .driveV2Backup:
            if let ticket = backupTicket {
                DriveV2BackupPanel(makeBackup: { try await createDriveV2Backup(ticket) },
                                   list: { try await driveV2Entries(ticket, after: $0) },
                                   restore: { try await restoreDriveV2Backup($0, ticket: ticket) },
                                   cancel: cancelFileBackup)
            }
        case .previewBackup:
            if !account.workspaceLocked, library.current.id == book.id {
                BackupPreviewPanel { panel = nil }
                    .onChange(of: account.generation) { _, _ in panel = nil }
            }
        case .restoreLegacyBackup:
            let pickerID = backupPickerID
            BoardFilePicker(types: [UTType(filenameExtension: "mileswrite") ?? .data], asCopy: true) { url in
                completeLegacyFileRestore(url, pickerID: pickerID)
            }.ignoresSafeArea()
        case .excerpt:
            StudyPage(source: pending) { text in
                guard !account.workspaceLocked, board.ready, book.id == library.current.id,
                      board.blocks.contains(pending) else { return }
                let rect = CGRect(x: pending.frame.maxX + 24, y: pending.frame.minY,
                                  width: 380, height: min(1200, max(110, 65 + 28 * CGFloat(text.count / 16))))
                let excerpt = BoardBlock(kind: .text, title: String(text.prefix(32)), frame: rect,
                                         text: text, color: board.tools.textColor ?? "#282828", size: board.tools.textSize ?? 20)
                board.apply(excerpt, centerNew: false)
                board.go(to: excerpt.focusCenter)
            }
        case .paperMarkup:
            if #available(iOS 26, *) {
                PictureMarkup(source: pending) { output in
                    guard !account.workspaceLocked, book.id == library.current.id, board.ready,
                          board.blocks.contains(pending) else { throw DocumentError.invalid }
                    board.apply(output, centerNew: false)
                    board.go(to: output.focusCenter)
                }
            }
        case .scanner:
            let generation = account.generation
            ScanCamera { result in
                guard importStillCurrent(generation) else { return }
                importPickerDismissing = true
                panel = nil
                if let result { perform { placePDF(try result.get()) } }
            }.ignoresSafeArea()
        case .share:
            if let session = sharing {
                TutorShareSheet(url: session.url, onEnd: { reason in
                    finishDeskShare(session, nativeCompleted: reason == .activityCompleted)
                })
                .id(session.id)
            }
        }
    }

    func panelDidDismiss() {
        importPickerDismissing = false
        if panel == nil { finishDeskFileImport() }
        shortcutQuery = ""
        searchResume = nil
        if let suggestedTitle {
            self.suggestedTitle = nil
            if !account.workspaceLocked && library.current.id == book.id {
                title = suggestedTitle
                rename = true
            }
        }
        // Opening a recording or document can present another sheet immediately.
        guard let selection = searchSelection else { return }
        searchSelection = nil
        guard !account.workspaceLocked else { return }
        let previous = board.blocks.first { $0.id == selection.destination.block }
        let origin = board.ready && book.id == selection.book.id ?
            (board.boardCenter, board.canvas.zoomScale, previous?.id, previous?.page) : nil
        openResult(selection.book, selection.destination) {
            if let origin { searchOrigin = origin }
            studyReturn = .search(selection.resume)
        }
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
                               take: take, validTarget: validTarget, open: open)
    }

    func finishRecordingAndNavigate(_ request: LiveRecordingNavigation) {
        guard currentLiveSource, request.matches(book: book.id, workspace: library.workspace,
              generation: account.generation, take: board.voice.activeTakeForControls),
              board.status != .failed else { return }
        guard request.validTarget() else {
            board.issue = String(localized: "目标已变化，未结束录音。请重新查找。")
            return
        }
        board.voice.perform(.finish, for: request.take)
        guard !board.voice.capturing, board.voice.error.isEmpty else { return }
        request.open()
    }

    @discardableResult
    func openResult(_ book: Notebook, _ target: Destination, questionPlayback origin: QuestionPlaybackDestination? = nil,
                    didOpen: (@MainActor () -> Void)? = nil) -> Bool {
        if target.reviewInk {
            guard let origin, questionPlaybackScope == origin.scope else { return false }
            guard origin.stillAddresses(target, notebook: book, board: board) else {
                board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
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
                let route = LiveRecordingSearchRoute.resolve(target, block: block, focused: board.isFocused)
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
            if target.reviewInk || (entry.id != self.book.id && (target.block != nil || target.page != nil ||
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
                return LiveRecordingSearchRoute.targetStillExists(target, block: live)
            }
            guard validTarget() else {
                board.issue = String(localized: "目标已变化，未结束录音。请重新查找。")
                return false
            }
            requestRecordingNavigation(validTarget: validTarget) { openResult(book, target, didOpen: didOpen) }
            return false
        }
        if origin != nil, board.voice.locked {
            board.issue = String(localized: "请先完成当前录音或转写，再打开另一段录音。")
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
                    board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
                    return false
                }
                let scope = QuestionPlaybackScope(book: entry.id, directory: entry.directory, workspace: origin.scope.workspace,
                                                  generation: origin.scope.generation, canvas: library.canvasID, editor: origin.scope.editor)
                let admission = QuestionPlaybackDestination(scope: scope, target: origin.target, files: files,
                                                            liveSource: origin.liveSource)
                guard admission.stillAddresses(target, notebook: entry, board: board) else {
                    board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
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

struct TraceDetails: View {
    let board: CanvasController
    var body: some View {
        let trace = board.trace.last
        List {
            if let last = trace.samples.last {
                Section("最近一笔") {
                    LabeledContent("采样点", value: String(trace.samples.count))
                    LabeledContent("修正次数", value: String(board.trace.updateCount))
                    LabeledContent("压力", value: Double(last.force).formatted(.percent))
                    LabeledContent("倾角", value: degrees(last.altitude))
                    LabeledContent("方位角", value: degrees(last.azimuth))
                    LabeledContent("侧旋", value: degrees(last.roll))
                    CanvasPlot(samples: trace.samples).frame(height: 140)
                }
            } else { Text("在画板书写一笔后再查看。") }
            Text("折线表示实际采样的压力变化。预测点只用于实时预览。").font(.footnote)
        }.navigationTitle("采样与笔迹追踪")
    }
    private func degrees(_ angle: CGFloat) -> String { String(Int(angle * 180 / .pi)) + "°" }
}

private struct CanvasPlot: View {
    let samples: [InkSample]
    var body: some View {
        SwiftUI.Canvas { context, size in
            var path = Path()
            let step = max(1, samples.count / 1200)
            for i in stride(from: 0, to: samples.count, by: step) {
                let x = CGFloat(i) / CGFloat(max(1, samples.count - 1)) * size.width
                let point = CGPoint(x: x, y: size.height * (1 - samples[i].force))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 2)
        }
    }
}

struct LiveRecordingNavigation {
    let source: NotebookBackupTicket
    let take: String
    var validTarget: @MainActor () -> Bool = { true }
    let open: @MainActor () -> Void
    func matches(book: UUID, workspace: String, generation: UInt64, take current: String?) -> Bool {
        source == NotebookBackupTicket(book: book, workspace: workspace, generation: generation) && current == take
    }
}

enum LiveRecordingSearchRoute: Equatable {
    case point(CGPoint, CGRect?)
    case needsFullNavigation
    case missing

    static func targetStillExists(_ target: Destination, block: BoardBlock?) -> Bool {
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

    static func resolve(_ target: Destination, block: BoardBlock?, focused: Bool) -> Self {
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

private struct LiveSearchRecordingStatus: View {
    @ObservedObject var voice: RecordingSession
    var body: some View {
        if voice.capturing {
            Group {
                if voice.paused { Label("已暂停", systemImage: "pause.circle") }
                else { Label("正在录音", systemImage: "record.circle") }
            }
            .font(.footnote).padding(4).accessibilityIdentifier("search-recording-status")
        }
    }
}
