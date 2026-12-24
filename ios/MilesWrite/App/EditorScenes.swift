import Combine
import SwiftUI
import AuthenticationServices
import CloudKit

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

extension MilesWriteApp {
    var mainDesk: some View {
        WritingDesk(library: library, account: account, book: library.current, destination: $target,
                    showLibrary: $showLibrary, studyReturn: $studyReturn, openingSession: $deskOpening)
            .id(NotebookDeskIdentity(canvas: library.canvasID, opening: deskOpening.id))
            .modifier(SavedQuestionScope(scope: .current(library, account)))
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
                library.recordingDraftNotice = nil
                NotebookWindowWorkset.shared.reset()
                NotebookChangeSet.Ledger.shared.reset()
                iCloudBackup.bind(library, account: account)
            }
            .onChange(of: account.workspaceLocked) { _, _ in
                NotebookWindowWorkset.shared.reset()
                NotebookChangeSet.Ledger.shared.reset()
                iCloudBackup.bind(library, account: account)
                if account.workspaceLocked { library.recordingDraftNotice = nil }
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
                library.recordingDraftNotice = nil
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

struct SingleEditor<Content: View>: View {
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
                Text("从 iPad 的窗口列表切回原窗口继续书写。想在这里继续时，请先确认原窗口已保存，再关闭它。", tableName: "Library")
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
