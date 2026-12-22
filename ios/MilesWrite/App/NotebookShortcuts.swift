import AppIntents
import SwiftUI
import UIKit

/// A shortcut stores an opaque grant, never an account, filename, title or URL.
/// Renaming a notebook doesn't break it; revoking and regranting creates a new ID.
struct StudyNotebookEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "画板" }
    static var defaultQuery: StudyNotebookQuery { StudyNotebookQuery() }

    let id: UUID
    let name: String?
    var displayRepresentation: DisplayRepresentation {
        if let name { return DisplayRepresentation(title: "\(name)") }
        return DisplayRepresentation(title: "选定的画板")
    }
}

struct StudyNotebookQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [StudyNotebookEntity] {
        await NotebookShortcutAccess.shared.entities(for: identifiers)
    }

    func entities(matching string: String) async throws -> [StudyNotebookEntity] {
        await NotebookShortcutAccess.shared.choices(matching: string, limit: 50)
    }

    func suggestedEntities() async throws -> [StudyNotebookEntity] {
        await NotebookShortcutAccess.shared.choices(matching: "", limit: 20)
    }
}

struct OpenChosenStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "打开指定画板" }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @Parameter(title: "画板") var notebook: StudyNotebookEntity
    static var parameterSummary: some ParameterSummary {
        Summary("打开 \(\.$notebook)")
    }

    @MainActor func perform() async throws -> some IntentResult {
        guard NotebookShortcutAccess.shared.canRequest(notebook.id) else { throw NotebookShortcutUnavailable() }
        StudyAccess.shared.send(.openShortcut(notebook.id))
        return .result()
    }
}

private struct NotebookShortcutUnavailable: LocalizedError {
    var errorDescription: String? {
        String(localized: "此快捷指令无法打开画板。请在当前空间重新选择已授权的画板。", table: "Library")
    }
}

@MainActor
final class NotebookShortcutAccess: ObservableObject {
    static let shared = NotebookShortcutAccess()
    private static let storageKey = "studyNotebookShortcutGrants.v1"
    private let defaults: UserDefaults
    private let routingReady: @MainActor () -> Bool
    private let protectedDataAvailable: @MainActor () -> Bool
    private let refreshParameters: @MainActor () -> Void
    // Keys are local workspace digest + notebook UUID; values are random handles.
    // No titles, bodies, filenames, bookmarks, routes, or credentials are persisted.
    @Published private var grants: [String: String]
    private weak var library: Library?
    private weak var account: CloudAccount?

    init(defaults: UserDefaults = .standard,
         routingReady: @escaping @MainActor () -> Bool = { StudyAccess.shared.ready },
         protectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
         refreshParameters: @escaping @MainActor () -> Void = { StudyShortcuts.updateAppShortcutParameters() }) {
        self.defaults = defaults
        self.routingReady = routingReady
        self.protectedDataAvailable = protectedDataAvailable
        self.refreshParameters = refreshParameters
        self.grants = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    func bind(library: Library, account: CloudAccount) {
        self.library = library
        self.account = account
    }

    private func key(workspace: String, book: UUID) -> String {
        (workspace.isEmpty ? "guest" : workspace) + "." + book.uuidString
    }

    private func save(_ next: [String: String]) {
        guard next != grants else { return }
        defaults.set(next, forKey: Self.storageKey)
        grants = next
        refreshParameters()
    }

    private func allowedContext(_ library: Library, _ account: CloudAccount) -> Bool {
        guard protectedDataAvailable(), routingReady(),
              library.workspaceIsReadable, !account.workspaceLocked else { return false }
        if library.workspace.isEmpty { return account.subject.isEmpty || account.visitingGuest }
        return account.inAccountWorkspace && library.workspace == Library.key(account.subject)
    }

    func isShared(_ book: UUID, workspace: String) -> Bool {
        grants[key(workspace: workspace, book: book)] != nil
    }

    func setShared(_ enabled: Bool, book: UUID, workspace: String, library: Library, account: CloudAccount) {
        guard library.workspace == workspace, allowedContext(library, account), library.current.id == book,
              library.books.contains(where: { $0.id == book && !$0.archived }) else { return }
        let slot = key(workspace: library.workspace, book: book)
        var next = grants
        if enabled {
            if next[slot] == nil { next[slot] = UUID().uuidString }
        } else {
            next.removeValue(forKey: slot)
        }
        save(next)
    }

    // Retire a handle after a successful archive, even if the same notebook is
    // restored later. Never carry consent to a future copy using the same UUID.
    func retire(_ book: UUID, workspace: String) {
        let slot = key(workspace: workspace, book: book)
        guard grants[slot] != nil else { return }
        var next = grants
        next.removeValue(forKey: slot)
        save(next)
    }

    private func handle(_ book: Notebook, in workspace: String) -> UUID? {
        guard !book.archived, let raw = grants[key(workspace: workspace, book: book.id)] else { return nil }
        return UUID(uuidString: raw)
    }

    func notebook(for handleID: UUID, library: Library, account: CloudAccount) -> Notebook? {
        guard allowedContext(library, account) else { return nil }
        return library.books.first { handle($0, in: library.workspace) == handleID }
    }

    func choices(matching query: String, limit: Int) -> [StudyNotebookEntity] {
        guard let library, let account, allowedContext(library, account), !grants.isEmpty else { return [] }
        let term = String(query.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(library.books.lazy.compactMap { [self] book -> StudyNotebookEntity? in
            guard let id = handle(book, in: library.workspace),
                  term.isEmpty || book.name.localizedStandardContains(term) else { return nil }
            return StudyNotebookEntity(id: id, name: book.name)
        }.prefix(limit))
    }

    func entities(for ids: [UUID]) -> [StudyNotebookEntity] {
        guard !grants.isEmpty, !ids.isEmpty, protectedDataAvailable(),
              account?.workspaceLocked != true, library?.workspaceIsReadable != false else { return [] }
        // App Intents may restore a saved parameter before the editor or identity
        // is ready at cold launch. Return only an *already issued*, nameless
        // handle, never a title or content. Foreground dispatch revalidates it.
        guard let library, let account, routingReady() else {
            let issued = Set(grants.values)
            return ids.compactMap { issued.contains($0.uuidString) ? StudyNotebookEntity(id: $0, name: nil) : nil }
        }
        guard allowedContext(library, account) else { return [] }
        let requested = Set(ids)
        var found = [UUID: StudyNotebookEntity]()
        for book in library.books {
            guard let id = handle(book, in: library.workspace), requested.contains(id) else { continue }
            found[id] = StudyNotebookEntity(id: id, name: book.name)
        }
        return ids.compactMap { found[$0] }
    }

    func canRequest(_ id: UUID) -> Bool {
        !entities(for: [id]).isEmpty
    }
}

struct NotebookShortcutPreference: View {
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @ObservedObject private var access = NotebookShortcutAccess.shared

    var body: some View {
        let book = library.current.id
        let workspace = library.workspace
        Toggle("允许快捷指令打开本画板", isOn: Binding(get: {
            access.isShared(book, workspace: workspace)
        }, set: { enabled in
            access.setShared(enabled, book: book, workspace: workspace, library: library, account: account)
        }))
        Text("开启后可在快捷指令中按标题选取本画板，不会共享正文。关闭后，原快捷指令将无法打开它。", tableName: "Library")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
