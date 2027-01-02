import Combine
import SwiftUI
import PhotosUI
import PencilKit

extension WritingDesk {
    /// The sender has proved an exact live accepted single-leaf result. This
    /// only opens a new local review; its mounted confirm owns the only write.
    @MainActor
    @discardableResult
    func openTutorPDFPlacement(source: BoardBlock, leaf: Int, acceptedAnswer: String,
                               stillShowsAcceptedAnswer: @escaping @MainActor () -> Bool) -> Bool {
        guard stillShowsAcceptedAnswer(), let owner = localTutorPlacementOwner,
              TutorNativePDFPlacementPreview.canDisplayAnswer(acceptedAnswer),
              board.pdfAnnotationCanvasIsIdle, board.status == .saved,
              board.store.bookID == owner.book, !board.store.practiceLayout,
              source.kind == .pdf, source.page == leaf,
              board.blocks.first(where: { $0.id == source.id }) == source,
              board.blocks.lazy.filter({ $0.id == source.id }).count == 1
        else { return false }
        let editor = board, host = tutorPlacementUIKit
        let copy = TutorNativePDFPlacementPreview.Copy.current
        return host.open(owner: owner, in: editor, ownerNow: {
            // Read the live accepted row before inspecting the editor owner.
            stillShowsAcceptedAnswer() ? localTutorPlacementOwner : nil
        }, content: { [weak host, weak editor] ticket in
            guard let host, let editor, stillShowsAcceptedAnswer() else { return nil }
            return AnyView(TutorNativePDFPlacementPreview(
                host: host, ticket: ticket, editor: editor, source: source, leaf: leaf,
                acceptedAnswer: acceptedAnswer, stillShowsAcceptedAnswer: stillShowsAcceptedAnswer, copy: copy))
        }) != nil
    }

    // No reference command on phones or in scenes that cannot open another window.
    private var readerReference: ((BoardBlock) -> Void)? {
        guard multipleWindows, UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        return { item in openReference(item) }
    }

    func presentReader(_ item: BoardBlock) throws {
        guard !account.workspaceLocked, library.workspaceIsReadable,
              library.current.id == book.id, library.current.directory == book.directory
        else { throw ReaderMarkupCommitError.stale }
        pending = try board.beginReading(item)
        readerTicket = ReaderTicket(workspace: library.workspace, generation: account.generation, file: book.store.url)
        reading = true
    }
    private func ownsReader(_ ticket: ReaderTicket?) -> Bool {
        guard let ticket, readerTicket == ticket else { return false }
        return !account.workspaceLocked && library.workspaceIsReadable &&
            ticket.generation == account.generation && ticket.workspace == library.workspace &&
            ticket.file == book.store.url && library.current.id == book.id && library.current.directory == book.directory
    }

    private func closeUnownedReader() {
        guard readerTicket != nil, !ownsReader(readerTicket) else { return }
        readerTicket = nil
        reading = false
    }

    private func openReference(_ item: BoardBlock) {
        guard !account.workspaceLocked, library.current.id == book.id, item.kind == .pdf else { return }
        let ticket = ReferenceWindow.offer(item, book: book.id, workspace: library.workspace, generation: account.generation)
        openWindow(id: "pdf-reference", value: ticket)
    }
    @ViewBuilder private var tutorPlacementAnchor: some View {
        // A window witness is needed only for a local PDF preview. Do not add
        // a full-window UIKit child to the shelf, pencil or keyboard paths.
        // Keep an active witness mounted until the native dismissal finishes.
        if tutorPlacementUIKit.blocksDeskCommands ||
            (localTutorPlacementOwner != nil && board.blocks.contains(where: { $0.kind == .pdf })) {
            TutorPlacementUIKitAnchor(host: tutorPlacementUIKit)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var deskWithLookupOwnership: some View {
        deskWithOverlays
            // Only a real lookup visit needs root ownership observation.
            // Outside it, leave ordinary recording and canvas refresh local.
            .onChange(of: notebookLookupVisit == nil ? nil : notebookLookupOwner(allowingLookupPanel: true)) { _, owner in
                if let visit = notebookLookupVisit, visit.owner != owner {
                    cancelNotebookLookup(visit.id)
                }
            }
            .onChange(of: panel) { _, next in
                // A different sheet can replace this one. Its dismissal is
                // not authorization to consume an old lookup selection.
                if let next, next != .notebookLookup, panel == next { notebookLookupVisit = nil }
            }
    }

    private var deskWithSheets: some View {
        let cover = questionUI.cover
        return deskWithLookupOwnership
            .disabled(tutorPlacementUIKit.blocksDeskCommands)
            .accessibilityHidden(tutorPlacementUIKit.blocksDeskCommands)
            .background { tutorPlacementAnchor }
            .onChange(of: localTutorPlacementOwner) { _, _ in tutorPlacementUIKit.revoke() }
            .sheet(item: $panel, onDismiss: panelDidDismiss) { target in
                sheet(target).onAppear {
                    if target != .notebookLookup { otherDeskPanelPresented = true }
                }
            }
            .task(id: imports.pages?.selection.id) {
                guard let nonce = imports.pages?.selection.id, let deadline = imports.pages?.expiresAt else { return }
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                guard !Task.isCancelled else { return }
                expirePDFPageInsertion(nonce)
            }
            .onChange(of: account.generation) { _, generation in
                if let visit = notebookLookupVisit, visit.owner.generation != generation {
                    cancelNotebookLookup(visit.id)
                }
                abandonQuestionPlayback()
                cancelTransientWork()
                board.cancelOpeningWindow()
                board.viewIfLoaded?.setNeedsLayout()
                cancelFileBackup()
                cancelNotebookPDFExport()
                discardPendingPDFPages()
                closeUnownedReader()
            }
            .onChange(of: library.canvasID) { _, canvas in
                if let visit = notebookLookupVisit, visit.owner.canvas != canvas {
                    cancelNotebookLookup(visit.id)
                }
                abandonQuestionPlayback()
                cancelTransientWork()
                discardPendingPDFPages()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$workspace) { workspace in
                if let visit = notebookLookupVisit, workspace != visit.owner.workspace {
                    cancelNotebookLookup(visit.id)
                }
                cancelDeskFileImport(keepingWorkspace: workspace)
            }
            .onChange(of: library.workspace) { _, _ in
                cancelLessonExport()
                abandonQuestionPlayback()
                questionUI.cancelPending()
                closeUnownedReader()
            }
            .onChange(of: library.workspaceIsReadable) { _, readable in
                closeUnownedReader()
                if !readable {
                    abandonQuestionPlayback()
                    questionUI.cancelPending()
                    cancelLessonExport()
                    cancelNotebookPDFExport()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
                            .receive(on: RunLoop.main)) { _ in
                if let visit = notebookLookupVisit { cancelNotebookLookup(visit.id) }
                abandonQuestionPlayback()
                cancelLessonExport()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$current) { current in
                // Revoke even if an A→B→A sequence is coalesced into one
                // SwiftUI update. The publisher supplies the incoming book.
                if let visit = notebookLookupVisit, !visit.owner.owns(current) {
                    cancelNotebookLookup(visit.id)
                }
                if current.id != book.id || current.directory != book.directory {
                    cancelTransientWork()
                    cancelDeskFileImport()
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: showLibrary) { _, showing in
                if showing {
                    cancelLessonExport()
                    abandonQuestionPlayback()
                    cancelDeskFileImport()
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: account.workspaceLocked) { _, locked in
                board.cancelOpeningWindow()
                board.viewIfLoaded?.setNeedsLayout()
                if locked {
                    if let visit = notebookLookupVisit { cancelNotebookLookup(visit.id) }
                    cancelTransientWork()
                    liveNavigation = nil
                    recordingDraftDeparture = nil
                    abandonQuestionPlayback()
                    board.finishCanvasText()
                    cancelFileBackup()
                    cancelNotebookPDFExport()
                    OfflineMaintenance.cancel()
                    graphLaunch = nil
                    showQuestions = false
                    searchUI.selection = nil
                    searchUI.resume = nil
                    questionUI.resume = nil
                    studyReturn = nil
                    questionUI.collected = nil
                    cancelDeskFileImport()
                    imports.dismissing = false
                    openingFile = nil
                    board.voice.leave()
                    panel = nil
                    readerTicket = nil
                    reading = false
                    showSettings = false
                    sharing = nil
                    pickingPhoto = false
                    photo = nil
                }
            }
            .fullScreenCover(isPresented: $showQuestions, onDismiss: { finishQuestionDismissal(cover: cover) }) {
                QuestionBoard(library: library, account: account, seed: questionUI.seed, resume: questionUI.resume,
                              locate: { item, target, card in
                    tutorUI.visible = false
                    if target.reviewInk { stageQuestionPlayback(item, target, card: card, cover: cover) }
                    else { openResult(item, target) { studyReturn = .question(card) } }
                }, compose: { prompt in
                    let key = (account.inAccountWorkspace ? account.subject : "") + ":" + book.id.uuidString
                    TutorDraftCache.put(TutorInput(text: prompt), boardID: key)
                    showLibrary = false
                    showTutor(auto: false)
                })
            }
            // Settings and QuestionBoard own their own save/close actions.
            .fullScreenCover(isPresented: $showSettings) { webSettings }
            .preferredColorScheme(Paper.appearanceScheme(appearance))
            .fullScreenCover(isPresented: $reading, onDismiss: {
                if ownsReader(readerTicket) { board.finishReading(pending) }
                readerTicket = nil
            }) {
                let ticket = readerTicket
                if ownsReader(ticket) {
                    DocumentReader(block: $pending, book: book, drawing: PKDrawing(),
                                   reference: readerReference,
                                   commitMarkup: { page, ink in
                        guard reading, ownsReader(ticket) else { throw ReaderMarkupCommitError.stale }
                        try board.commitReaderMarkup(from: page, ink: ink)
                    },returnsToCanvasForLive:true)
                } else {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images, preferredItemEncoding: .current)
            .onChange(of: photo) { _, item in
                if let item { photo = nil; importPhoto(item) }
            }
            .onOpenURL { url in
                if NativeGoogle.handle(url) { return }
                if url.scheme == "mileswrite", url.host == "library" { access.send(.library) }
                if url.scheme == "mileswrite", url.host == "recent", recentTitles,
                   let id = UUID(uuidString: url.lastPathComponent) { access.send(.open(id)) }
                if url.isFileURL && !account.workspaceLocked {
                    if url.pathExtension.lowercased() == "pdf" {
                        receiveNotebookPDF(url)
                        return
                    }
                    if buildingPDF != nil || incomingPDF != nil || liveShelfNavigation.startupPDF != nil {
                        if ExternalEditableBackupAdmission.evaluate(url, ownsDestination: ownsDeskWork(account.generation),
                                                                    busy: true) == .notifyBusy {
                            let notice = String(localized: "这次没有打开备份。请等当前操作结束，再从「文件」重试。", table: "Backup")
                            board.issue = ExternalEditableBackupAdmission.appendingNotice(notice, to: board.issue)
                        }
                        return
                    }
                    showLibrary = false
                    if board.canHandleQueuedOpen { load(url) }
                    else { openingFile = url }
                }
            }
    }

    private var issuePresented: Binding<Bool> {
        Binding(get: { board.issue != nil }, set: { if !$0 { board.issue = nil } })
    }

    var deskWithDialogs: some View {
        deskWithSheets
            .alert(String(localized: "要结束当前录音吗？", table: "Recording"), isPresented: Binding(
                get: { liveNavigation != nil }, set: { if !$0 { liveNavigation = nil } }
            ), presenting: liveNavigation) { request in
                if case .leave(nil) = request.action {
                    Button(String(localized: "结束录音并返回书架", table: "Recording")) { finishRecordingAndNavigate(request) }
                } else {
                    Button("结束录音并打开") { finishRecordingAndNavigate(request) }
                }
                Button("继续录音", role: .cancel) {}
            } message: { _ in Text("继续录音会留在当前笔记，不会切断本次录音。") }
            .confirmationDialog("讲义要怎样放进笔记？", isPresented: Binding(
                get: { imports.choice != nil && !imports.dismissing }, set: { if !$0 && !imports.dismissing { imports.choice = nil } }
            ), titleVisibility: .visible, presenting: imports.choice) { choice in
                if choice.allowsPDFPageInsertion {
                    Button("把 \(Documents.pageCount(choice.block)) 页插入笔记") { insertHandoutPages(choice) }
                }
                Button("保留整份作一份讲义") { placeWholeHandout(choice.block) }
                Button("取消", role: .cancel) { clearPDFImportOffer(choice.block.id) }
            } message: { choice in
                if choice.allowsPDFPageInsertion {
                    Text("按页插入可逐页书写。要从阅读器分享原件，请保留整份讲义。", tableName: "Documents")
                } else if choice.pdfPageInsertion == .keepEncryptedOriginal {
                    Text("加密 PDF 仅保留整份讲义，不会拆页。", tableName: "Documents")
                } else {
                    Text("此 PDF 不能拆页，但可以保留整份讲义。")
                }
            }
            .confirmationDialog("导出离线课堂笔记？", isPresented: $confirmLessonExport, titleVisibility: .visible) {
                Button("导出 HTML 文件") { exportLesson() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("文件含画板预览、文字、全部录音和文稿。任何拿到文件的人都能在电脑浏览器中离线查看和回听。", tableName: "Documents")
            }
            .alert("重命名画板", isPresented: $rename) {
                TextField("名称", text: $title)
                Button("取消", role: .cancel) {}
                Button("保存") { perform { try library.rename(title) } }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 100)
            } message: {
                Text("画板名称最多 100 个字符")
            }
            .alert("未能完成操作", isPresented: issuePresented) {
                Button("好") { board.issue = nil }
            } message: { Text(board.issue ?? "") }
            .alert(String(localized: "录音草稿仍保留", table: "Recording"), isPresented: Binding(
                get: { recordingDraftDeparture != nil && !account.workspaceLocked }, set: { if !$0 { recordingDraftDeparture = nil } }
            ), presenting: recordingDraftDeparture) { departure in
                Button(String(localized: "留在本笔记", table: "Recording"), role: .cancel) { recordingDraftDeparture = nil }
                Button(String(localized: "仍然离开", table: "Recording"), role: .destructive) {
                    recordingDraftDeparture = nil
                    confirmRecordingDeparture(departure)
                }
            } message: { departure in
                Text(departure.message)
            }
            .overlay(alignment: .bottom) {
                if let notice = library.recordingDraftNotice, activeRecordingScene,
                   library.workspaceIsReadable, library.workspace == notice.workspace,
                   showLibrary || notice.book != book.id {
                    HStack(alignment: .top, spacing: 8) {
                        Text(verbatim: notice.message)
                            .font(.callout)
                            .accessibilityIdentifier("recording-draft-notice")
                        Button {
                            library.recordingDraftNotice = nil
                        } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("关闭")
                        .accessibilityIdentifier("dismiss-recording-notice")
                    }
                    .padding(12).frame(maxWidth: 480)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding()
                }
            }
    }
}
