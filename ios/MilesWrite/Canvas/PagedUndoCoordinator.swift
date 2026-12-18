#if DEBUG
import Foundation

/// History for a disposable PagedRevisionStage, never the PKCanvasView's responder-chain undo manager.
/// Every mutation is a CAS against the *visible* complete revision, including after undo/redo.
@MainActor
final class PagedUndoCoordinator {
    typealias Receipt = PagedRevisionStage.Receipt

    struct Ticket {
        fileprivate let epoch: UUID
        let revision: Receipt
        let page: UUID
    }
    struct Lease: Equatable {
        fileprivate let epoch: UUID
        let revision: Receipt
        let page: UUID
    }
    enum Failure: Error { case unavailable, stale, busy, noAction }

    private struct Edit {
        let before: Receipt
        let after: Receipt
        let page: UUID
    }

    private let stage: PagedRevisionStage
    private let manager = UndoManager()
    private var revision: Receipt
    private var epoch = UUID()
    private var valid = true
    private var issued: Ticket?
    private var lease: Lease?
    // Peek at the destination *before* popping a native group. The manager owns the remaining history.
    private var undoTop: Edit?
    private var redoTop: Edit?
    private var pending: Task<Receipt, Error>?

    var hasPendingWrite: Bool { pending != nil }
    var canUndo: Bool { valid && lease != nil && pending == nil && undoTop != nil && manager.canUndo }
    var canRedo: Bool { valid && lease != nil && pending == nil && redoTop != nil && manager.canRedo }

    var undoPage: UUID? { canUndo ? undoTop?.page : nil }
    var redoPage: UUID? { canRedo ? redoTop?.page : nil }

    init(stage: PagedRevisionStage, revision: Receipt) {
        self.stage = stage
        self.revision = revision
        manager.groupsByEvent = false
        manager.levelsOfUndo = 64
    }

    /// Request a window *before* loading it. Superseding a ticket or moving away and back
    /// rejects a late completion even when both requests share the exact same immutable root.
    func prepare(page: UUID) throws -> Ticket {
        guard valid else { throw Failure.unavailable }
        guard pending == nil else { throw Failure.busy }
        epoch = UUID()
        lease = nil
        let ticket = Ticket(epoch: epoch, revision: revision, page: page)
        issued = ticket
        return ticket
    }

    /// The host must mount this exact window synchronously on the main actor only after admission.
    func activate(_ ticket: Ticket, window: PagedRevisionStage.Window) throws -> Lease {
        guard window.allowsStagedWrites, valid, pending == nil, issued?.epoch == ticket.epoch, epoch == ticket.epoch,
              ticket.revision == revision, window.revision == revision, ticket.page == window.active,
              window.sheets.contains(where: { $0.id == window.active }) else { throw Failure.stale }
        let bound = Lease(epoch: epoch, revision: revision, page: window.active)
        issued = nil
        lease = bound
        return bound
    }

    /// No action registered for a failed write. A receipt cannot be supplied as a fabricated success:
    /// it must be returned by this coordinator's bound stage after durable commit.
    func append(_ edits: [PagedRevisionStage.InkAppend], using visible: Lease) async throws -> Receipt {
        guard !edits.isEmpty, edits.allSatisfy({ $0.sheet == visible.page }) else { throw Failure.stale }
        let expected = visible.revision
        return try await mutate(using: visible, operation: { [stage] in
            try await stage.appendInk(edits, over: expected).receipt
        }, committed: { updated in
            let edit = Edit(before: expected, after: updated, page: visible.page)
            let previous = self.manager.canUndo ? self.undoTop : nil
            self.manager.beginUndoGrouping()
            self.registerUndo(of: edit, previous: previous)
            self.manager.endUndoGrouping()
            self.undoTop = edit
            self.redoTop = nil
        })
    }

    func undo(using visible: Lease) async throws -> Receipt {
        try check(visible)
        guard manager.canUndo, let edit = undoTop else { throw Failure.noAction }
        return try await restore(edit.before, using: visible, undoing: true)
    }
    func redo(using visible: Lease) async throws -> Receipt {
        try check(visible)
        guard manager.canRedo, let edit = redoTop else { throw Failure.noAction }
        return try await restore(edit.after, using: visible, undoing: false)
    }

    private func restore(_ retained: Receipt, using visible: Lease, undoing: Bool) async throws -> Receipt {
        let expected = visible.revision
        return try await mutate(using: visible, operation: { [stage] in
            try await stage.restore(retained, over: expected)
        }, committed: { _ in
            if undoing { self.manager.undo() } else { self.manager.redo() }
        })
    }

    private func check(_ visible: Lease) throws {
        guard valid else { throw Failure.unavailable }
        guard pending == nil else { throw Failure.busy }
        guard lease == visible, epoch == visible.epoch, revision == visible.revision else { throw Failure.stale }
    }

    private func mutate(using visible: Lease, operation: @escaping @Sendable () async throws -> Receipt,
                        committed: (Receipt) -> Void) async throws -> Receipt {
        try check(visible)
        try Task.checkCancellation()
        let task = Task { try await operation() }
        pending = task
        defer { pending = nil }
        let updated = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        // A completed SQLite COMMIT wins over a late caller cancellation. But an invalidated
        // surface is never updated: its scratch stage must be reopened, not assumed unchanged.
        guard valid, lease == visible, epoch == visible.epoch else { throw Failure.stale }
        committed(updated)
        revision = updated
        epoch = UUID()
        lease = nil
        issued = nil
        return updated
    }

    // These synchronous handlers run only after storage succeeds. Registering the reciprocal
    // inside UndoManager's own callback gives Foundation the correct redo/undo group.
    private func registerUndo(of edit: Edit, previous: Edit?) {
        manager.registerUndo(withTarget: self) { target in
            let oldRedo = target.redoTop
            target.undoTop = previous
            target.redoTop = edit
            target.registerRedo(of: edit, previous: oldRedo)
        }
    }
    private func registerRedo(of edit: Edit, previous: Edit?) {
        manager.registerUndo(withTarget: self) { target in
            let oldUndo = target.undoTop
            target.redoTop = previous
            target.undoTop = edit
            target.registerUndo(of: edit, previous: oldUndo)
        }
    }

    /// For locking, closing, account/book changes or falling back to the complete editor.
    /// No history or completion crosses this boundary. A later session needs a new coordinator.
    func invalidate() {
        valid = false
        epoch = UUID()
        issued = nil
        lease = nil
        pending?.cancel()
        manager.removeAllActions()
        undoTop = nil
        redoTop = nil
    }
}
#endif
