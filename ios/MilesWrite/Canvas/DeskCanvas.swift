import PencilKit
import SwiftUI

struct DeskCanvas: UIViewControllerRepresentable {
    let controller: CanvasController
    @AppStorage("pencilTap") private var tapChoice = PencilChoice.system
    @AppStorage("pencilSqueeze") private var squeezeChoice = PencilChoice.system
    let fingerDrawing: Bool
    let hover, lowPower, meter, shapes, gesture, summon: Bool
    var coveredByOverlay = false
    func makeUIViewController(context: Context) -> CanvasController { controller }
    static func dismantleUIViewController(_ controller: CanvasController, coordinator: ()) {
        controller.cancelOpeningWindow()
    }
    func updateUIViewController(_ c: CanvasController, context: Context) {
        // A representable can acquire its root view after an earlier update.
        // Recheck the native flags as well as visibility; do not force-load a
        // desk just to hide it.
        if c.canvas.isHidden != coveredByOverlay || c.canvas.isAccessibilityElement == coveredByOverlay ||
            c.canvas.accessibilityElementsHidden != coveredByOverlay ||
            c.viewIfLoaded.map({ $0.accessibilityElementsHidden != coveredByOverlay }) == true {
            c.setReaderCover(coveredByOverlay)
        }
        c.tapChoice = tapChoice
        c.squeezeChoice = squeezeChoice
        c.setFingerDrawing(fingerDrawing)
        c.cursor.hoverEnabled = hover && !lowPower
        c.lowPower = lowPower
        c.meter.enabled = meter
        c.shapeAssist = shapes
        c.askGesture = summon
        c.allowGestureScreenshot = summon && gesture
    }
}

extension CanvasController {
    func setReaderCover(_ covered: Bool) {
        // SwiftUI owns the controller's root view. The mounted native scroll
        // view exposes a separate PencilKit accessibility/input hierarchy even
        // while the SwiftUI shelf or recovery overlay covers the desk.
        // Reuse the reader's cover boundary without unloading the controller,
        // changing the ready/editable state, or resetting the current paper.
        viewIfLoaded?.accessibilityElementsHidden = covered
        canvas.isAccessibilityElement = !covered
        canvas.accessibilityElementsHidden = covered
        canvas.isHidden = covered
    }
}

extension WritingDesk {
    var desk: some View {
        DeskCanvas(controller: board, fingerDrawing: fingerDrawing,
                   hover: hover, lowPower: lowPower, meter: meter, shapes: shapes, gesture: gesture, summon: summon,
                   coveredByOverlay: reading || showLibrary || account.workspaceLocked)
        .ignoresSafeArea()
        .allowsHitTesting(graphLaunch == nil)
        .overlay {
            if let launch = graphLaunch {
                GraphStudio(launch:launch,board:board,account:account) { item in
                    guard !account.workspaceLocked, library.current.id == book.id else { graphLaunch = nil; return }
                    if let item {
                        let tool = board.instrument
                        board.apply(item,centerNew:false)
                        board.instrument = tool == .lasso ? .pen : tool
                    }
                    graphLaunch = nil
                }.id(launch.id)
            } else { deskControls }
        }
        .background { RecordingPanel(voice: board.voice, account: account) }
        .overlay { expandedLiveMemo }
        .onChange(of: board.expandedMemoID) { _, id in
            if id != nil { live?.memoOpen = false }
        }
        .onChange(of: live?.memoOpen) { _, open in
            if open == true { board.expandedMemoID = nil }
        }
        .onChange(of: board.currentPage) { _,_ in board.expandedMemoID = nil }
        .onChange(of: library.canvasID) { _,_ in board.expandedMemoID = nil }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { board.expandedMemoID = nil } }
        .onChange(of: account.generation) { _,_ in board.expandedMemoID = nil }
        .onChange(of: showLibrary) { _, showing in
            if showing {
                board.expandedMemoID = nil
                board.tutorWriting.close()
                board.voice.leave()
                if !account.workspaceLocked, let failure = board.voice.pendingDraftFailure {
                    library.noteRecordingDraft(take: failure.take, failure: failure.message, book: book)
                    board.voice.error = ""
                }
            }
            else {
                if library.recordingDraftNotice?.book == book.id { library.recordingDraftNotice = nil }
                board.voice.recover()
            }
        }
        .onAppear { if !showLibrary && !account.workspaceLocked { board.voice.recover() } }
        .onDisappear {
            board.tutorWriting.close()
            liveNavigation = nil
            recordingDraftDeparture = nil
            board.finishCanvasText()
            let covered = showSettings || showQuestions || reading || panel != nil || notebookLookupVisit != nil
            if !covered || !recordingInSameNotebook { board.voice.leave() }
            if !account.workspaceLocked, showLibrary || library.current.id != book.id,
               let failure = board.voice.pendingDraftFailure {
                library.noteRecordingDraft(take: failure.take, failure: failure.message, book: book)
            }
            cancelFileBackup()
            cancelNotebookPDFExport()
            // A compact system file sheet can cover the editor; accepting its result is not leaving the note.
            if panel != .importFile && imports.selection == nil { cancelDeskFileImport() }
        }
        .onChange(of: board.blocks.map(\.id)) { _, ids in
            if let id = board.voice.itemID, !ids.contains(id) { board.voice.close() }
        }
        .overlay(alignment: .top) {
            if focusMode && !board.isFocused && !editorBusy && !showLibrary && !board.palette {
                GeometryReader { frame in
                    FocusOffer(board: board)
                        .frame(maxWidth: .infinity)
                        .padding(.top, (frame.size.width < 820 ? 60 : 0) + (toolbarEdge == .top ? 66 : 0))
                }
            }
        }
        .onChange(of: focusMode) { _, enabled in
            if !enabled { board.exitFocus() }
        }
        .background { if exportUI.progress == nil && !showLibrary && panel == nil && notebookLookupVisit == nil && !reading && !showSettings &&
            graphLaunch == nil && !board.typingOnCanvas && sheetInPlace == nil && !tutorUI.visible && !account.workspaceLocked {
            deskShortcuts
        } }
        .background { if exportUI.progress == nil && notebookLookupVisit == nil && permitsCollapsedTutorToolKeys { collapsedToolShortcuts } }
        .statusBarHidden(true)
        // The asynchronous export keeps the same desk ownership as the old
        // synchronous action. Only its progress and cancellation remain active.
        .disabled(exportUI.progress != nil)
        .allowsHitTesting(exportUI.progress == nil)
        .accessibilityHidden(exportUI.progress != nil)
        .overlay {
            if let export = exportUI.progress {
                DeskExportProgressView(export: export, cancel: cancelNotebookPDFExport)
            } else if busy && imports.pages == nil {
                ProgressView("正在处理…").padding(20).deskMaterial()
            }
        }
        .tint(accent)
    }
}
