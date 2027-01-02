import SwiftUI
import PhotosUI
import PencilKit

struct WritingDesk: View {
    @Environment(ShelfNavigation.self) var liveShelfNavigation
    @EnvironmentObject var iCloudBackup: ICloudAutoBackup
    @Environment(\.scenePhase) var phase
    @ObservedObject var access = StudyAccess.shared
    @AppStorage("studyHandoff") var useHandoff = false
    @Environment(LiveSession.self) var live: LiveSession?
    @State var tutorUI = DeskTutorState()
    @StateObject var tutorPlacementUIKit = TutorPlacementUIKitHost()
    @EnvironmentObject var savedScans: SavedQuestionScans
    @State var questionUI = DeskQuestionState()
    @State var imports = DeskImportState()
    @State var backupUI = DeskBackupState()
    @State var exportUI = DeskExportState()
    @State var searchUI = DeskSearchState()
    @AppStorage("studySpotlight") var spotlightTitles = false
    @AppStorage("studyRecent") var recentTitles = false
    @State var suggestedTitle: String?

    @State var showingIntro = false
    @AppStorage("writeAppearance") var appearance = "system"
    @Binding var showLibrary: Bool
    @Binding var studyReturn: StudyReturn?

    @State var showQuestions = false
    @State var liveNavigation: LiveRecordingNavigation?
    @State var recordingDraftDeparture: RecordingDraftDeparture?
    var activeRecordingScene: Bool { phase == .active && !account.workspaceLocked && UIApplication.shared.isProtectedDataAvailable }

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Namespace var lens
    @AppStorage("toolbarEdge") var toolbarEdge: ToolbarEdge = .right
    @GestureState var toolbarDrag: DragGesture.Value?
    @State var showSettings = false
    @State var accountSettings = false

    @State var filesOpen = false
    @AppStorage("fingerDrawing") var fingerDrawing = false
    @AppStorage("desk.quickPen") var quickPen = ""
    @AppStorage("desk.fingerOfferDismissed") var fingerOfferDismissed = false
    @AppStorage("shapeAssist") var shapes = true
    @AppStorage("lowPower") var lowPower = false
    @AppStorage("hover") var hover = true
    @AppStorage("localOCR") var localOCR = false
    @AppStorage("imageOCR") var imageOCR = false
    @State var indexRevision = 0
    @AppStorage("meter") var meter = false
    @AppStorage("holdToSendScreenshot") var gesture = false
    @AppStorage("summonAssistant") var summon = true
    @AppStorage("autoName") var autoName = true
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let book: Notebook
    @Binding var destination: NotebookDestination?
    @State var mountedDesk = false
    @Binding var openingSession: NotebookOpeningSession
    let openingToken: UUID
    let openingCanvasID: String
    let openingOwner: @MainActor () -> UInt64?

    #if DEBUG && targetEnvironment(simulator)
    @State var openingFixtureReturned = false
    #endif
    @State var openingFile: URL?
    @State var incomingPDF: IncomingNotebookPDF?
    @State var pdfOfferID: UUID?
    @State var buildingPDF: IncomingNotebookPDF?
    @StateObject var board: CanvasController

    @State var panel: DeskPanel?
    @State var notebookLookupVisit: NotebookLookupVisit?
    @State var otherDeskPanelPresented = false

    @State var pending = BoardBlock(kind: .text)
    @State var confirmLessonExport = false
    @State var sharing: DeskShareSession?

    @State var reading = false
    struct ReaderTicket: Equatable {
        let id = UUID()
        let workspace: String
        let generation: UInt64
        let file: URL
    }
    @State var readerTicket: ReaderTicket?
    @Environment(\.openWindow) var openWindow
    @Environment(\.supportsMultipleWindows) var multipleWindows
    @State var pickingPhoto = false
    @State var photo: PhotosPickerItem?
    @AppStorage("focusMode") var focusMode = false
    @State var busy = false
    @State var rename = false
    @State var title = ""
    @State var staged: BoardBlock?

    @AppStorage("wideTutorPanel") var tutorWide = false
    @State var sheetInPlace: BoardBlock?
    @State var graphLaunch: GraphLaunch?
    let accent = Color(red: 0.12, green: 0.32, blue: 0.79)

    init(library: Library, account: CloudAccount, book: Notebook, destination: Binding<NotebookDestination?>, showLibrary: Binding<Bool>,
         studyReturn: Binding<StudyReturn?>, openingSession: Binding<NotebookOpeningSession>) {
        self.library = library
        self.account = account
        self.book = book
        self._destination = destination
        self._showLibrary = showLibrary
        self._studyReturn = studyReturn
        self._openingSession = openingSession
        let identity = library.canvasID, workspace = library.workspace, token = openingSession.wrappedValue.id
        self.openingToken = token
        self.openingCanvasID = identity
        let owner: @MainActor () -> UInt64? = { [weak library, weak account] in
            guard openingSession.wrappedValue.owns(token),
                  let library, let account, !account.workspaceLocked, library.workspaceIsReadable,
                  library.workspace == workspace, library.canvasID == identity,
                  library.current.id == book.id, library.current.directory == book.directory else { return nil }
            return account.generation
        }
        self.openingOwner = owner
        _board = StateObject(wrappedValue: CanvasController(
            store: book.store,
            offerSavedWindow: NotebookWindowWorkset.editorPublisher(for: book, library: library, account: account),
            openingOwnerGeneration: owner))
    }
    var editorBusy: Bool {
        tutorPlacementUIKit.blocksDeskCommands || showQuestions || panel != nil || notebookLookupVisit != nil ||
        imports.selection != nil || reading || showSettings || tutorUI.visible || pickingPhoto || rename || busy ||
        graphLaunch != nil || staged != nil || imports.choice != nil || imports.pages != nil ||
        sheetInPlace != nil || board.typingOnCanvas || sharing != nil || filesOpen ||
        account.workspaceLocked || phase != .active || board.openingReadOnly
    }
    // A future local preview must still belong to this real mounted editor.
    // The visible, expanded Tutor already suppresses both desk shortcut sets.
    var localTutorPlacementOwner: TutorPlacementUIKitHost.Owner? {
        guard phase == .active, UIApplication.shared.isProtectedDataAvailable, let generation = openingOwner(),
              tutorUI.visible, !tutorUI.collapsed, !showLibrary, !showQuestions, panel == nil,
              imports.selection == nil, imports.choice == nil, imports.pages == nil,
              !reading, !showSettings, !pickingPhoto, !rename, !busy, sharing == nil,
              !filesOpen, graphLaunch == nil, sheetInPlace == nil, staged == nil,
              destination == nil, access.request == nil, !board.voice.locked,
              !board.voice.settings, !board.voice.expanded, board.voice.error.isEmpty,
              exportUI.progress == nil, board.issue == nil, library.problem == nil
        else { return nil }
        return .init(visit: openingToken, generation: generation, workspace: library.workspace,
                     book: book.id, directory: book.directory, canvas: openingCanvasID,
                     editor: ObjectIdentifier(board))
    }

    // Launch and browse the shelf without asking UIKit to load the current
    // notebook. Once used, retain the desk to preserve scroll/undo/search state.
    var wantsDesk: Bool { !account.workspaceLocked && (!showLibrary || showSettings) }
    var canLeaveDesk: Bool { board.canLeaveWithoutLoading || board.canLeaveAfterLoad }

    var inlineSheetOwnerGeneration: UInt64? {
        guard phase == .active, UIApplication.shared.isProtectedDataAvailable, !showLibrary,
              !showSettings, !showQuestions, !reading, graphLaunch == nil,
              library.workspace == account.intendedWorkspaceKey, board.ready, !board.openingReadOnly
        else { return nil }
        return openingOwner()
    }
    var body: some View {
        deskWithPDFDelivery
            .onChange(of: phase) { _, next in
                if next == .active {
                    OfflineMaintenance.cancel(); board.synchronizeAppearance()
                    if account.usesApple { Task { await account.validateAppleCredential() } }
                } else {
                    liveNavigation = nil
                    recordingDraftDeparture = nil
                    abandonQuestionPlayback()
                    cancelLessonExport()
                    cancelNotebookPDFExport()
                    board.finishCanvasText(); board.voice.interrupt(); board.inkAssist.cancel(); board.saveForInactivity()
                }
                if next == .background, !account.workspaceLocked, access.ready { OfflineMaintenance.schedule(library.workspace) }
            }
            .onChange(of: phase == .active && !showQuestions && !showLibrary && !showSettings && !reading && !account.workspaceLocked,
                      initial: true) { _, visible in
                board.meter.setActive(visible)
            }
            .onChange(of: phase == .active && !showLibrary && !account.workspaceLocked, initial: true) { _, visible in
                board.rendering.setVideoVisible(visible)
            }
            .onChange(of: board.savedContentRevision) { _, _ in
                #if DEBUG && targetEnvironment(simulator)
                releaseOpeningFixture()
                #endif
                if book.id == library.current.id {
                    if autoName && !showLibrary { perform { try library.nameIfNeeded(board.allBlocks, id: book.id) } }
                    account.didSave()
                    iCloudBackup.saved()
                    indexRevision += 1
                }
            }
            .task(id: indexRevision, priority: .utility) {
                await refreshSavedNotebookIndex()
            }
            .onDisappear {
                // Sheets may temporarily cover the editor. A real switch
                // retires the callback, but committed deltas belong to the window.
                if openingOwner() == nil { board.onSavedBlocks = nil }
                cancelTransientWork()
            }
            .onChange(of: book.name) { _, _ in bindSync() }
            .onChange(of: exportUI.progress.map { ownsNotebookPDFExport($0.ticket) }) { _, owns in
                if owns == false, let export = exportUI.progress, !ownsNotebookPDFExport(export.ticket) {
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: (panel != nil && panel != .notebookLookup) || showSettings || tutorUI.visible || showQuestions || showLibrary || filesOpen || reading || graphLaunch != nil || board.palette) { _, covered in
                if covered { board.finishCanvasText() }
            }
            .onChange(of: board.openSelected) { _, open in
                if open { board.openSelected = false; openBlock() }
            }
            .onChange(of: board.textPoint) { _, point in
                if let point { beginText(at: point); board.textPoint = nil }
            }
            .onChange(of: board.ask) { _, go in
                if go { board.ask = false; showTutor(auto: summon && gesture) }
            }
            .task {
                observeLocalEdits()
                bindSync()
            }
            .onChange(of: board.canHandleQueuedOpen && !showLibrary && !account.workspaceLocked, initial: true) { _, opened in
                if opened { finishOpen() }
            }
            #if DEBUG && targetEnvironment(simulator)
            .onChange(of: board.ready && !showLibrary && !editorBusy, initial: true) { _, ready in
                if ready { stagePlacementFixtureIfRequested() }
            }
            .onChange(of: staged?.id) { _, id in openPlacementFixturePalette(id) }
            #endif
            .onChange(of: acceptsQuestionPlayback ? destination?.questionPlayback?.id : nil, initial: true) { _, handoff in
                if handoff != nil { finishOpen() }
            }
            .onChange(of: questionPlaybackCovered) { _, covered in
                if covered { abandonQuestionPlayback() }
            }
            .onChange(of: acceptsQuestionPlayback) { _, visible in
                if !visible { board.voice.cancelQuestionPlayback() }
            }
            .onReceive(board.voice.lockChanges) { locked in
                if locked { abandonQuestionPlayback() }
            }
    }
}
