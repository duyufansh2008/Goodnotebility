import SwiftUI
import TipKit

@main
struct MilesWriteApp: App {
    @StateObject var library: Library
    @StateObject var account = CloudAccount()
    @StateObject var iCloudBackup = ICloudAutoBackup()
    @Environment(\.scenePhase) var scenePhase
    @State var target: NotebookDestination?
    @State var showLibrary = true
    @State var deskOpening = NotebookOpeningSession()

    @State var studyReturn: StudyReturn?

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if let seeded = SimulatorLaunch.libraryIfRequested() {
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
                LiveWindow(account:account,library:library) { mainDesk }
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
}
