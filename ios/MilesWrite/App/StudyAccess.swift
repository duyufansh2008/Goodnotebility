import AppIntents
import CoreSpotlight
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit
import VisionKit

/// The default index is used only to remove this app's legacy Spotlight items.
@MainActor
final class StudySpotlightProtection {
    static let indexName = "bar.miles.MilesWrite.recent.protected"
    static let protectedDomain = "bar.miles.MilesWrite.recent.protected"
    private static let legacyDomain = "bar.miles.MilesWrite.recent"

    private var journaledLegacyCleanup = false

    static func owns(workspace: String, generation: UInt64, currentWorkspace: String,
                     intendedWorkspace: String, currentGeneration: UInt64) -> Bool {
        workspace == currentWorkspace && workspace == intendedWorkspace && generation == currentGeneration
    }

    static func titles(in notebooks: [Notebook]) -> [StudyAccess.Item] {
        notebooks.filter { !$0.archived }.map { StudyAccess.Item(id: $0.id, title: $0.name) }
    }

    static func incrementalTitles(changed id: UUID, in notebooks: [Notebook],
                                  allowed: Set<String>) -> [StudyAccess.Item]? {
        guard let book = notebooks.first(where: { $0.id == id && !$0.archived }),
              allowed.contains(StudyAccess.contentKey(book)) else { return nil }
        return titles(in: notebooks)
    }

    static func generationOnly(previous: UInt64, current: UInt64, inputsChanged: Bool) -> Bool {
        previous != current && !inputsChanged
    }

    func index<Index>(_ make: (String, FileProtectionType) -> Index) -> Index {
        make(Self.indexName, .complete)
    }

    // Calls are serialized by StudyAccess. Repeat on each process launch so an
    // older installed version cannot leave unprotected entries after an upgrade.
    func prepareWrite(removingLegacy remove: @MainActor ([String]) async throws -> Void) async throws {
        try Task.checkCancellation()
        if !journaledLegacyCleanup {
            // CoreSpotlight acknowledges the deletion request, not physical removal.
            try await remove([Self.legacyDomain])
            journaledLegacyCleanup = true
        }
        try Task.checkCancellation()
    }
}

@MainActor
final class StudyAccess: ObservableObject {
    static let shared = StudyAccess()
    static let handoff = "bar.miles.MilesWrite.continue"
    static let group = "group.bar.miles.MilesWrite"
    enum Action {
        case create(String), search(String), open(UUID), resume(String, CGPoint), library, openCurrent, questions, scan
        case openShortcut(UUID)
        case spotlightItem(SpotlightLink)
        case spotlightSearch(text: String, workspace: String)

        var fromSpotlight: Bool {
            switch self {
            case .spotlightItem, .spotlightSearch: return true
            default: return false
            }
        }
    }
    /// Public system results outlive both the active scene and its signed-in workspace.
    /// Never resolve a legacy bare UUID against a different user's restored library.
    struct SpotlightLink: Equatable {
        let owner: String
        let bookID: UUID
        var identifier: String { "board-v2." + owner + "." + bookID.uuidString }

        static func ownerKey(_ workspace: String) -> String {
            SearchStore.hash(Data(("spotlight-v2:" + workspace).utf8))
        }

        init(owner: String, bookID: UUID) { self.owner = owner; self.bookID = bookID }

        init?(identifier: String) {
            // "board-v2." + 64 lowercase SHA-256 digits + "." + canonical UUID.
            guard identifier.utf8.count == 110 else { return nil }
            let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "board-v2", parts[1].utf8.count == 64,
                  parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let id = UUID(uuidString: String(parts[2])) else { return nil }
            self.init(owner: String(parts[1]), bookID: id)
        }

        func resolve(in books: [Notebook], workspace: String, enabled: Bool, locked: Bool) -> Notebook? {
            guard enabled, !locked, owner == Self.ownerKey(workspace) else { return nil }
            return books.first { $0.id == bookID && !$0.archived }
        }
    }

    /// In-memory, single-use receipt for a successful *notebook* open. The item
    /// identifier contains no search phrase, text, page number or anchor.
    struct SpotlightLanding: Equatable {
        let id = UUID()
        let link: SpotlightLink
        let workspace: String, canvas: String
        let generation: UInt64

        func matches(_ book: Notebook, workspace: String, canvas: String, generation: UInt64,
                     enabled: Bool, locked: Bool) -> Bool {
            enabled && !locked && !book.archived && self.workspace == workspace && self.canvas == canvas &&
                self.generation == generation && link.bookID == book.id
        }
    }

    @Published private(set) var spotlightLanding: SpotlightLanding?

    func rememberOpenedSpotlightItem(_ link: SpotlightLink, workspace: String, canvas: String, generation: UInt64) {
        guard ready, requestWorkspace == workspace, link.owner == SpotlightLink.ownerKey(workspace) else { return }
        spotlightLanding = SpotlightLanding(link: link, workspace: workspace, canvas: canvas, generation: generation)
    }

    func clearLanding(_ id: UUID? = nil) {
        guard let current = spotlightLanding, id == nil || id == current.id else { return }
        spotlightLanding = nil
    }

    static func continuationText(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(96))
    }

    struct Request: Identifiable {
        let id = UUID()
        let action: Action
    }
    @Published private var requests: [Request] = []
    @Published private(set) var ready = false
    private var requestWorkspace: String?
    @Published private var waitingForSave: UUID?
    private var indexing: Task<Void, Never>?
    private let spotlightProtection = StudySpotlightProtection()

    var request: Request? { requests.first }

    func send(_ action: Action) {
        clearLanding()
        requests.append(Request(action: action))
    }

    func updateRequestWorkspace(_ workspace: String) {
        if let previous = requestWorkspace, previous != workspace {
            clearLanding()
            requests.removeAll()
            waitingForSave = nil
        }
        requestWorkspace = workspace
    }

    func activateRequests(in workspace: String) {
        updateRequestWorkspace(workspace)
        ready = true
    }

    /// The save may fail or the active workspace may change. Only acknowledge
    /// the same pending request after a successful save and a final scope check.
    func canDispatchRequest(id: UUID, workspace: String, boardSaved: Bool) -> Bool {
        ready && requestWorkspace == workspace && request?.id == id &&
        (waitingForSave != id || boardSaved)
    }

    func dispatchRequest(id: UUID, workspace: String, boardSaved: Bool,
                         save: () -> Bool, route: (Action) -> Void) {
        guard canDispatchRequest(id: id, workspace: workspace, boardSaved: boardSaved),
              let pending = request else { return }
        let saved = save()
        guard requestWorkspace == workspace, request?.id == id else { return }
        guard saved else {
            // Wait for the existing save retry (or a successful autosave),
            // without repeatedly presenting the disk error on every redraw.
            waitingForSave = id
            return
        }
        // Dequeue just before the synchronous route: some actions replace the
        // editor or present a sheet while they run.
        waitingForSave = nil
        requests.removeFirst()
        route(pending.action)
    }

    struct Item: Codable, Equatable {
        let id: UUID
        let title: String
    }

    private struct RecentReceipt {
        let file: URL
        let workspace: String
        let rows: [Item]
        let data: Data

        // Only the app writes this optional, protected projection. Do not read an
        // unbounded, replaced or unprotected file to avoid a write of three titles.
        func matches(file candidate: URL, workspace scope: String, rows desired: [Item],
                     attributesAt: (String) throws -> [FileAttributeKey: Any]) -> Bool {
            guard file == candidate, workspace.utf8.elementsEqual(scope.utf8),
                  rows.elementsEqual(desired, by: { $0.id == $1.id && $0.title.utf8.elementsEqual($1.title.utf8) })
            else { return false }
            let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return false }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  info.st_size == Int64(data.count),
                  let attributes = try? attributesAt(file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == UInt64(info.st_ino),
                  (attributes[.protectionKey] as? FileProtectionType) == .complete ||
                    (attributes[.protectionKey] as? String) == FileProtectionType.complete.rawValue,
                  let bytes = try? handle.read(upToCount: data.count + 1), bytes == data
            else { return false }
            // Check the pathname still denotes the protected inode we just read.
            var current = stat()
            return lstat(file.path, &current) == 0 && current.st_dev == info.st_dev &&
                current.st_ino == info.st_ino && current.st_size == info.st_size
        }
    }
    private var recentReceipt: RecentReceipt?

    func publishRecent(_ books: [Item], enabled: Bool, workspace: String, file: URL?,
                       allowReuse: Bool,
                       attributesAt: (String) throws -> [FileAttributeKey: Any] = FileManager.default.attributesOfItem(atPath:),
                       reload: () -> Void) {
        guard let file else { recentReceipt = nil; return }
        guard enabled, !books.isEmpty else {
            recentReceipt = nil
            try? FileManager.default.removeItem(at: file)
            reload()
            return
        }
        let rows = Array(books.prefix(3))
        if allowReuse, recentReceipt?.matches(file: file, workspace: workspace, rows: rows, attributesAt: attributesAt) == true { return }
        recentReceipt = nil
        do {
            let data = try JSONEncoder().encode(rows)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            // Oversized or imported titles retain the original publication path.
            if data.count <= 16 * 1024 {
                recentReceipt = RecentReceipt(file: file, workspace: workspace, rows: rows, data: data)
            }
        } catch { try? FileManager.default.removeItem(at: file) }
        reload()
    }

    @Published var contentKeys = Set(UserDefaults.standard.stringArray(forKey: "studyContentKeys") ?? []) {
        didSet { UserDefaults.standard.set(Array(contentKeys), forKey: "studyContentKeys") }
    }
    static func contentKey(_ book: Notebook) -> String { InkOptions.scope(book) + "." + book.id.uuidString }
    private var lastWorkspace: String?
    private var published = [UUID: String]()
    private var generation = 0
    private var permissionRevision = 0
    private var exposedKeys = Set<String>()
    private var exposedHandwriting = false

    func update(_ books: [Item], spotlight: Bool, widget: Bool, workspace: String,
                notebooks: [Notebook], spotlightAuthority: @escaping @MainActor ([Item]?) -> Bool,
                changed: UUID? = nil, allowWidgetReuse: Bool = false, spotlightOnly: Bool = false) {
        if changed == nil && !spotlightOnly {
            let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group)
            publishRecent(books, enabled: widget, workspace: workspace, file: root?.appending(path: "Recent.json"),
                          allowReuse: allowWidgetReuse) { WidgetCenter.shared.reloadTimelines(ofKind: "StudyWidget") }
        }
        // Serialize writes, including an in-flight publish when switching accounts.
        // A cancelled batch invalidates our in-memory diff before another publish.
        let previous = indexing
        if changed == nil {
            previous?.cancel()
            permissionRevision += 1
        }
        // This transition can happen while another request waits for an editor save.
        // Discard it even if the user unlocks or re-enables Spotlight before that save.
        if (!spotlight || (ready && books.isEmpty)), requests.contains(where: { $0.action.fromSpotlight }) {
            requests.removeAll { $0.action.fromSpotlight }
            if let waitingForSave, !requests.contains(where: { $0.id == waitingForSave }) {
                self.waitingForSave = nil
            }
        }
        if !spotlight || (ready && books.isEmpty) { clearLanding() }
        let authorization = permissionRevision
        generation += 1
        let token = generation
        let selected = contentKeys
        let includeHandwriting = InkOptions.enabled
        let owner = SpotlightLink.ownerKey(workspace)
        indexing = Task {
            await previous?.value
            defer { if self.generation == token { self.indexing = nil } }
            guard !Task.isCancelled, authorization == self.permissionRevision else { return }
            @MainActor func makeProtectedIndex() -> CSSearchableIndex {
                spotlightProtection.index { name, protection in
                    CSSearchableIndex(name: name, protectionClass: protection)
                }
            }
            var activeIndex: CSSearchableIndex?
            let domain = StudySpotlightProtection.protectedDomain
            @MainActor func checkPublication(_ titles: [Item]? = nil) throws {
                try Task.checkCancellation()
                guard authorization == self.permissionRevision,
                      self.contentKeys == selected, InkOptions.enabled == includeHandwriting,
                      spotlightAuthority(titles) else { throw CancellationError() }
            }
            do {
                try await spotlightProtection.prepareWrite { domains in
                    try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: domains)
                }
                guard authorization == self.permissionRevision else { return }
                let index = makeProtectedIndex()
                activeIndex = index
                let requestedPublication = spotlight && !books.isEmpty && spotlightAuthority(nil)
                let reset = lastWorkspace != workspace || !requestedPublication ||
                    !exposedKeys.isSubset(of: selected) || (exposedHandwriting && !includeHandwriting)
                if reset {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [domain])
                    try Task.checkCancellation()
                    guard authorization == self.permissionRevision else { return }
                    published.removeAll()
                    lastWorkspace = workspace
                    exposedKeys.removeAll()
                    exposedHandwriting = false
                }
                guard requestedPublication else { return }
                try checkPublication()
                let ids = Set(books.map(\.id))
                let stale = published.keys.filter { !ids.contains($0) }
                if !stale.isEmpty {
                    try await index.deleteSearchableItems(withIdentifiers: stale.map { SpotlightLink(owner: owner, bookID: $0).identifier })
                    try Task.checkCancellation()
                    guard authorization == self.permissionRevision else { return }
                    for id in stale { published[id] = nil }
                }
                let byID = Dictionary(uniqueKeysWithValues: notebooks.map { ($0.id, $0) })
                var records = [CSSearchableItem]()
                var updates = [UUID: String]()
                for book in books {
                    try checkPublication()
                    guard changed == nil || reset || changed == book.id else { continue }
                    var text = ""
                    if let notebook = byID[book.id], selected.contains(Self.contentKey(notebook)) {
                        text = await BoardSearchIndex.shared.spotlightText(notebook, includeHandwriting: includeHandwriting)
                        try checkPublication()
                    }
                    let digest = SearchStore.hash(Data((book.title + "\0" + text).utf8))
                    guard published[book.id] != digest else { continue }
                    updates[book.id] = digest
                    // Donate a textual search projection, not a shareable notebook file or URL.
                    // title/textContent are the system semantic-index inputs on supported devices.
                    let attributes = CSSearchableItemAttributeSet(contentType: UTType.plainText)
                    attributes.title = book.title
                    attributes.displayName = book.title
                    attributes.textContent = text.isEmpty ? nil : text
                    attributes.keywords = book.title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .prefix(12).map(String.init)
                    let link = SpotlightLink(owner: owner, bookID: book.id)
                    records.append(CSSearchableItem(uniqueIdentifier: link.identifier, domainIdentifier: domain,
                                                    attributeSet: attributes))
                }
                // A title can be renamed or archived while an excerpt is loading,
                // before SwiftUI starts the next serialized update.
                try checkPublication(books)
                if !records.isEmpty { try await index.indexSearchableItems(records) }
                try checkPublication(books)
                exposedKeys = selected
                exposedHandwriting = includeHandwriting
                published.merge(updates) { _, value in value }
            } catch {
                lastWorkspace = nil
                published.removeAll()
                // Attempt protected-domain revocation even when the legacy request failed.
                // No failure path indexes data on either service.
                if !Task.isCancelled {
                    try? await (activeIndex ?? makeProtectedIndex()).deleteSearchableItems(withDomainIdentifiers: [domain])
                }
            }
        }
    }
}

struct ScanStudyHandout: AppIntent {
    static var title: LocalizedStringResource { "扫描讲义到当前画板" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.scan)
        return .result()
    }
}

struct NewStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "新建画板" }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "画板名称") var name: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.create(String((name ?? "").prefix(100))))
        return .result()
    }
}

struct FindStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "搜索画板" }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "关键词") var keyword: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.search(String((keyword ?? "").prefix(96))))
        return .result()
    }
}

struct OpenStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "打开最近画板" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.openCurrent)
        return .result()
    }
}

struct ReviewStudyQuestions: AppIntent {
    static var title: LocalizedStringResource { "打开题目本" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.questions)
        return .result()
    }
}

struct StudyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ScanStudyHandout(), phrases: ["用\(.applicationName)扫描讲义"], shortTitle: "扫描讲义", systemImageName: "doc.viewfinder")
        AppShortcut(intent: ReviewStudyQuestions(), phrases: ["在\(.applicationName)复习题目"], shortTitle: "打开题目本", systemImageName: "rectangle.stack")
        AppShortcut(intent: NewStudyBoard(), phrases: ["在\(.applicationName)新建画板"], shortTitle: "新建画板", systemImageName: "square.and.pencil")
        AppShortcut(intent: FindStudyBoard(), phrases: ["在\(.applicationName)搜索画板"], shortTitle: "搜索画板", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenStudyBoard(), phrases: ["用\(.applicationName)继续书写"], shortTitle: "继续书写", systemImageName: "book.closed")
        AppShortcut(intent: OpenChosenStudyBoard(), phrases: ["在\(.applicationName)打开指定画板"], shortTitle: "打开指定画板", systemImageName: "book")
    }
}

struct SystemPreferences: View {
    let book: Notebook
    @ObservedObject private var access = StudyAccess.shared
    @AppStorage("studySpotlight") private var spotlight = false
    @AppStorage("studyRecent") private var recent = false
    @AppStorage("studyHandoff") private var handoff = false
    var body: some View {
        Toggle("在 Spotlight 搜索画板标题", isOn: $spotlight)
        if spotlight {
            let key = StudyAccess.contentKey(book)
            Toggle("允许 Spotlight 搜索本画板正文", isOn: Binding(get: {
                access.contentKeys.contains(key)
            }, set: { enabled in
                if enabled { access.contentKeys.insert(key) } else { access.contentKeys.remove(key) }
            }))
            Text("点按系统搜索结果会打开整本笔记。要找具体位置，可在打开后点「在本笔记中查找」。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("仅将本画板的部分文字和已识别笔迹加入系统搜索，不含录音。系统搜索可能显示这些内容。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("小组件显示最近画板标题", isOn: $recent)
        if recent && FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: StudyAccess.group) == nil {
            Text("当前签名未启用共享容器，小组件只能打开画板库。").font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("接力打开已同步的画板", isOn: $handoff)
        Text("接力只传递画板标识和查看位置。两台设备需先同步同一画板。")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct StudyIndexing: ViewModifier {
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @ObservedObject var access = StudyAccess.shared
    @AppStorage("studySpotlight") private var spotlight = false
    @AppStorage("studyRecent") private var recent = false
    @AppStorage("localOCR") private var ink = false
    @AppStorage("imageOCR") private var images = false
    private struct IndexInputs: Equatable {
        let workspace: String
        let content: Set<String>
        let ink, images: Bool
        let titles: [StudyAccess.Item]
        let spotlight: Bool
        let widget: Bool
    }

    private struct StateKey: Equatable {
        let inputs: IndexInputs
        let generation: UInt64
    }

    private func spotlightAuthority(workspace: String, generation: UInt64) -> @MainActor ([StudyAccess.Item]?) -> Bool {
        { [weak access, weak account, weak library] expectedTitles in
            guard let access, let account, let library, access.ready, !account.workspaceLocked,
                  library.workspaceIsReadable, UIApplication.shared.isProtectedDataAvailable,
                  UserDefaults.standard.bool(forKey: "studySpotlight"),
                  StudySpotlightProtection.owns(workspace: workspace, generation: generation,
                                               currentWorkspace: library.workspace,
                                               intendedWorkspace: account.intendedWorkspaceKey,
                                               currentGeneration: account.generation) else { return false }
            guard let expectedTitles else { return true }
            return StudySpotlightProtection.titles(in: library.books) == expectedTitles
        }
    }

    @MainActor private func refresh(spotlightOnly: Bool, allowWidgetReuse: Bool = false) {
        let workspace = library.workspace, generation = account.generation, notebooks = library.books
        let optedIntoSpotlight = spotlight, optedIntoWidget = recent
        let enabled = access.ready && !account.workspaceLocked &&
            (optedIntoSpotlight || (!spotlightOnly && optedIntoWidget))
        let titles = enabled ? StudySpotlightProtection.titles(in: notebooks) : []
        access.update(titles, spotlight: optedIntoSpotlight, widget: optedIntoWidget,
                      workspace: workspace, notebooks: notebooks,
                      spotlightAuthority: spotlightAuthority(workspace: workspace, generation: generation),
                      allowWidgetReuse: allowWidgetReuse, spotlightOnly: spotlightOnly)
    }

    func body(content: Content) -> some View {
        let enabled = access.ready && !account.workspaceLocked && (spotlight || recent)
        let titles = enabled ? StudySpotlightProtection.titles(in: library.books) : []
        let inputs = IndexInputs(workspace: library.workspace, content: access.contentKeys,
                                 ink: ink, images: images, titles: titles, spotlight: spotlight, widget: recent)
        let key = StateKey(inputs: inputs, generation: account.generation)
        content.onChange(of: key, initial: true) { old, value in
            // Initial delivery supplies the same pair. As before, republish then;
            // changes only to Spotlight's owner generation leave the widget alone.
            let spotlightOnly = StudySpotlightProtection.generationOnly(previous: old.generation,
                current: value.generation, inputsChanged: old.inputs != value.inputs)
            refresh(spotlightOnly: spotlightOnly, allowWidgetReuse: old != value)
        }.onReceive(NotificationCenter.default.publisher(for: .studyContentChanged).receive(on: RunLoop.main)) { event in
            // The notification has only a UUID and can arrive from an older render.
            // Derive both titles and source documents from one live workspace.
            let workspace = library.workspace, generation = account.generation, notebooks = library.books
            let authorize = spotlightAuthority(workspace: workspace, generation: generation)
            guard let id = event.object as? UUID, authorize(nil),
                  let titles = StudySpotlightProtection.incrementalTitles(changed: id, in: notebooks,
                                                                         allowed: access.contentKeys) else { return }
            access.update(titles, spotlight: true, widget: recent, workspace: workspace,
                          notebooks: notebooks, spotlightAuthority: authorize, changed: id, spotlightOnly: true)
        }.onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
                        .receive(on: RunLoop.main)) { _ in
            // Retry after device unlock even if permissions and notebook titles did not change.
            refresh(spotlightOnly: true)
        }
    }
}

extension WritingDesk {
    func systemActions<Content: View>(_ content: Content, busy: Bool) -> some View {
        content
            .overlay(alignment: .bottomLeading) {
                if let landing = access.spotlightLanding, !busy, !showLibrary, board.ready, searchOrigin == nil,
                   library.current.id == book.id, access.request == nil,
                   landing.matches(book, workspace: library.workspace, canvas: library.canvasID, generation: account.generation,
                                   enabled: spotlightTitles, locked: account.workspaceLocked) {
                    spotlightLookup(landing)
                        .padding(.leading, 16).padding(.bottom, 96)
                }
            }
            .onChange(of: library.canvasID, initial: true) { _, canvas in
                if let landing = access.spotlightLanding, landing.canvas != canvas { access.clearLanding(landing.id) }
            }
            .onChange(of: account.generation) { _, _ in access.clearLanding() }
            .onChange(of: account.workspaceLocked) { _, locked in if locked { access.clearLanding() } }
            .onChange(of: spotlightTitles) { _, enabled in if !enabled { access.clearLanding() } }
            .onChange(of: showLibrary) { _, showing in if showing { access.clearLanding() } }
            .onChange(of: busy) { _, busy in if busy { access.clearLanding() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in access.clearLanding() }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard spotlightTitles, !account.workspaceLocked,
                      let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let link = StudyAccess.SpotlightLink(identifier: value) else { return }
                access.send(.spotlightItem(link))
            }
            .onContinueUserActivity(CSQueryContinuationActionType) { activity in
                guard spotlightTitles, !account.workspaceLocked,
                      let value = activity.userInfo?[CSSearchQueryString] as? String,
                      let text = StudyAccess.continuationText(value) else { return }
                // Free text from Spotlight has no owner token. Bind to the observed workspace;
                // never replay it in another workspace after sign-in / cold-start restoration.
                access.send(.spotlightSearch(text: text, workspace: library.workspace))
            }
            .onContinueUserActivity(StudyAccess.handoff) { activity in
                guard useHandoff, let info = activity.userInfo, let remote = info["board"] as? String,
                      let x = info["x"] as? Double, let y = info["y"] as? Double, abs(x) < 1e8, abs(y) < 1e8 else { return }
                access.send(.resume(remote, CGPoint(x: x, y: y)))
            }
            .userActivity(StudyAccess.handoff, isActive: useHandoff && !showLibrary && !account.workspaceLocked && account.inAccountWorkspace && board.ready && board.status == .saved) { activity in
                guard let key = account.handoffKey(book.id) else { activity.isEligibleForHandoff = false; return }
                let center = board.boardCenter
                activity.isEligibleForSearch = false
                activity.isEligibleForHandoff = true
                activity.userInfo = ["board": key, "x": Double(center.x), "y": Double(center.y)]
                activity.requiredUserInfoKeys = ["board", "x", "y"]
            }
            .task(id: systemRequestKey(busy: busy)) { await dispatchSystemRequest() }
    }

    private func spotlightLookup(_ landing: StudyAccess.SpotlightLanding) -> some View {
        HStack(spacing: 4) {
            Button {
                guard access.spotlightLanding?.id == landing.id, !editorBusy, !showLibrary, board.ready,
                      library.current.id == book.id,
                      landing.matches(book, workspace: library.workspace, canvas: library.canvasID, generation: account.generation,
                                      enabled: spotlightTitles, locked: account.workspaceLocked),
                      landing.link.resolve(in: library.books, workspace: library.workspace,
                                           enabled: spotlightTitles, locked: account.workspaceLocked)?.id == book.id
                else { access.clearLanding(landing.id); return }
                access.clearLanding(landing.id)
                shortcutQuery = "" // An item selection carries no trustworthy search phrase.
                searchResume = nil
                panel = .searchCurrentBook
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已打开整本笔记").font(.caption).foregroundStyle(.secondary)
                    Label("在本笔记中查找", systemImage: "magnifyingglass")
                }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }.accessibilityIdentifier("spotlight-search-this-book")
            Button { access.clearLanding(landing.id) } label: {
                Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("关闭").accessibilityIdentifier("spotlight-dismiss-lookup")
        }
        .buttonStyle(.bordered).padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private struct SystemRequestKey: Equatable {
        let id: UUID
        let workspace: String
        let canvas: String
        // Restart after a successful background save, not immediately after a
        // failed save (which could otherwise keep retrying a full disk).
        let saved: Bool
    }

    private func systemRequestKey(busy: Bool) -> SystemRequestKey? {
        let workspace = library.workspace
        let saved = board.status == .saved
        guard access.ready, !busy, board.issue == nil, library.problem == nil, !board.voice.locked,
              canLeaveDesk, library.current.id == book.id, let request = access.request,
              access.canDispatchRequest(id: request.id, workspace: workspace, boardSaved: saved) else { return nil }
        if case .questions = request.action, !canBeginQuestionPlaybackCover { return nil }
        return SystemRequestKey(id: request.id, workspace: workspace, canvas: library.canvasID, saved: saved)
    }

    @MainActor
    private func dispatchSystemRequest() async {
        guard let pending = systemRequestKey(busy: editorBusy) else { return }
        // The trace and PencilKit delegate both contribute to inkBusy. Do not
        // rely on either alone, or on a fixed settling deadline. Only wait while
        // there is a usable request; changing scenes cancels the task.
        while board.inkBusy {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard !Task.isCancelled, systemRequestKey(busy: editorBusy) == pending else { return }
        }
        guard !Task.isCancelled, systemRequestKey(busy: editorBusy) == pending else { return }
        access.dispatchRequest(id: pending.id, workspace: pending.workspace, boardSaved: pending.saved, save: {
            saveCurrent()
        }, route: route)
    }

    private func startSearch(_ text: String) {
        searchResume = nil
        shortcutQuery = text
        showLibrary = false
        panel = .search
    }

    private func route(_ action: StudyAccess.Action) {
        switch action {
        case .create(let title):
            perform { try library.create(.notebook(), title: title.isEmpty ? Board.noteTitle() : title); showLibrary = false }
        case .search(let text):
            startSearch(text)
        case let .spotlightSearch(text, workspace):
            guard spotlightTitles, !account.workspaceLocked, workspace == library.workspace else { return }
            startSearch(text)
        case .spotlightItem(let link):
            guard let match = link.resolve(in: library.books, workspace: library.workspace,
                                           enabled: spotlightTitles, locked: account.workspaceLocked) else { return }
            perform {
                try library.open(match)
                showLibrary = false
                access.rememberOpenedSpotlightItem(link, workspace: library.workspace, canvas: library.canvasID,
                                                   generation: account.generation)
            }
        case .scan:
            guard VNDocumentCameraViewController.isSupported else {
                library.problem = String(localized: "此设备不支持文档扫描")
                return
            }
            showLibrary = false
            panel = .scanner
        case .library: showLibrary = true
        case .questions:
            guard beginQuestionPlaybackCover() else { return }
            showLibrary = false
            questionSeed = nil
            showQuestions = true
        case .openCurrent: showLibrary = false
        case .openShortcut(let handle):
            // A queued request can outlive a grant, an unlocked session or an
            // unarchived notebook. Resolve from this scene's current library.
            guard let match = NotebookShortcutAccess.shared.notebook(for: handle, library: library, account: account) else {
                library.problem = String(localized: "此快捷指令无法打开画板。请在当前空间重新选择已授权的画板。")
                return
            }
            perform { try library.open(match); showLibrary = false }
        case .open(let id):
            guard let match = library.books.first(where: { !$0.archived && $0.id == id }) else {
                library.problem = String(localized: "当前空间中找不到此画板。")
                return
            }
            perform { try library.open(match); showLibrary = false }
        case let .resume(remote, point):
            guard useHandoff, let match = library.books.first(where: { !$0.archived && account.handoffKey($0.id) == remote }) else {
                library.problem = String(localized: "请先在这台设备同步对应画板。")
                return
            }
            openResult(match, Destination(point: point, block: nil, page: nil))
        }
    }
}
