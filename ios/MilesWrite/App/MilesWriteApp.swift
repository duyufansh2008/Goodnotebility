import AuthenticationServices
import CloudKit
import MetricKit
import TipKit
import PencilKit
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import VisionKit
#if DEBUG && targetEnvironment(simulator) && MW_QA_INTERACTION_TRACE
import OSLog
#endif

@main
struct MilesWriteApp: App {
    @StateObject private var library: Library
    @StateObject private var account = CloudAccount()
    @StateObject private var iCloudBackup = ICloudAutoBackup()
    @Environment(\.scenePhase) private var scenePhase
    @State private var target: NotebookDestination?
    @State private var showLibrary = true
    @AppStorage("nativePrivacyNoticeSeen") private var privacyNoticeSeen = false

    @State private var showWelcome: Bool
    @State private var studyReturn: StudyReturn?

    init() {
        #if DEBUG && targetEnvironment(simulator) && MW_QA_INTERACTION_TRACE
        QAInteractionTrace.arm()
        #endif
        // Classify before the default Library is created or a launch is recorded.
        let defaults = UserDefaults.standard
        let support = URL.applicationSupportDirectory
        let offer = TutorialLaunch.prepare(defaults: defaults, root: support)
        _showWelcome = State(initialValue: offer == .pending)
        TutorialLaunch.configureInitialInput(offer: offer, isPhone: UIDevice.current.userInterfaceIdiom == .phone,
                                             defaults: defaults, root: support, domain: Bundle.main.bundleIdentifier)
        _library = StateObject(wrappedValue: Library())
        DeviceEvents.record(.launch)
        _ = PerformanceArchive.previous
        CrashSummaries.shared.start()
        OfflineMaintenance.register()
        try? Tips.configure()
    }

    var body: some Scene {
        WindowGroup {
            SingleEditor {
                mainDesk
                    .modifier(ShelfNavigationHost(workspace: library.workspace, generation: account.generation, locked: account.workspaceLocked))
            }
        }
        WindowGroup("PDF 参考窗口", id: "pdf-reference", for: UUID.self) { ticket in
            ReferenceWindow(ticket: ticket.wrappedValue, library: library, account: account)
        }
        WindowGroup("笔记对照", id: NotebookReferenceRoute.group, for: NotebookReferenceRoute.self) { route in
            NotebookReferenceWindow(route: route.wrappedValue, library: library, account: account)
        }
    }

    private var mainDesk: some View {
        WritingDesk(library: library, account: account, book: library.current, destination: $target,
                    showLibrary: $showLibrary, studyReturn: $studyReturn)
            .id(library.canvasID)
            .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
                Task { await account.validateAppleCredential() }
            }
            .task { await account.checkAppleAvailability() }
            .modifier(StudyIndexing(library: library, account: account))
            .onAppear { NotebookShortcutAccess.shared.bind(library: library, account: account) }

            .environmentObject(iCloudBackup)
            .onChange(of: scenePhase, initial: true) { _, phase in
                iCloudBackup.scene(phase)
                if phase == .background { NotebookWindowWorkset.shared.reset() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                NotebookWindowWorkset.shared.reset()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                NotebookWindowWorkset.shared.reset()
            }
            .onChange(of: library.books, initial: true) { old, next in
                iCloudBackup.bind(library, account: account)
                if old != next {
                    NotebookWindowWorkset.shared.prune(next)
                    iCloudBackup.saved()
                }
            }
            .onChange(of: account.generation) { _, _ in
                NotebookWindowWorkset.shared.reset()
                NotebookChangeSet.Ledger.shared.reset()
                iCloudBackup.bind(library, account: account)
            }
            .onChange(of: account.workspaceLocked) { _, _ in
                NotebookWindowWorkset.shared.reset()
                NotebookChangeSet.Ledger.shared.reset()
                iCloudBackup.bind(library, account: account)
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged).receive(on: RunLoop.main)) { _ in
                iCloudBackup.didChangeAppleAccount()
            }
            .modifier(LocalSearchMaintenance(books: library.books, locked: account.workspaceLocked))
            .onChange(of: library.workspace) { _, workspace in
                NotebookWindowWorkset.shared.reset()
                if StudyAccess.shared.ready { StudyAccess.shared.updateRequestWorkspace(workspace) }
                iCloudBackup.bind(library, account: account)
                OfflineMaintenance.cancel()
                target = nil
                studyReturn = nil
                showLibrary = true
            }
            .alert("画板目录", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
                Button("知道了") {}
            } message: { Text(library.problem ?? "") }
            .sheet(isPresented: $showWelcome) {
                SettingsTutorial(firstVisit: true)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .onAppear {
                        TutorialLaunch.didShow(defaults: .standard)
                        // This records display only. It never grants external AI consent.
                        privacyNoticeSeen = true
                    }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Established installations go straight to their shelf. If upgrading
                // from before the privacy notice, show it without blocking editing.
                if showLibrary && !showWelcome && !privacyNoticeSeen && !account.workspaceLocked {
                    TutorialPrivacyNotice(acknowledge: { privacyNoticeSeen = true })
                        .frame(maxWidth: 560).padding(.horizontal)
                }
            }
            .task {
                try? await account.refresh()
                if !Task.isCancelled { StudyAccess.shared.activateRequests(in: library.workspace) }
            }
    }
}

// Multiple iPad scenes share a Library and CloudAccount. Only the original
// editor may attach a sync source, restore drafts or save a live canvas.
@MainActor
private final class EditorClaim: ObservableObject {
    private static weak var owner: EditorClaim?
    @Published private(set) var owns = false
    init() { acquire() }
    func acquire() {
        guard Self.owner == nil else { return }
        Self.owner = self
        owns = true
    }
}

private struct SingleEditor<Content: View>: View {
    @StateObject private var claim = EditorClaim()
    @ViewBuilder let content: () -> Content
    var body: some View {
        if claim.owns { content() }
        else {
            ContentUnavailableView {
                Label("画板正在另一个窗口中编辑", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("可从阅读器打开 PDF 参考窗口。关闭原编辑窗口后可在这里继续。")
            } actions: {
                Button("继续书写") { claim.acquire() }
            }
        }
    }
}

struct Destination {
    let point: CGPoint
    let block: String?
    let page: Int?
    var bounds: CGRect?
    var pageCoordinates = false
    var recording: RecordingLocation?
    var graphFormula: GraphFormulaLocation?
    var reviewInk = false
}

struct NotebookDestination {
    let notebook: Notebook
    let value: Destination
}

enum StudyReturn {
    case question(UUID)
    case search(SearchResume)
}

struct DeskCanvas: UIViewControllerRepresentable {
    let controller: CanvasController
    @AppStorage("pencilTap") private var tapChoice = PencilChoice.system
    @AppStorage("pencilSqueeze") private var squeezeChoice = PencilChoice.system
    let fingerDrawing: Bool
    let hover, lowPower, meter, shapes, gesture, summon: Bool
    func makeUIViewController(context: Context) -> CanvasController { controller }
    func updateUIViewController(_ c: CanvasController, context: Context) {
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

enum DeskPanel: String, Identifiable {
    case pages, importFile, backupFolder, restoreBackup, restoreLegacyBackup, recognition, tidy, equation, journal, search, editor, share, scanner, plot, excerpt, paperMarkup
    case previewBackup, driveV2Backup
    var id: String { rawValue }
}

// A Files picker may complete while its sheet is still animating away.
// Remember a single result for the exact editor that opened that picker.
struct DeskFileImportSelection {
    let id = UUID()
    let context: NotebookBackupTicket
    let canvas: String
    private(set) var url: URL?
    private var completed = false

    init(context: NotebookBackupTicket, canvas: String) {
        self.context = context
        self.canvas = canvas
    }

    func ownsDestination(_ current: NotebookBackupTicket, canvas: String) -> Bool {
        self.canvas == canvas && context.workspace == current.workspace && context.book == current.book
    }

    mutating func receive(_ url: URL?, id: UUID) -> Bool {
        guard id == self.id, !completed else { return false }
        completed = true
        self.url = url
        return true
    }
}

struct WritingDesk: View {
    @EnvironmentObject private var iCloudBackup: ICloudAutoBackup
    @Environment(\.scenePhase) private var phase
    @ObservedObject var access = StudyAccess.shared
    @AppStorage("studyHandoff") var useHandoff = false
    @AppStorage("studySpotlight") var spotlightTitles = false
    @AppStorage("studyRecent") var recentTitles = false
    @State var suggestedTitle: String?
    @State var shortcutQuery = ""
    @State var showingIntro = false
    @AppStorage("writeAppearance") var appearance = "system"
    @Binding var showLibrary: Bool
    @Binding var studyReturn: StudyReturn?
    @State var searchResume: SearchResume?
    @State var questionResume: UUID?
    @State var collectedQuestion: TutorMistake?
    @State var collectingQuestion = false
    @State var showQuestions = false
    @State var questionSeed: TutorFocus?
    @State var tutorVisible = false
    @State var tutorAuto = false
    @State var tutorFocus: TutorFocus?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var deskTypeSize
    @Namespace var lens
    @AppStorage("toolbarEdge") var toolbarEdge: ToolbarEdge = .right
    @GestureState var toolbarDrag: DragGesture.Value?
    @State var showSettings = false
    @State var accountSettings = false
    @State var tutorCollapsed = false
    @State var filesOpen = false
    @AppStorage("fingerDrawing") var fingerDrawing = false
    @AppStorage("shapeAssist") var shapes = true
    @AppStorage("lowPower") var lowPower = false
    @AppStorage("hover") var hover = true
    @AppStorage("localOCR") var localOCR = false
    @AppStorage("imageOCR") var imageOCR = false
    @State private var indexRevision = 0
    @AppStorage("meter") var meter = false
    @AppStorage("holdToSendScreenshot") var gesture = false
    @AppStorage("summonAssistant") var summon = true
    @AppStorage("autoName") var autoName = true
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let book: Notebook
    @Binding var destination: NotebookDestination?
    @State private var mountedDesk = false
    @State private var openingFile: URL?
    @StateObject var board: CanvasController
    @State var backupTicket: NotebookBackupTicket?
    @State var backupPickerID: UUID?
    @State var backupJob: Task<Void, Never>?
    @State var panel: DeskPanel?
    @State var searchOrigin: (point: CGPoint, zoom: CGFloat, block: String?, page: Int?)?
    @State var searchSelection: (book: Notebook, destination: Destination, resume: SearchResume)?
    @State var pending = BoardBlock(kind: .text)
    @State var confirmLessonExport = false
    @State var sharing: URL?
    @State var reading = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State var pickingPhoto = false
    @State var photo: PhotosPickerItem?
    @AppStorage("focusMode") var focusMode = false
    @State var busy = false
    @State var rename = false
    @State var title = ""
    @State var sharingFolder = UUID().uuidString
    @State var staged: BoardBlock?
    @State var importedPDFChoice: Documents.ImportCandidate?
    @State var fileImportSelection: DeskFileImportSelection?
    @State var fileImportJob: (selection: DeskFileImportSelection, task: Task<Void, Never>)?
    @State var pdfImportOffer: (id: String, selection: DeskFileImportSelection)?
    @State var importPickerDismissing = false
    @State var placementPoint: CGPoint?
    @AppStorage("wideTutorPanel") var tutorWide = false
    @State var sheetInPlace: BoardBlock?
    @State var graphLaunch: GraphLaunch?

    // No reference command on phones or in scenes that cannot open another window.
    private var readerReference: ((BoardBlock) -> Void)? {
        guard multipleWindows, UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        return { item in openReference(item) }
    }

    private func openReference(_ item: BoardBlock) {
        guard !account.workspaceLocked, library.current.id == book.id, item.kind == .pdf else { return }
        let ticket = ReferenceWindow.offer(item, book: book.id, workspace: library.workspace, generation: account.generation)
        openWindow(id: "pdf-reference", value: ticket)
    }

    let accent = Color(red: 0.12, green: 0.32, blue: 0.79)

    init(library: Library, account: CloudAccount, book: Notebook, destination: Binding<NotebookDestination?>, showLibrary: Binding<Bool>,
         studyReturn: Binding<StudyReturn?>) {
        self.library = library
        self.account = account
        self.book = book
        self._destination = destination
        self._showLibrary = showLibrary
        self._studyReturn = studyReturn
        _board = StateObject(wrappedValue: CanvasController(
            store: book.store, offerSavedWindow: NotebookWindowWorkset.editorPublisher(for: book, library: library, account: account)))
    }

    var editorBusy: Bool {
        showQuestions || panel != nil || fileImportSelection != nil || reading || showSettings || tutorVisible || pickingPhoto || rename || busy ||
        graphLaunch != nil || staged != nil || importedPDFChoice != nil || sheetInPlace != nil || board.typingOnCanvas || sharing != nil || filesOpen ||
        account.workspaceLocked || phase != .active
    }

    // Launch and browse the shelf without asking UIKit to load the current
    // notebook. Once used, retain the desk to preserve scroll/undo/search state.
    private var wantsDesk: Bool { !account.workspaceLocked && (!showLibrary || showSettings) }
    var canLeaveDesk: Bool { board.canLeaveWithoutLoading || board.canLeaveAfterLoad }

    @ViewBuilder private var mountedContent: some View {
        if mountedDesk || wantsDesk { desk }
        else { Color.clear.ignoresSafeArea().statusBarHidden(true) }
    }

    private var deskWithOverlays: some View {
        systemActions(mountedContent, busy: editorBusy)
            .onChange(of: wantsDesk, initial: true) { _, wantsDesk in
                if wantsDesk { mountedDesk = true }
            }
            .onChange(of: editorBusy, initial: true) { _, editing in
                if library.current.id == book.id { account.editingSuspended = editing }
            }
            .accessibilityHidden(showLibrary || account.workspaceLocked)
            .allowsHitTesting(!showLibrary)
            .overlay(alignment: .bottomLeading) {
                if let origin = searchOrigin, !editorBusy, !showLibrary {
                    HStack {
                        Button("返回原处", systemImage: "arrow.uturn.backward") {
                            if let page = origin.page, var item = board.blocks.first(where: { $0.id == origin.block }),
                               item.supportsMarkup, item.page != page, page < Documents.pageCount(item) {
                                item.page = page
                                board.apply(item, centerNew: false)
                            }
                            board.setZoom(origin.zoom)
                            board.go(to: origin.point, animated: false)
                            searchOrigin = nil
                        }
                        Button("关闭", systemImage: "xmark") { searchOrigin = nil }.labelStyle(.iconOnly)
                    }.buttonStyle(.bordered).padding(6).background(.regularMaterial, in: Capsule())
                        .padding(.leading, 16).padding(.bottom, 96)
                }
            }
            .overlay { if showLibrary { webHome } }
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

    private var deskWithSheets: some View {
        deskWithOverlays
            .sheet(item: $panel, onDismiss: panelDidDismiss) { sheet($0) }
            .onChange(of: account.generation) { _, _ in cancelFileBackup() }
            .onReceive(library.$workspace) { workspace in cancelDeskFileImport(keepingWorkspace: workspace) }
            .onReceive(library.$current) { current in
                if current.id != book.id || current.directory != book.directory { cancelDeskFileImport() }
            }
            .onChange(of: showLibrary) { _, showing in
                if showing { cancelDeskFileImport() }
            }
            .onChange(of: account.workspaceLocked) { _, locked in
                if locked {
                    board.finishCanvasText()
                    cancelFileBackup()
                    OfflineMaintenance.cancel()
                    graphLaunch = nil
                    showQuestions = false
                    searchSelection = nil
                    searchResume = nil
                    questionResume = nil
                    studyReturn = nil
                    collectedQuestion = nil
                    cancelDeskFileImport()
                    importPickerDismissing = false
                    openingFile = nil
                    board.voice.leave()
                    panel = nil
                    reading = false
                    showSettings = false
                    sharing = nil
                    pickingPhoto = false
                    photo = nil
                }
            }
            .fullScreenCover(isPresented: $showQuestions, onDismiss: { questionSeed = nil; questionResume = nil }) {
                QuestionBoard(library: library, account: account, seed: questionSeed, resume: questionResume,
                              locate: { item, target, card in
                    tutorVisible = false
                    if openResult(item, target) { studyReturn = .question(card) }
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
                if library.current.id == book.id { board.finishReading(pending) }
            }) {
                DocumentReader(block: $pending, book: book, drawing: PKDrawing(),
                               reference: readerReference,
                               commitMarkup: { saved in
                    guard library.current.id == book.id, !account.workspaceLocked else { return }
                    board.endReading(saved)
                    board.save()
                })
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
                    if board.canLeaveAfterLoad { load(url) }
                    else { openingFile = url }
                }
            }
    }

    private var issuePresented: Binding<Bool> {
        Binding(get: { board.issue != nil }, set: { if !$0 { board.issue = nil } })
    }

    private var deskWithDialogs: some View {
        deskWithSheets
            .confirmationDialog("讲义要怎样放进笔记？", isPresented: Binding(
                get: { importedPDFChoice != nil && !importPickerDismissing }, set: { if !$0 && !importPickerDismissing { importedPDFChoice = nil } }
            ), titleVisibility: .visible, presenting: importedPDFChoice) { choice in
                if choice.allowsPDFPageInsertion {
                    Button("把 \(Documents.pageCount(choice.block)) 页插入笔记") { insertHandoutPages(choice) }
                }
                Button("保留整份作一份讲义") { placeWholeHandout(choice.block) }
                Button("取消", role: .cancel) { clearPDFImportOffer(choice.block.id) }
            } message: { choice in
                if choice.allowsPDFPageInsertion {
                    Text("按页插入可逐页书写。要从阅读器分享原件，请保留整份讲义。")
                } else if choice.pdfPageInsertion == .keepEncryptedOriginal {
                    Text("加密 PDF 仅保留整份讲义，不会拆页。")
                } else {
                    Text("此 PDF 不能拆页，但可以保留整份讲义。")
                }
            }
            .confirmationDialog("导出离线课堂笔记？", isPresented: $confirmLessonExport, titleVisibility: .visible) {
                Button("导出 HTML 文件") { exportLesson() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("文件含画板预览、文字、全部录音和文稿。任何拿到文件的人都能在电脑浏览器中离线查看和回听。")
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

    var body: some View {
        deskWithDialogs
            .onChange(of: phase) { _, next in
                if next == .active {
                    OfflineMaintenance.cancel(); board.synchronizeAppearance()
                    if account.usesApple { Task { await account.validateAppleCredential() } }
                } else {
                    board.finishCanvasText(); board.voice.interrupt(); board.inkAssist.cancel(); board.saveForInactivity()
                }
                if next == .background, !account.workspaceLocked, access.ready { OfflineMaintenance.schedule(library.workspace) }
            }
            .onChange(of: phase == .active && !showQuestions && !showLibrary && !showSettings && !reading && !account.workspaceLocked,
                      initial: true) { _, visible in
                board.meter.setActive(visible)
            }
            .onChange(of: board.savedContentRevision) { _, _ in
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
            .onChange(of: book.name) { _, _ in bindSync() }
            .onChange(of: staged?.id) { _, _ in placementPoint = nil }
            .onChange(of: panel != nil || showSettings || tutorVisible || showQuestions || showLibrary || filesOpen || reading || graphLaunch != nil || board.palette) { _, covered in
                if covered { board.finishCanvasText() }
            }
            .onChange(of: board.openSelected) { _, open in
                if open { board.openSelected = false; openBlock() }
            }
            .onChange(of: board.textPoint) { _, point in
                if let point {
                    #if DEBUG && targetEnvironment(simulator) && MW_QA_INTERACTION_TRACE
                    QAInteractionTrace.emit(.canvasPointDelivered)
                    #endif
                    beginText(at: point)
                    board.textPoint = nil
                }
            }
            .onChange(of: board.ask) { _, go in
                if go { board.ask = false; showTutor(auto: summon && gesture) }
            }
            .task {
                observeLocalEdits()
                bindSync()
            }
            .onChange(of: board.canLeaveAfterLoad && !showLibrary && !account.workspaceLocked, initial: true) { _, opened in
                if opened { finishOpen() }
            }
    }

    private func refreshSavedNotebookIndex() async {
        guard indexRevision > 0, !account.workspaceLocked, book.id == library.current.id else { return }
        let workspace = library.workspace
        let accountGeneration = account.generation
        let index = BoardSearchIndex.shared
        let ticket = await index.workspaceEpoch
        do { try await Task.sleep(for: .seconds(InkOptions.interval)) } catch { return }
        guard !account.workspaceLocked, workspace == library.workspace else { return }
        guard accountGeneration == account.generation, book.id == library.current.id else { return }
        if phase == .active && spotlightTitles && !account.workspaceLocked {
            NotificationCenter.default.post(name: .studyContentChanged, object: book.id)
        }
        guard phase == .active, localOCR || imageOCR, !lowPower, !account.workspaceLocked else { return }
        let scope = library.workspace
        let intake: (scope: String, since: Date)? = QuestionIntake.enabled(scope)
            ? (scope: scope, since: board.recognizesQuestionsSince) : nil
        await index.warm(book, intake: intake, changes: board.durableChanges, workspaceTicket: ticket)
    }

    private func finishOpen() {
        guard library.current.id == book.id, library.current.directory == book.directory else { return }
        if let destination {
            self.destination = nil
            if board.ready, destination.notebook.id == book.id, destination.notebook.directory == book.directory {
                navigate(destination.value)
            }
        }
        if let openingFile {
            self.openingFile = nil
            load(openingFile)
        }
    }

    private func observeLocalEdits() {
        let scope = library.workspace
        let id = book.id
        board.onSavedBlocks = { [weak board, weak library, weak account] changed in
            guard let account, !account.workspaceLocked, scope == library?.workspace, QuestionIntake.enabled(scope) else { return }
            let recognize = InkOptions.images && !UserDefaults.standard.bool(forKey: "lowPower")
            Task(priority: .utility) { [weak board] in
                do { try await TutorMistakeStore.shared.scanBlocks(changed, book: id, scope: scope, recognize: recognize) }
                catch is CancellationError {}
                catch { board?.issue = error.localizedDescription }
            }
        }
    }

    private var desk: some View {
        DeskCanvas(controller: board, fingerDrawing: fingerDrawing,
               hover: hover, lowPower: lowPower, meter: meter, shapes: shapes, gesture: gesture, summon: summon)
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
        .onChange(of: showLibrary) { _, showing in
            if showing { board.voice.leave() }
            else { board.voice.recover() }
        }
        .onAppear { if !showLibrary && !account.workspaceLocked { board.voice.recover() } }
        .onDisappear {
            board.finishCanvasText()
            board.voice.leave()
            cancelFileBackup()
            // A compact system file sheet can cover the editor; accepting its result is not leaving the note.
            if panel != .importFile && fileImportSelection == nil { cancelDeskFileImport() }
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
        .background { if !showLibrary && panel == nil && !reading && !showSettings &&
            graphLaunch == nil && !board.typingOnCanvas && sheetInPlace == nil && !tutorVisible && !account.workspaceLocked {
            deskShortcuts
        } }
        .statusBarHidden(true)
        .overlay {
            if busy { ProgressView("正在处理…").padding(20).deskMaterial() }
        }
        .tint(accent)
    }

    func icon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium))
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(width: 44, height: 44)
            .background(selected ? accent : Color.clear, in: Circle())
            .contentShape(Rectangle())
    }
}

extension View {
    @ViewBuilder func deskMaterial() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(.indigo.opacity(0.055)), in: .capsule).edgeLight(Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}

#if DEBUG && targetEnvironment(simulator) && MW_QA_INTERACTION_TRACE
/// Simulator-only telemetry. Fixed stages and booleans; never reads editor text or accessibility.
@MainActor
enum QAInteractionTrace {
    enum Stage: String, Sendable {
        case armed
        case overflow
        case appTextFieldDidBegin
        case appTextFieldDidEnd
        case appTextViewDidBegin
        case appTextViewDidEnd
        case keyboardWillShow
        case keyboardDidShow
        case keyboardWillHide
        case keyboardDidHide
        case windowDidBecomeKey
        case windowDidResignKey
        case tutorShowApplied
        case tutorCollapseApplied
        case tutorCloseApplied
        case canvasToolChanged
        case canvasTapTouch
        case canvasTapShouldBegin
        case canvasTapRecognized
        case canvasPointPublished
        case canvasPointDelivered
        case canvasTextAtPoint
        case canvasTextPageValid
        case canvasTextCandidate
        case canvasEditorMounted
        case canvasEditorWindow
        case canvasFocusAttempt
        case canvasFocusReturned
        case canvasFocusPermitArmed
        case canvasFocusDelegateEnd
        case canvasFocusPermitResult
        case canvasFocusRecovery
        case canvasFocusCompetingResponder
        case canvasFocusRecoveryReturned
        case canvasFocusSettledByInput
        case canvasFocusSettledByKeyboard
        case canvasTextFinish
        case canvasTextExitTap
        case canvasTextExitTool
        case canvasTextExitAccessory
        case canvasTextExitEscape
        case brushFingerChanged
        case brushDismissRequested
        case brushPolicyChanged
        case brushTouchMinimumChanged
    }

    private static let log = Logger(subsystem: "bar.miles.MilesWrite.qa", category: "Interaction")
    private static var observers: [NSObjectProtocol] = []
    private static var sequence: UInt64 = 0

    static func arm() {
        guard observers.isEmpty else { return }
        let events: [(Notification.Name, Stage)] = [
            (UITextField.textDidBeginEditingNotification, .appTextFieldDidBegin),
            (UITextField.textDidEndEditingNotification, .appTextFieldDidEnd),
            (UITextView.textDidBeginEditingNotification, .appTextViewDidBegin),
            (UITextView.textDidEndEditingNotification, .appTextViewDidEnd),
            (UIResponder.keyboardWillShowNotification, .keyboardWillShow),
            (UIResponder.keyboardDidShowNotification, .keyboardDidShow),
            (UIResponder.keyboardWillHideNotification, .keyboardWillHide),
            (UIResponder.keyboardDidHideNotification, .keyboardDidHide),
            (UIWindow.didBecomeKeyNotification, .windowDidBecomeKey),
            (UIWindow.didResignKeyNotification, .windowDidResignKey)
        ]
        let center = NotificationCenter.default
        observers = events.map { name, stage in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                // Observe UIKit's main-thread events without scheduling a new hop.
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { QAInteractionTrace.emit(stage) }
            }
        }
        emit(.armed)
    }

    static func emit(_ stage: Stage, _ a: Bool? = nil, _ b: Bool? = nil, _ c: Bool? = nil) {
        guard sequence <= 512 else { return }
        sequence += 1
        let overflow = sequence == 513
        let recorded: Stage = overflow ? .overflow : stage
        func bit(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "-" }
        let timeUs = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000)
        let line = "seq=\(sequence) time_us=\(timeUs) stage=\(recorded.rawValue) a=\(bit(overflow ? nil : a)) b=\(bit(overflow ? nil : b)) c=\(bit(overflow ? nil : c))"
        log.notice("\(line, privacy: .public)")
    }
}
#endif
