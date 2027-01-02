import Foundation

/// A read-only snapshot of the notebook space the reader is allowed to see now.
struct JournalTutorHistoryScope: Hashable {
    let generation: UInt64
    let workspace: String
    private let owner: String
    let notebooks: [Notebook]

    @MainActor
    static func current(account: CloudAccount, library: Library) -> Self? {
        guard !account.workspaceLocked, library.workspaceIsReadable,
              account.intendedWorkspaceKey == library.workspace else { return nil }
        // Use the same owner as the per-notebook Tutor (DeskTutor), even if
        // the user remains signed in while visiting the local space.
        let owner = account.inAccountWorkspace ? account.subject : ""
        guard Library.key(owner) == library.workspace else { return nil }
        return Self(generation: account.generation, workspace: library.workspace,
                    owner: owner, notebooks: library.books.filter { !$0.archived })
    }

    struct Readout {
        let histories: [UUID: [TutorThread]]
        let failure: String?
    }

    /// Read exactly the snapshot's IDs. Never try another owner's history
    /// when a file is missing or a read fails.
    @MainActor
    func read(current: @MainActor () -> Self?,
              load: @MainActor (String) throws -> [TutorThread] = TutorThread.load) async throws -> Readout {
        var histories: [UUID: [TutorThread]] = [:]
        var failure: String?
        for book in notebooks {
            await Task.yield()
            try Task.checkCancellation()
            guard current() == self else { throw CancellationError() }
            do {
                histories[book.id] = try load(owner + ":" + book.id.uuidString)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error.localizedDescription
                break
            }
        }
        // The read can be discarded while its presentation is closed,
        // including when the same owner is reached in a new generation.
        try Task.checkCancellation()
        guard current() == self else { throw CancellationError() }
        return Readout(histories: histories, failure: failure)
    }
}
