import Combine
import SwiftUI
import PhotosUI
import PencilKit

// SwiftUI leaves the presenting controller in the window. Keep the live
// PencilKit view mounted for layout and undo, but hide it only once the
// reader has covered it, and restore it before the dismissal animation.
private struct ReaderCanvasCover: UIViewControllerRepresentable {
    let canvas: CanvasController

    final class Observer: UIViewController {
        weak var coveredView: UIView?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            coveredView?.isHidden = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // Opening the markup editor still leaves the reader in charge.
            if isBeingDismissed || parent?.isBeingDismissed == true { coveredView?.isHidden = false }
        }
    }

    func makeUIViewController(context: Context) -> Observer {
        let observer = Observer()
        observer.coveredView = canvas.viewIfLoaded
        observer.view.backgroundColor = .clear
        observer.view.isUserInteractionEnabled = false
        return observer
    }

    func updateUIViewController(_ observer: Observer, context: Context) {}

    static func dismantleUIViewController(_ observer: Observer, coordinator: ()) {
        observer.coveredView?.isHidden = false
    }
}

extension WritingDesk {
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
    private var deskWithSheets: some View {
        let cover = questionUI.cover
        return deskWithOverlays
            // The keyboard belongs to the page sheet. Keep the covered desk at its full height.
            .ignoresSafeArea(.keyboard, edges: panel == .pages ? .bottom : [])
            .sheet(item: $panel, onDismiss: panelDidDismiss) { sheet($0) }
            .task(id: imports.pages?.selection.id) {
                guard let nonce = imports.pages?.selection.id, let deadline = imports.pages?.expiresAt else { return }
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                guard !Task.isCancelled else { return }
                expirePDFPageInsertion(nonce)
            }
            .onChange(of: account.generation) { _, _ in
                abandonQuestionPlayback()
                cancelTransientWork()
                board.cancelOpeningWindow()
                board.viewIfLoaded?.setNeedsLayout()
                cancelFileBackup()
                cancelNotebookPDFExport()
                discardPendingPDFPages()
                closeUnownedReader()
            }
            .onChange(of: library.canvasID) { _, _ in
                abandonQuestionPlayback()
                cancelTransientWork()
                discardPendingPDFPages()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$workspace) { workspace in cancelDeskFileImport(keepingWorkspace: workspace) }
            .onChange(of: library.workspace) { _, _ in
                abandonQuestionPlayback()
                questionUI.cancelPending()
                closeUnownedReader()
            }
            .onChange(of: library.workspaceIsReadable) { _, readable in
                closeUnownedReader()
                if !readable {
                    abandonQuestionPlayback()
                    questionUI.cancelPending()
                    cancelNotebookPDFExport()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
                            .receive(on: RunLoop.main)) { _ in
                abandonQuestionPlayback()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$current) { current in
                if current.id != book.id || current.directory != book.directory {
                    cancelTransientWork()
                    cancelDeskFileImport()
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: showLibrary) { _, showing in
                if showing {
                    abandonQuestionPlayback()
                    cancelDeskFileImport()
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: account.workspaceLocked) { _, locked in
                board.cancelOpeningWindow()
                board.viewIfLoaded?.setNeedsLayout()
                if locked {
                    cancelTransientWork()
                    liveNavigation = nil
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
                    })
                    .background { ReaderCanvasCover(canvas: board) }
                    #if DEBUG && targetEnvironment(simulator)
                    .modifier(ReaderWindowFixture(id: book.id))
                    #endif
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
            .confirmationDialog("结束当前录音再打开？", isPresented: Binding(
                get: { liveNavigation != nil }, set: { if !$0 { liveNavigation = nil } }
            ), titleVisibility: .visible, presenting: liveNavigation) { request in
                Button("结束录音并打开") { finishRecordingAndNavigate(request) }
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
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct ReaderWindowFixture: ViewModifier {
    let id: UUID
    func body(content: Content) -> some View {
        let launch = ProcessInfo.processInfo.environment
        if launch["MW_UI_SPREAD_B"] == id.uuidString,
           let profile = launch["MW_UI_SPREAD_WINDOW"], ["small", "large-type"].contains(profile) {
            content.environment(\.horizontalSizeClass, .compact)
                .dynamicTypeSize(profile == "small" ? .large : .accessibility2)
                .frame(width: profile == "small" ? 320 : 375, height: 568)
                .clipped()
        } else {
            content
        }
    }
}
#endif
