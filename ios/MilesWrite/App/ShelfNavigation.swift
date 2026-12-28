import SwiftUI
import Observation

// Ephemeral and owned by one editor scene, not by a particular canvas or notebook.
// The desk observes neither the selected category nor scrolling in its body.
@MainActor @Observable
final class ShelfNavigation {
    // Before the initial account refresh there is no destination yet. Keep
    // only the URL in this scene, outside the replaceable notebook editor.
    var startupPDF: URL?

    struct Scope: Equatable {
        let workspace: String
        let generation: UInt64
    }

    struct RemovalReceipt: Equatable {
        let operation = UUID()
        let scope: Scope
        let directory: URL
        let notebook: UUID
        let filename: String

        func archivedItem(in books: [Notebook]) -> Notebook? {
            books.first { $0.archived && $0.id == notebook && $0.filename == filename && $0.directory == directory }
        }
    }

    // One operation in one editor scene. No names, notebook contents or
    // persistent permission; surviving a canvas recreation is intentional.
    private(set) var recentRemoval: RemovalReceipt?

    func recordRemoval(_ archived: Notebook, in scope: Scope) {
        guard owner == scope, archived.archived else { return }
        recentRemoval = RemovalReceipt(scope: scope, directory: archived.directory,
                                      notebook: archived.id, filename: archived.filename)
    }

    func discardRemoval() {
        if recentRemoval != nil { recentRemoval = nil }
    }

    func invalidateRemoval(ifMissingFrom books: [Notebook]) {
        if let recentRemoval, recentRemoval.archivedItem(in: books) == nil { discardRemoval() }
    }

    func archivedItem(for receipt: RemovalReceipt, in scope: Scope?, directory: URL, books: [Notebook]) -> Notebook? {
        guard recentRemoval == receipt, owner == scope, scope == receipt.scope,
              directory == receipt.directory else { return nil }
        return receipt.archivedItem(in: books)
    }

    private var owner: Scope?
    private var category: String?
    private var notebook: UUID?
    private(set) var epoch: UInt64 = 0

    func transition(to scope: Scope?) {
        guard owner != scope else { return }
        discardRemoval()
        category = nil
        notebook = nil
        epoch &+= 1
        owner = scope
    }

    func filter(in scope: Scope?) -> String? {
        guard scope != nil, owner == scope else { return nil }
        return category
    }

    func select(_ value: String?, in scope: Scope?) {
        guard let scope else { return }
        transition(to: scope)
        guard category != value else { return }
        epoch &+= 1
        category = value
        notebook = nil
    }

    func anchor(in scope: Scope?, visible ids: Set<UUID>) -> UUID? {
        guard scope != nil, owner == scope, let notebook, ids.contains(notebook) else { return nil }
        return notebook
    }

    func scrolled(to id: UUID?, first: UUID?, visible ids: Set<UUID>, filter: String?, in scope: Scope?, epoch: UInt64) {
        // A nil callback while a grid is being removed is not a user navigation.
        guard epoch == self.epoch, let scope, let id, ids.contains(id),
              self.filter(in: scope) == filter else { return }
        transition(to: scope)
        // The top includes the existing heading/actions, not just the first tile.
        let next = id == first ? nil : id
        if notebook != next { notebook = next }
    }
}

struct ShelfNavigationHost: ViewModifier {
    let workspace: String
    let generation: UInt64
    let locked: Bool
    let showsShelf: Bool
    @Environment(\.scenePhase) private var phase
    @State private var navigation = ShelfNavigation()

    init(workspace: String, generation: UInt64, locked: Bool, showsShelf: Bool) {
        self.showsShelf = showsShelf
        self.workspace = workspace
        self.generation = generation
        self.locked = locked
    }

    func body(content: Content) -> some View {
        let scope = locked ? nil : ShelfNavigation.Scope(workspace: workspace, generation: generation)
        content.environment(navigation)
            .onChange(of: showsShelf) { _, shown in if !shown { navigation.discardRemoval() } }
            .onChange(of: phase) { _, next in
                if next != .active { navigation.discardRemoval() }
                if next == .background { navigation.startupPDF = nil }
            }
            .onChange(of: scope, initial: true) { _, next in navigation.transition(to: next) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                navigation.startupPDF = nil
                navigation.transition(to: nil)
            }
    }
}
