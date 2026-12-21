import CoreSpotlight
import SwiftUI
import Darwin
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class StudyAccess: ObservableObject {
    static let shared = StudyAccess()
    static let domain = "bar.miles.MilesWrite.recent"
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
                notebooks: [Notebook], changed: UUID? = nil, allowWidgetReuse: Bool = false) {
        if changed == nil {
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
            let index = CSSearchableIndex.default()
            do {
                let reset = lastWorkspace != workspace || !spotlight || books.isEmpty ||
                    !exposedKeys.isSubset(of: selected) || (exposedHandwriting && !includeHandwriting)
                if reset {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
                    published.removeAll()
                    lastWorkspace = workspace
                    exposedKeys.removeAll()
                    exposedHandwriting = false
                }
                guard spotlight, !books.isEmpty else { return }
                let ids = Set(books.map(\.id))
                let stale = published.keys.filter { !ids.contains($0) }
                if !stale.isEmpty {
                    try await index.deleteSearchableItems(withIdentifiers: stale.map { SpotlightLink(owner: owner, bookID: $0).identifier })
                    for id in stale { published[id] = nil }
                }
                let byID = Dictionary(uniqueKeysWithValues: notebooks.map { ($0.id, $0) })
                var records = [CSSearchableItem]()
                var updates = [UUID: String]()
                for book in books {
                    try Task.checkCancellation()
                    guard authorization == self.permissionRevision else { return }
                    guard changed == nil || reset || changed == book.id else { continue }
                    var text = ""
                    if let notebook = byID[book.id], selected.contains(Self.contentKey(notebook)) {
                        text = await BoardSearchIndex.shared.spotlightText(notebook, includeHandwriting: includeHandwriting)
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
                    records.append(CSSearchableItem(uniqueIdentifier: link.identifier, domainIdentifier: Self.domain,
                                                    attributeSet: attributes))
                }
                try Task.checkCancellation()
                guard authorization == self.permissionRevision else { return }
                if !records.isEmpty { try await index.indexSearchableItems(records) }
                exposedKeys = selected
                exposedHandwriting = includeHandwriting
                published.merge(updates) { _, value in value }
            } catch {
                lastWorkspace = nil
                published.removeAll()
                if !Task.isCancelled { try? await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain]) }
            }
        }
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
    private struct StateKey: Equatable {
        let workspace: String
        let content: Set<String>
        let ink, images: Bool
        let titles: [StudyAccess.Item]
        let spotlight: Bool
        let widget: Bool
    }
    func body(content: Content) -> some View {
        let enabled = access.ready && !account.workspaceLocked && (spotlight || recent)
        let books = enabled ? library.books.filter { !$0.archived }.map {
            StudyAccess.Item(id: $0.id, title: $0.name)
        } : []
        let key = StateKey(workspace: library.workspace, content: access.contentKeys, ink: ink, images: images, titles: books, spotlight: spotlight, widget: recent)
        content.onChange(of: key, initial: true) { old, value in
            // SwiftUI supplies the same pair on initial delivery; first appearance
            // always republishes even if an earlier scene used this workspace.
            access.update(value.titles, spotlight: value.spotlight, widget: value.widget,
                          workspace: value.workspace, notebooks: library.books, allowWidgetReuse: old != value)
        }.onReceive(NotificationCenter.default.publisher(for: .studyContentChanged).receive(on: RunLoop.main)) { event in
            guard spotlight, enabled, let id = event.object as? UUID,
                  let book = library.books.first(where: { $0.id == id && !$0.archived }),
                  access.contentKeys.contains(StudyAccess.contentKey(book)) else { return }
            access.update(books, spotlight: spotlight, widget: recent, workspace: library.workspace,
                          notebooks: library.books, changed: id)
        }
    }
}
