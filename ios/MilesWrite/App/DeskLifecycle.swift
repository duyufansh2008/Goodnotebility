import SwiftUI
import PencilKit

extension WritingDesk {
    private var permitsPendingShelfReturn: Bool {
        phase == .active && UIApplication.shared.isProtectedDataAvailable && openingOwner() != nil && !showLibrary &&
            panel == nil && !reading && !showSettings && !showQuestions && !tutorUI.visible &&
            !pickingPhoto && !rename && !busy && !filesOpen && sharing == nil && graphLaunch == nil && sheetInPlace == nil &&
            imports.selection == nil && imports.job == nil && !imports.dismissing &&
            staged == nil && imports.choice == nil && imports.pages == nil && backupUI.ticket == nil && backupUI.job == nil &&
            destination == nil && access.request == nil && !board.committingNotebookEdit &&
            !board.inkBusy && !board.typingOnCanvas && !board.voice.locked && !board.voice.capturing
    }

    private func returnFromPendingOpen() {
        // First remove the old editor's authority. Even if UIKit lays it out
        // before SwiftUI replaces it, neither a retry nor a late read can win.
        guard openingSession.retire(openingToken, openingReadOnly: board.openingReadOnly,
                                    ready: board.ready, permitted: permitsPendingShelfReturn)
        else { return }
        board.cancelOpeningWindow()
        showLibrary = true
    }

    @ViewBuilder private var mountedContent: some View {
        if mountedDesk || wantsDesk { desk.disabled(board.openingReadOnly) }
        else { Color.clear.ignoresSafeArea().statusBarHidden(true) }
    }

    var deskWithOverlays: some View {
        systemActions(mountedContent, busy: editorBusy)
            .onChange(of: wantsDesk, initial: true) { _, wantsDesk in
                if wantsDesk { mountedDesk = true }
            }
            .onChange(of: editorBusy, initial: true) { _, editing in
                if library.current.id == book.id { account.editingSuspended = editing }
            }
            // Keep the mounted canvas and its SwiftUI controls in one accessibility
            // group. The shelf, recovery UI and reader are presented outside it.
            .accessibilityElement(children: reading ? .ignore : .contain)
            .accessibilityHidden(showLibrary || account.workspaceLocked || reading)
            .allowsHitTesting(!showLibrary && !reading)
            .overlay(alignment: .topLeading) {
                if openingSession.canRetire(openingToken, openingReadOnly: board.openingReadOnly,
                                            ready: board.ready, permitted: permitsPendingShelfReturn) {
                    Button(action: returnFromPendingOpen) {
                        Label("返回书架", systemImage: "chevron.left")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("cancel-opening-return-to-shelf")
                    .padding(.leading, 16)
                    .padding(.top, 8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let origin = searchUI.origin, !editorBusy, !showLibrary {
                    HStack {
                        Button("返回原处", systemImage: "arrow.uturn.backward") {
                            if let page = origin.page, var item = board.blocks.first(where: { $0.id == origin.block }),
                               item.supportsMarkup, item.page != page, page < Documents.pageCount(item) {
                                item.page = page
                                board.apply(item, centerNew: false)
                            }
                            board.setZoom(origin.zoom)
                            board.go(to: origin.point, animated: false)
                            searchUI.origin = nil
                        }
                        Button("关闭", systemImage: "xmark") { searchUI.origin = nil }.labelStyle(.iconOnly)
                    }.buttonStyle(.bordered).padding(6).background(.regularMaterial, in: Capsule())
                        .padding(.leading, 16).padding(.bottom, 96)
                }
            }
            .overlay { if showLibrary { webHome } }
            .overlay { liveControls }
            .onChange(of: showLibrary, initial: true) { _, showing in
                board.setPDFCoveredByShelf(showing)
            }
            #if DEBUG && targetEnvironment(simulator)
            .modifier(OpeningFixtureOverlay(book: book, opening: board.openingReadOnly,
                                            shelf: showLibrary, returned: openingFixtureReturned))
            #endif
            #if DEBUG
            .background {
                if NotebookChunkLab.shadowEnabled {
                    NotebookShadowCheckpoint(book: book, scope: library.workspace, generation: account.generation,
                                             savedRevision: board.savedContentRevision,
                                             eligible: showLibrary && !editorBusy && !lowPower &&
                                                library.current.id == book.id && !library.books.isEmpty)
                }
            }
            #endif
            .overlay {
                if account.workspaceLocked {
                    WorkspaceRecovery(account: account, library: library)
                }
            }
            .overlay(alignment: .bottom) {
                if !account.workspaceLocked && library.books.isEmpty {
                    LocalRecoveryButton(account: account, library: library).padding()
                }
            }
    }
    func refreshSavedNotebookIndex() async {
        guard indexRevision > 0, !account.workspaceLocked, book.id == library.current.id else { return }
        let workspace = library.workspace
        let accountGeneration = account.generation
        let index = BoardSearchIndex.shared
        let ticket = await index.workspaceEpoch
        do { try await Task.sleep(for: .seconds(InkOptions.interval)) } catch { return }
        guard !account.workspaceLocked, workspace == library.workspace else { return }
        guard ownsDeskWork(accountGeneration), book.id == library.current.id else { return }
        if phase == .active && spotlightTitles && !account.workspaceLocked {
            NotificationCenter.default.post(name: .studyContentChanged, object: book.id)
        }
        guard phase == .active, localOCR || imageOCR, !lowPower, !account.workspaceLocked else { return }
        let scope = library.workspace
        let intake: (scope: String, since: Date)? = QuestionIntake.enabled(scope)
            ? (scope: scope, since: board.recognizesQuestionsSince) : nil
        await index.warm(book, intake: intake, changes: board.durableChanges, workspaceTicket: ticket)
    }

    func finishOpen() {
        guard board.canHandleQueuedOpen, library.current.id == book.id, library.current.directory == book.directory else { return }
        if let destination {
            if let review = destination.questionPlayback {
                if !board.ready || questionPlaybackScope != review.scope {
                    self.destination = nil
                } else if acceptsQuestionPlayback {
                    self.destination = nil
                    guard review.stillAddresses(destination.value, notebook: book, board: board) else {
                        board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
                        return
                    }
                    navigate(destination.value, questionPlayback: review.scope)
                }
                // A healthy editor may have become ready before all sheet
                // state has settled. Keep this exact scoped ticket until visible.
            } else {
                self.destination = nil
                if board.ready, destination.notebook.id == book.id, destination.notebook.directory == book.directory {
                    navigate(destination.value)
                }
            }
        }
        if let openingFile {
            self.openingFile = nil
            load(openingFile)
        }
    }

    // Revalidate after suspension. The admission closure also checks the
    // opening token, workspace, directory, canvas and active notebook.
    func ownsDeskWork(_ generation: UInt64) -> Bool {
        !Task.isCancelled && openingOwner() == generation
    }

    func cancelTransientWork() {
        tutorUI.namingTask?.cancel()
        cancelLessonExport()
        questionUI.cancelPending()
        imports.cancelTransient()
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
}
