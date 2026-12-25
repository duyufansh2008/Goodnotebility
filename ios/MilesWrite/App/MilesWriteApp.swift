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
            KeyboardBaselineRoot(content: SingleEditor {
                mainDesk
                    .modifier(ShelfNavigationHost(workspace: library.workspace, generation: account.generation, locked: account.workspaceLocked, showsShelf: showLibrary))
            })
        }
        WindowGroup("PDF 参考窗口", id: "pdf-reference", for: UUID.self) { ticket in
            ReferenceWindow(ticket: ticket.wrappedValue, library: library, account: account)
        }
        WindowGroup("笔记对照", id: NotebookReferenceRoute.group, for: NotebookReferenceRoute.self) { route in
            NotebookReferenceWindow(route: route.wrappedValue, library: library, account: account)
        }
    }
}

// Dedicated simulator fixture on this diagnostic branch. An ordinary field in
// its own scene, before the editor, shortcuts, keyboard commands or a sheet.
private struct KeyboardBaselineRoot<Content: View>: View {
    let content: Content
    @State private var value = ""
    @State private var count = 0

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["MW_UI_BASELINE_RETURN"] == "1",
           OpeningUITestFixture.active?.holdA == true {
            VStack {
                TextField("页码", text: $value)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("baseline-field")
                    .onSubmit { count += 1 }
                Text(String(count)).accessibilityIdentifier("baseline-count")
            }.frame(width: 260)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
