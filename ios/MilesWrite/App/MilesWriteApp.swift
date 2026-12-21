import AuthenticationServices
import CloudKit
import MetricKit
import TipKit
import PencilKit
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import VisionKit

#if DEBUG && targetEnvironment(simulator)
private extension OpeningUITestFixture {
    @MainActor func library(pagedExport: Bool) throws -> Library {
        let fm = FileManager.default
        if holdA {
            // UUID-pair directory must not exist; never rewrite an older fixture.
            if pagedExport, fm.fileExists(atPath: root.path) { throw CocoaError(.fileWriteFileExists) }
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
        } else {
            let rootInfo = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            for member in [url(a), url(b), root.appending(path: "Library.json")] {
                let info = try member.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else {
                    throw CocoaError(.fileReadNoPermission)
                }
            }
        }
        let library = Library(root: root)
        guard library.workspace.isEmpty, library.workspaceIsReadable else { throw CocoaError(.fileReadNoPermission) }
        if holdA {
            let points = [CGPoint(x: 95, y: 142), CGPoint(x: 120, y: 166)].enumerated().map { index, location in
                PKStrokePoint(location: location, timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
            }
            let ink = PKStroke(ink: PKInk(.pen, color: .black),
                               path: PKStrokePath(controlPoints: points, creationDate: Date()))
            try library.create(Board(drawing: PKDrawing(strokes: [ink])), title: "Opening fixture A", id: a)
            // Same opaque padding as the large-open component fixture. No app format
            // flags or timing changes; this legitimately reaches the real async reader.
            let archive = try PropertyListSerialization.propertyList(from: Data(contentsOf: url(a)),
                                                                       options: [], format: nil)
            guard var fields = archive as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            fields["opaque"] = Data(repeating: 0xAD, count: 8 * 1024 * 1024)
            let bytes = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
            try bytes.write(to: url(a), options: .atomic)
            try library.create(pagedExport ? Board.notebook() : Board(), title: "Opening fixture B", id: b)
        }
        guard [a, b].allSatisfy({ id in
            library.books.contains(where: { $0.id == id && !$0.archived && matches($0.store, book: id) })
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return library
    }
}

private struct LastNotebookRemovalUITestFixture {
    private enum Mode: String { case fresh, reopen }
    private enum Fault: LocalizedError {
        case unexpectedProposal, beforeIndexWrite

        var errorDescription: String? {
            switch self {
            case .unexpectedProposal: "Unexpected last-notebook removal fixture proposal."
            case .beforeIndexWrite: "Last notebook fixture: index write failed."
            }
        }
    }

    private static let modeKey = "MW_UI_LAST_REMOVAL_MODE"
    private static let archivedKey = "MW_UI_LAST_REMOVAL_ARCHIVED"
    private static let currentKey = "MW_UI_LAST_REMOVAL_CURRENT"

    static var isRequested: Bool {
        let env = ProcessInfo.processInfo.environment
        return [modeKey, archivedKey, currentKey].contains { env[$0] != nil }
    }

    private static func canonicalID(_ value: String?) -> UUID? {
        guard let value, let id = UUID(uuidString: value), value == id.uuidString else { return nil }
        return id
    }

    private static func requireType(_ url: URL, _ type: FileAttributeType) throws {
        // Using the path without a trailing separator lets attributes reject symlinks.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == type else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    private static func validateFiles(at root: URL, archived: Notebook, current: Notebook) throws {
        let fm = FileManager.default
        try requireType(root, .typeDirectory)
        let required = Set(["Library.json", archived.filename, current.filename])
        let currentSidecars = Set([
            ".ink", ".previous.slot", ".previous.0", ".previous.1",
            ".previous.0.ink", ".previous.1.ink"
        ].map { current.filename + $0 })
        let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard required.isSubset(of: Set(files.map(\.lastPathComponent))) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for file in files {
            let name = file.lastPathComponent
            if required.contains(name) || currentSidecars.contains(name) {
                try requireType(file, .typeRegular)
            } else if name == "History" {
                // An ordinary save may create only this fixture notebook's autosave history.
                try requireType(file, .typeDirectory)
                for folder in try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    guard folder.lastPathComponent == current.id.uuidString else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try requireType(folder, .typeDirectory)
                    for snapshot in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        let name = snapshot.deletingPathExtension().lastPathComponent
                        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
                        guard snapshot.pathExtension == "mwpk", parts.count == 3,
                              let time = Int64(parts[0]), time > 0, parts[1] == "auto",
                              canonicalID(String(parts[2])) != nil else { throw CocoaError(.fileReadCorruptFile) }
                        try requireType(snapshot, .typeRegular)
                    }
                }
            } else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    @MainActor static func library() throws -> Library {
        let env = ProcessInfo.processInfo.environment
        guard let rawMode = env[modeKey], let mode = Mode(rawValue: rawMode),
              let a = canonicalID(env[archivedKey]), let b = canonicalID(env[currentKey]), a != b else {
            throw CocoaError(.fileReadNoPermission)
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "LastNotebookRemovalUI-\(a.uuidString)-\(b.uuidString)", directoryHint: .isDirectory)
        let archived = Notebook(id: a, name: "Removal fixture A", filename: a.uuidString + ".mwpk",
                                archived: true, directory: root)
        let current = Notebook(id: b, name: "Removal fixture B", filename: b.uuidString + ".mwpk", directory: root)
        let initial = [current, archived]
        if mode == .fresh {
            // mkdir must succeed exclusively; nothing may be replaced in an existing fixture.
            try fm.createDirectory(at: root, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try requireType(root, .typeDirectory)
            let points = [CGPoint(x: 95, y: 142), CGPoint(x: 120, y: 166)].enumerated().map { index, location in
                PKStrokePoint(location: location, timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
            }
            let ink = PKStroke(ink: PKInk(.pen, color: .black),
                               path: PKStrokePath(controlPoints: points, creationDate: Date()))
            try archived.store.save(Board(), sharePDF: false)
            try current.store.save(Board(drawing: PKDrawing(strokes: [ink])), sharePDF: false)
            // Sole initial synthetic index. The test's removal still calls the real Library.
            try JSONEncoder().encode(initial).write(to: root.appending(path: "Library.json"),
                                                    options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        try validateFiles(at: root, archived: archived, current: current)
        guard try Library.index(at: root) == initial,
              try archived.store.load().drawing.strokes.isEmpty,
              try current.store.load().drawing.strokes.count == 1 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let library = Library(root: root)
        guard library.workspace.isEmpty, library.workspaceIsReadable,
              library.books == initial, library.current == current else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if mode == .fresh {
            var removed = current
            removed.archived = true
            let finalTail = [removed, archived]
            library.beforeIndexWrite = { [weak library] next in
                // Other paths (including cancellation and ordinary saving) cannot consume the fault.
                guard next.contains(where: { $0.id == b && $0.archived }) else { return }
                guard let library, library.workspace.isEmpty, library.workspaceIsReadable,
                      library.current == current, library.books == initial, try Library.index(at: root) == initial,
                      let replacement = next.first, Array(next.dropFirst()) == finalTail,
                      !replacement.archived, replacement.directory == root, replacement.id != a, replacement.id != b,
                      replacement.filename == replacement.id.uuidString + ".mwpk" else { throw Fault.unexpectedProposal }
                try requireType(replacement.store.url, .typeRegular)
                let blank = try replacement.store.load()
                guard blank.drawing.strokes.isEmpty, blank.blocks.isEmpty, blank.pages == nil else {
                    throw Fault.unexpectedProposal
                }
                library.beforeIndexWrite = nil
                throw Fault.beforeIndexWrite
            }
        }
        return library
    }
}
#endif

/// The shelf can discard a pending open without invalidating an editor that admitted writes.
struct NotebookOpeningSession {
    private(set) var id = UUID()

    func owns(_ expected: UUID) -> Bool { id == expected }

    func canRetire(_ expected: UUID, openingReadOnly: Bool, ready: Bool, permitted: Bool) -> Bool {
        owns(expected) && openingReadOnly && !ready && permitted
    }

    mutating func retire(_ expected: UUID, openingReadOnly: Bool, ready: Bool, permitted: Bool) -> Bool {
        guard canRetire(expected, openingReadOnly: openingReadOnly, ready: ready, permitted: permitted)
        else { return false }
        id = UUID()
        return true
    }
}

private struct NotebookDeskIdentity: Hashable {
    let canvas: String
    let opening: UUID
}

@main
struct MilesWriteApp: App {
    @StateObject private var library: Library
    @StateObject private var account = CloudAccount()
    @StateObject private var iCloudBackup = ICloudAutoBackup()
    @Environment(\.scenePhase) private var scenePhase
    @State private var target: NotebookDestination?
    @State private var showLibrary = true
    @State private var deskOpening = NotebookOpeningSession()

    @State private var studyReturn: StudyReturn?

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if LastNotebookRemovalUITestFixture.isRequested {
            guard !OpeningUITestFixture.isRequested, !NotebookPDFExportUITestGate.isRequested,
                  let seeded = try? LastNotebookRemovalUITestFixture.library() else {
                fatalError("Cannot prepare the isolated last-notebook removal UI test fixture.")
            }
            _library = StateObject(wrappedValue: seeded)
            return
        }
        let pdfExportUI = NotebookPDFExportUITestGate.isRequested
        if OpeningUITestFixture.isRequested || pdfExportUI {
            guard let fixture = OpeningUITestFixture.active,
                  !pdfExportUI || NotebookPDFExportUITestGate.matches(fixture),
                  let seeded = try? fixture.library(pagedExport: pdfExportUI) else {
                fatalError("Cannot prepare the isolated opening UI test fixture.")
            }
            _library = StateObject(wrappedValue: seeded)
            return
        }
        #endif
        // Classify before the default Library is created or a launch is recorded.
        let defaults = UserDefaults.standard
        let support = URL.applicationSupportDirectory
        let offer = TutorialLaunch.prepare(defaults: defaults, root: support)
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
                    .modifier(ShelfNavigationHost(workspace: library.workspace, generation: account.generation, locked: account.workspaceLocked, showsShelf: showLibrary))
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
                    showLibrary: $showLibrary, studyReturn: $studyReturn, openingSession: $deskOpening)
            .id(NotebookDeskIdentity(canvas: library.canvasID, opening: deskOpening.id))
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
            .onReceive(library.$current) { current in
                // This binding outlives individual desk views. A genuine
                // A→B→A must not resurrect an unconsumed route.
                if let review = target?.questionPlayback, current.id != review.scope.book ||
                    current.directory != review.scope.directory { target = nil }
            }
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
            .task {
                try? await account.refresh()
                if !Task.isCancelled { StudyAccess.shared.activateRequests(in: library.workspace) }
            }
    }
}

// Multiple iPad scenes share a Library and CloudAccount. Only the current
// ordinary editor may attach a sync source, restore drafts or save a live canvas.
@MainActor
final class EditorOwnership: ObservableObject {
    static let shared = EditorOwnership()
    @Published private var availabilityRevision = false
    private weak var owner: EditorClaim?
    private var refreshScheduled = false

    var occupied: Bool { owner != nil }

    fileprivate func acquire(_ claim: EditorClaim) -> Bool {
        guard owner == nil else { return false }
        owner = claim
        refreshAvailability()
        return true
    }

    fileprivate func refreshAvailability() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.availabilityRevision.toggle()
        }
    }
}

@MainActor
final class EditorClaim: ObservableObject {
    private nonisolated let ownership: EditorOwnership
    @Published private(set) var owns = false

    init(ownership: EditorOwnership = .shared) {
        self.ownership = ownership
        acquire()
    }

    @discardableResult
    func acquire() -> Bool {
        if owns { return true }
        guard ownership.acquire(self) else { return false }
        owns = true
        return true
    }

    deinit {
        // Do not change the lock here: the weak owner clears by identity.
        // A delayed refresh from this view can never invalidate another owner.
        Task { @MainActor [ownership] in ownership.refreshAvailability() }
    }
}

private struct SingleEditor<Content: View>: View {
    @StateObject private var claim = EditorClaim()
    @ObservedObject private var ownership = EditorOwnership.shared
    @ViewBuilder let content: () -> Content

    var body: some View {
        if claim.owns {
            content()
        } else if ownership.occupied {
            ContentUnavailableView {
                Label("画板正在另一个窗口中编辑", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("从 iPad 的窗口列表切回原窗口继续书写。想在这里继续时，请先确认原窗口已保存，再关闭它。")
            }
        } else {
            ContentUnavailableView {
                Label("可在此窗口继续书写", systemImage: "pencil")
            } actions: {
                Button("继续书写") { claim.acquire() }
                    .buttonStyle(.borderedProminent)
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
    var questionPlayback: QuestionPlaybackDestination?
}

struct QuestionPlaybackTarget: Equatable {
    let book: UUID
    let directory: URL
    let block: String?
    let page: Int?
    let bounds: CGRect?
    let pageCoordinates: Bool

    init(_ destination: Destination, in notebook: Notebook) {
        book = notebook.id
        directory = notebook.directory
        block = destination.block
        page = destination.page
        bounds = destination.bounds
        pageCoordinates = destination.pageCoordinates
    }
}

struct QuestionPlaybackDestination {
    let id = UUID()
    let scope: QuestionPlaybackScope
    let target: QuestionPlaybackTarget
    let files: BoardStore.JournalFiles
    let liveSource: QuestionPlaybackLiveSource?

    @MainActor
    func stillAddresses(_ value: Destination, notebook: Notebook, board: CanvasController) -> Bool {
        guard value.reviewInk, value.recording == nil, value.graphFormula == nil,
              target == QuestionPlaybackTarget(value, in: notebook) else { return false }
        if let liveSource { return liveSource.matches(value, board: board) }
        return (try? notebook.store.journalFiles()) == files
    }
}

private struct QuestionPlaybackDeparture {
    let notebook: Notebook
    let destination: Destination
    let card: UUID
    let cover: UUID
    let witness: QuestionPlaybackDestination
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
    static func dismantleUIViewController(_ controller: CanvasController, coordinator: ()) {
        controller.cancelOpeningWindow()
    }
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
    case previewBackup, driveV2Backup, searchCurrentBook
    var id: String { rawValue }
}

// A Files picker may complete while its sheet is still animating away.
// Remember a single result for the exact editor that opened that picker.
struct DeskFileImportSelection {
    enum Origin {
        case ordinary
        case pageToolbar(UUID?)
    }

    enum ToolbarPDFPlacement: Equatable {
        case useExistingPlacement, inserted, retry
    }

    let id = UUID()
    let context: NotebookBackupTicket
    let canvas: String
    let origin: Origin
    private(set) var url: URL?
    private var completed = false

    init(context: NotebookBackupTicket, canvas: String, origin: Origin = .ordinary) {
        self.context = context
        self.canvas = canvas
        self.origin = origin
    }

    func ownsDestination(_ current: NotebookBackupTicket, canvas: String) -> Bool {
        self.canvas == canvas && context.workspace == current.workspace && context.book == current.book
    }

    @MainActor
    func insertToolbarSinglePDF(_ candidate: Documents.ImportCandidate, into board: CanvasController,
                                current: NotebookBackupTicket, canvas: String,
                                writerGeneration: UInt64?) throws -> ToolbarPDFPlacement {
        guard case .pageToolbar(let capturedPage) = origin, candidate.block.kind == .pdf,
              Documents.pageCount(candidate.block) == 1
        else { return .useExistingPlacement }
        // insertPages settles inline text before planning. A retired destination
        // must be declined first, without settling an unrelated draft on another page.
        guard url?.isFileURL == true, context == current, ownsDestination(current, canvas: canvas),
              writerGeneration == current.generation, let capturedPage,
              board.containsPDFInsertionPage(capturedPage), board.canEditPages else { return .retry }
        let inserted = try board.insertPages([NotePages.singleImportPage(candidate.block)], after: capturedPage)
        return inserted ? .inserted : .retry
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
    @State private var questionPlaybackCover: UUID?
    @State private var questionPlaybackDeparture: QuestionPlaybackDeparture?
    @State var liveNavigation: LiveRecordingNavigation?
    var activeRecordingScene: Bool { phase == .active && !account.workspaceLocked && UIApplication.shared.isProtectedDataAvailable }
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
    @State var tutorCollapsedAt: TutorCanvasShortcutScope?
    @State var tutorIdleAt: TutorCanvasShortcutScope?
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
    @Binding private var openingSession: NotebookOpeningSession
    private let openingToken: UUID
    private let openingCanvasID: String
    private let openingOwner: @MainActor () -> UInt64?
    #if DEBUG && targetEnvironment(simulator)
    @State private var openingFixtureHeld = false
    @State private var openingFixtureReturned = false
    #endif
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
    @State var sharing: DeskShareSession?
    @State var notebookPDFExport: NotebookPDFExportProgress?
    @State var notebookPDFExportTask: Task<Void, Never>?
    @State var reading = false
    private struct ReaderTicket: Equatable {
        let id = UUID()
        let workspace: String
        let generation: UInt64
        let file: URL
    }
    @State private var readerTicket: ReaderTicket?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State var pickingPhoto = false
    @State var photo: PhotosPickerItem?
    @AppStorage("focusMode") var focusMode = false
    @State var busy = false
    @State var rename = false
    @State var title = ""
    @State var staged: BoardBlock?
    @State var importedPDFChoice: Documents.ImportCandidate?
    @State var fileImportSelection: DeskFileImportSelection?
    @State var fileImportJob: (selection: DeskFileImportSelection, task: Task<Void, Never>)?
    @State var pdfImportOffer: (id: String, selection: DeskFileImportSelection)?
    @State var pendingPDFPages: DeskPDFPageInsertion?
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

    func presentReader(_ item: BoardBlock) throws {
        guard !account.workspaceLocked, library.workspaceIsReadable,
              library.current.id == book.id, library.current.directory == book.directory
        else { throw ReaderMarkupCommitError.stale }
        pending = try board.beginReading(item)
        readerTicket = ReaderTicket(workspace: library.workspace, generation: account.generation, file: book.store.url)
        reading = true
    }

    var notebookPDFExportSurface: NotebookPDFExportSurface {
        // These inline surfaces can already coexist with the Files menu. Keep
        // their current state rather than closing them or rejecting that route.
        .init(tutorVisible: tutorVisible, tutorCollapsed: tutorCollapsed, staged: staged?.id,
              offeredPDF: importedPDFChoice?.block.id, pendingPDF: pendingPDFPages?.selection.id,
              inlineSheet: sheetInPlace?.id)
    }

    func ownsNotebookPDFExport(_ ticket: NotebookPDFExportTicket) -> Bool {
        phase == .active && UIApplication.shared.isProtectedDataAvailable &&
            !account.workspaceLocked && library.workspaceIsReadable &&
            ticket.workspace == library.workspace && ticket.workspace == account.intendedWorkspaceKey &&
            ticket.generation == account.generation && openingOwner() == ticket.generation &&
            ticket.canvas == library.canvasID && ticket.book == book.id && ticket.directory == book.directory &&
            ticket.book == library.current.id && ticket.directory == library.current.directory &&
            board.ready && !board.typingOnCanvas && !showLibrary && panel == nil && sharing == nil &&
            !showSettings && !reading && !showQuestions && !pickingPhoto &&
            !rename && !filesOpen && graphLaunch == nil &&
            fileImportSelection == nil && ticket.surface == notebookPDFExportSurface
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

    var questionPlaybackScope: QuestionPlaybackScope? {
        guard let generation = openingOwner(), generation == account.generation,
              library.workspace == account.intendedWorkspaceKey, UIApplication.shared.isProtectedDataAvailable,
              library.books.contains(where: { $0.id == book.id && $0.directory == book.directory && !$0.archived })
        else { return nil }
        return .init(book: book.id, directory: book.directory, workspace: library.workspace,
                     generation: generation, canvas: openingCanvasID, editor: openingToken)
    }

    // Opening a notebook and dismissing the source question are not competing
    // intents. Deliberately keep them separate from opening anything else.
    private var questionPlaybackCovered: Bool {
        panel != nil || fileImportSelection != nil || reading || showSettings || tutorVisible ||
            pickingPhoto || rename || busy || graphLaunch != nil || staged != nil || importedPDFChoice != nil ||
            pendingPDFPages != nil || sheetInPlace != nil || sharing != nil || filesOpen ||
            board.voice.expanded || board.voice.settings || !board.voice.error.isEmpty ||
            board.issue != nil || library.problem != nil || access.request != nil ||
            notebookPDFExport != nil || board.palette || board.pencilMenu != nil
    }

    var acceptsQuestionPlayback: Bool {
        board.ready && !editorBusy && !showLibrary && !questionPlaybackCovered && questionPlaybackScope != nil &&
            !board.inkBusy && !board.committingNotebookEdit && !board.voice.locked
    }

    func abandonQuestionPlayback() {
        questionPlaybackDeparture = nil
        board.voice.cancelQuestionPlayback()
        // A retiring desk may still receive a lifecycle callback after the
        // new book gets its ticket. Never clear the newer desk's route.
        if let scope = destination?.questionPlayback?.scope, scope.book == book.id && scope.directory == book.directory &&
            scope.canvas == openingCanvasID && scope.editor == openingToken { destination = nil }
    }

    var canBeginQuestionPlaybackCover: Bool {
        // The Boolean binding can clear before the native dismissal callback.
        !showQuestions && questionPlaybackCover == nil
    }

    func beginQuestionPlaybackCover() -> Bool {
        guard canBeginQuestionPlaybackCover else { return false }
        abandonQuestionPlayback()
        questionPlaybackCover = UUID()
        return true
    }

    private func stageQuestionPlayback(_ item: Notebook, _ target: Destination, card: UUID, cover: UUID?) {
        guard let cover, cover == questionPlaybackCover, showQuestions else { return }
        abandonQuestionPlayback()
        guard phase == .active, let owner = questionPlaybackScope,
              library.books.contains(where: { $0.id == item.id && $0.directory == item.directory && !$0.archived }),
              item.directory == owner.directory else { return }
        guard let files = try? item.store.journalFiles() else {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
            return
        }
        let sameLoaded = item.id == book.id && board.ready
        let liveSource = sameLoaded ? QuestionPlaybackLiveSource.capture(target, board: board) : nil
        if sameLoaded && target.pageCoordinates && liveSource == nil {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
            return
        }
        questionPlaybackDeparture = .init(notebook: item, destination: target, card: card, cover: cover,
                                          witness: .init(scope: owner, target: .init(target, in: item),
                                                         files: files, liveSource: liveSource))
    }

    private func finishQuestionDismissal(cover: UUID?) {
        guard let cover, cover == questionPlaybackCover else { return }
        questionPlaybackCover = nil
        questionSeed = nil
        questionResume = nil
        guard let departure = questionPlaybackDeparture, departure.cover == cover else { return }
        questionPlaybackDeparture = nil
        guard phase == .active, !questionPlaybackCovered, questionPlaybackScope == departure.witness.scope else { return }
        openResult(departure.notebook, departure.destination, questionPlayback: departure.witness) {
            studyReturn = .question(departure.card)
        }
    }

    var acceptsPDFPageInsertion: Bool {
        phase == .active && panel == nil && !reading && !showSettings && !showQuestions && !pickingPhoto &&
            !filesOpen && !tutorVisible && graphLaunch == nil && sheetInPlace == nil &&
            !rename && sharing == nil && !board.palette && board.pencilMenu == nil
    }

    var editorBusy: Bool {
        showQuestions || panel != nil || fileImportSelection != nil || reading || showSettings || tutorVisible || pickingPhoto || rename || busy ||
        graphLaunch != nil || staged != nil || importedPDFChoice != nil || pendingPDFPages != nil ||
        sheetInPlace != nil || board.typingOnCanvas || sharing != nil || filesOpen ||
        account.workspaceLocked || phase != .active || board.openingReadOnly
    }

    var tutorCanvasScope: TutorCanvasShortcutScope {
        .init(generation: account.generation, workspace: library.workspace, book: library.current.id, canvas: library.canvasID)
    }

    var permitsCollapsedTutorToolKeys: Bool {
        guard tutorVisible, tutorCollapsed, library.current.id == book.id else { return false }
        // Keep editorBusy (system navigation and workspace switching) unchanged. These
        // are only local instrument keys, never paste, delete, Return or a notebook switch.
        let safe = phase == .active && !account.workspaceLocked && !showLibrary && !showQuestions &&
            panel == nil && fileImportSelection == nil && !reading && !showSettings && !pickingPhoto && !rename && !busy &&
            graphLaunch == nil && staged == nil && importedPDFChoice == nil && pendingPDFPages == nil && sheetInPlace == nil && sharing == nil &&
            !filesOpen && board.ready && !board.typingOnCanvas && !board.isFocused && !board.inkBusy && !board.voice.locked &&
            !board.voice.settings && !board.voice.expanded && board.voice.error.isEmpty &&
            board.status == .saved && board.issue == nil && library.problem == nil && board.selected == nil &&
            board.inkSelection == nil && !board.hasLassoLabels && board.pencilMenu == nil && !board.palette
        return TutorCanvasShortcutScope.permits(tutorCanvasScope, collapsedAt: tutorCollapsedAt, idleAt: tutorIdleAt, canvasSafe: safe)
    }

    // Launch and browse the shelf without asking UIKit to load the current
    // notebook. Once used, retain the desk to preserve scroll/undo/search state.
    private var wantsDesk: Bool { !account.workspaceLocked && (!showLibrary || showSettings) }
    var canLeaveDesk: Bool { board.canLeaveWithoutLoading || board.canLeaveAfterLoad }

    var inlineSheetOwnerGeneration: UInt64? {
        guard phase == .active, UIApplication.shared.isProtectedDataAvailable, !showLibrary,
              !showSettings, !showQuestions, !reading, graphLaunch == nil,
              library.workspace == account.intendedWorkspaceKey, board.ready, !board.openingReadOnly
        else { return nil }
        return openingOwner()
    }

    private var permitsPendingShelfReturn: Bool {
        phase == .active && UIApplication.shared.isProtectedDataAvailable && openingOwner() != nil && !showLibrary &&
            panel == nil && !reading && !showSettings && !showQuestions && !tutorVisible &&
            !pickingPhoto && !rename && !busy && !filesOpen && sharing == nil && graphLaunch == nil && sheetInPlace == nil &&
            fileImportSelection == nil && fileImportJob == nil && !importPickerDismissing &&
            staged == nil && importedPDFChoice == nil && pendingPDFPages == nil && backupTicket == nil && backupJob == nil &&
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
            #if DEBUG && targetEnvironment(simulator)
            .task(id: board.openingReadOnly) {
                if board.openingReadOnly, let fixture = OpeningUITestFixture.active, fixture.holdA,
                   fixture.matches(book.store, book: fixture.a) {
                    openingFixtureHeld = await PagedOpening.Loader.shared.testFixtureHasHeldResult(book.store)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !showLibrary && (openingFixtureReturned || (board.openingReadOnly && openingFixtureHeld)) {
                    let phase = openingFixtureReturned ? "returned" : "held"
                    Text(verbatim: phase)
                        .font(.system(size: 1))
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier("opening-fixture-" + phase)
                        .allowsHitTesting(false)
                }
            }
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

    private var deskWithSheets: some View {
        let cover = questionPlaybackCover
        return deskWithOverlays
            .sheet(item: $panel, onDismiss: panelDidDismiss) { sheet($0) }
            .task(id: pendingPDFPages?.selection.id) {
                guard let nonce = pendingPDFPages?.selection.id, let deadline = pendingPDFPages?.expiresAt else { return }
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                guard !Task.isCancelled else { return }
                expirePDFPageInsertion(nonce)
            }
            .onChange(of: account.generation) { _, _ in
                abandonQuestionPlayback()
                board.cancelOpeningWindow()
                board.viewIfLoaded?.setNeedsLayout()
                cancelFileBackup()
                cancelNotebookPDFExport()
                discardPendingPDFPages()
                closeUnownedReader()
            }
            .onChange(of: library.canvasID) { _, _ in
                abandonQuestionPlayback()
                discardPendingPDFPages()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$workspace) { workspace in cancelDeskFileImport(keepingWorkspace: workspace) }
            .onChange(of: library.workspace) { _, _ in
                abandonQuestionPlayback()
                closeUnownedReader()
            }
            .onChange(of: library.workspaceIsReadable) { _, readable in
                closeUnownedReader()
                if !readable { abandonQuestionPlayback(); cancelNotebookPDFExport() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
                            .receive(on: RunLoop.main)) { _ in
                abandonQuestionPlayback()
                cancelNotebookPDFExport()
            }
            .onReceive(library.$current) { current in
                if current.id != book.id || current.directory != book.directory {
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
                    liveNavigation = nil
                    abandonQuestionPlayback()
                    board.finishCanvasText()
                    cancelFileBackup()
                    cancelNotebookPDFExport()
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
                    readerTicket = nil
                    reading = false
                    showSettings = false
                    sharing = nil
                    pickingPhoto = false
                    photo = nil
                }
            }
            .fullScreenCover(isPresented: $showQuestions, onDismiss: { finishQuestionDismissal(cover: cover) }) {
                QuestionBoard(library: library, account: account, seed: questionSeed, resume: questionResume,
                              locate: { item, target, card in
                    tutorVisible = false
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

    private var deskWithDialogs: some View {
        deskWithSheets
            .confirmationDialog("结束当前录音再打开？", isPresented: Binding(
                get: { liveNavigation != nil }, set: { if !$0 { liveNavigation = nil } }
            ), titleVisibility: .visible, presenting: liveNavigation) { request in
                Button("结束录音并打开") { finishRecordingAndNavigate(request) }
                Button("继续录音", role: .cancel) {}
            } message: { _ in Text("继续录音会留在当前笔记，不会切断本次录音。") }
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
                    liveNavigation = nil
                    abandonQuestionPlayback()
                    cancelNotebookPDFExport()
                    board.finishCanvasText(); board.voice.interrupt(); board.inkAssist.cancel(); board.saveForInactivity()
                }
                if next == .background, !account.workspaceLocked, access.ready { OfflineMaintenance.schedule(library.workspace) }
            }
            .onChange(of: phase == .active && !showQuestions && !showLibrary && !showSettings && !reading && !account.workspaceLocked,
                      initial: true) { _, visible in
                board.meter.setActive(visible)
            }
            .onChange(of: board.savedContentRevision) { _, _ in
                #if DEBUG && targetEnvironment(simulator)
                if let fixture = OpeningUITestFixture.active, fixture.holdA,
                   fixture.matches(book.store, book: fixture.b), board.status == .saved,
                   openingOwner() != nil, !showLibrary {
                    Task {
                        if await PagedOpening.Loader.shared.releaseFixtureAfterSaving(book.store) {
                            openingFixtureReturned = true
                        }
                    }
                }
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
            .onChange(of: book.name) { _, _ in bindSync() }
            .onChange(of: staged?.id) { _, _ in placementPoint = nil }
            .onChange(of: notebookPDFExport.map { ownsNotebookPDFExport($0.ticket) }) { _, owns in
                if owns == false, let export = notebookPDFExport, !ownsNotebookPDFExport(export.ticket) {
                    cancelNotebookPDFExport()
                }
            }
            .onChange(of: panel != nil || showSettings || tutorVisible || showQuestions || showLibrary || filesOpen || reading || graphLaunch != nil || board.palette) { _, covered in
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
        guard board.canHandleQueuedOpen, library.current.id == book.id, library.current.directory == book.directory else { return }
        if let destination {
            if let review = destination.questionPlayback {
                if !board.ready || questionPlaybackScope != review.scope {
                    self.destination = nil
                } else if acceptsQuestionPlayback {
                    self.destination = nil
                    guard review.stillAddresses(destination.value, notebook: book, board: board) else {
                        board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。")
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
            liveNavigation = nil
            board.finishCanvasText()
            board.voice.leave()
            cancelFileBackup()
            cancelNotebookPDFExport()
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
        .background { if notebookPDFExport == nil && !showLibrary && panel == nil && !reading && !showSettings &&
            graphLaunch == nil && !board.typingOnCanvas && sheetInPlace == nil && !tutorVisible && !account.workspaceLocked {
            deskShortcuts
        } }
        .background { if notebookPDFExport == nil && permitsCollapsedTutorToolKeys { collapsedToolShortcuts } }
        .statusBarHidden(true)
        // The asynchronous export keeps the same desk ownership as the old
        // synchronous action. Only its progress and cancellation remain active.
        .disabled(notebookPDFExport != nil)
        .allowsHitTesting(notebookPDFExport == nil)
        .accessibilityHidden(notebookPDFExport != nil)
        .overlay {
            if let export = notebookPDFExport {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView("正在生成整本 PDF…", value: Double(export.completed), total: Double(export.total))
                        .accessibilityIdentifier("notebook-pdf-preparing")
                    Button(role: .cancel, action: cancelNotebookPDFExport) {
                        Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("notebook-pdf-cancel")
                }
                .padding(20)
                .frame(maxWidth: 350)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .padding(.horizontal, 20)
                .accessibilityElement(children: .contain)
            } else if busy && pendingPDFPages == nil {
                ProgressView("正在处理…").padding(20).deskMaterial()
            }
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
