import SwiftUI
import Observation
import PencilKit

@MainActor @Observable
final class DeskQuestionState {
    var cover: UUID?
    var departure: QuestionPlaybackDeparture?
    var seed: TutorFocus?
    var resume: UUID?
    var collected: TutorMistake?
    var collecting = false
    @ObservationIgnored var collection: Task<Void, Never>?

    func cancelPending() { collection?.cancel() }

    // A recording lock may be delivered again when a desk view reattaches.
    // Do not invalidate lookup-owner observers for an already empty route.
    func cancelPlaybackDeparture() {
        if departure != nil { departure = nil }
    }
}

/// The canvas hands off a committed delta exactly once. Its destination is
/// the source notebook, even when the next action opens another notebook.
@MainActor
final class SavedQuestionScans: ObservableObject {
    struct Source {
        let workspace: String
        let generation: UInt64
        let book: Notebook

        func isAvailable(in scope: Scope) -> Bool {
            scope.available && generation == scope.generation && workspace == scope.workspace &&
            scope.books.contains { !$0.archived && $0.id == book.id && $0.directory == book.directory &&
                                   $0.filename == book.filename }
        }
    }

    struct Scope: Equatable {
        let workspace: String
        let generation: UInt64
        let available: Bool
        let books: [Notebook]

        @MainActor
        static func current(_ library: Library, _ account: CloudAccount) -> Self {
            Self(workspace: library.workspace, generation: account.generation,
                 available: !account.workspaceLocked && library.workspaceIsReadable, books: library.books)
        }
    }

    private var pending = [UUID: (source: Source, task: Task<Void, Never>)]()

    @discardableResult
    func submit(_ source: Source, operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let key = UUID()
        let task = Task(priority: .utility) { @MainActor [weak self] in
            defer { self?.pending[key] = nil }
            guard !Task.isCancelled else { return }
            await operation()
        }
        pending[key] = (source, task)
        return task
    }

    func reconcile(_ scope: Scope) {
        for job in pending.values where !job.source.isAvailable(in: scope) {
            job.task.cancel()
        }
    }

    deinit {
        for job in pending.values { job.task.cancel() }
    }
}

struct SavedQuestionScope: ViewModifier {
    let scope: SavedQuestionScans.Scope
    @StateObject private var scans = SavedQuestionScans()

    func body(content: Content) -> some View {
        content.environmentObject(scans)
            .onChange(of: scope) { _, value in scans.reconcile(value) }
    }
}

extension WritingDesk {
    func collectSelection(_ ink: PKDrawing) {
        guard !questionUI.collecting, !account.workspaceLocked, board.ready, !board.inkBusy,
              library.current.id == book.id, let focus = TutorFocus(ink) else { return }
        guard let jpeg = focus.selectionImage.jpegData(compressionQuality: 0.72), jpeg.count <= 1_500_000 else {
            board.issue = String(localized: "选区太大，请缩小圈选后再收录。", table: "Questions")
            return
        }
        // Remaining on the page must not finish an ongoing lecture recording.
        let previous = board.savedContentRevision
        board.save()
        guard board.status == .saved else { return }
        if previous != board.savedContentRevision { account.didSave() }
        let scope = library.workspace
        let generation = account.generation
        var draft = TutorMistake(id: UUID(), book: book.id, bounds: ink.bounds,
                                prompt: String(localized: "圈选笔迹"), reason: "", solution: "")
        draft.outcome = .unanswered
        draft.confirmedQuestion = true
        draft.created = .now
        if !board.isFocused, let anchor = Documents.questionPDFAnchor(ink, in: board.blocks) {
            draft.source = QuestionSource(book: book.id, block: anchor.block, page: anchor.page,
                                          bounds: anchor.bounds, pageCoordinates: true)
        } else {
            let sheet = board.isFocused ? nil : QuestionSheetAnchor(ink.bounds, in: board.pages)
            draft.source = QuestionSource(book: book.id, bounds: ink.bounds, sheet: sheet)
        }
        let card = draft
        questionUI.collecting = true
        questionUI.collection = Task {
            defer {
                questionUI.collection = nil
                questionUI.collecting = false
            }
            guard ownsDeskWork(generation) else { return }
            do {
                let saved = try await TutorMistakeStore.shared.collectSelection(card, scope: scope, image: jpeg)
                guard library.workspace == scope, ownsDeskWork(generation),
                      library.current.id == book.id, !account.workspaceLocked else { return }
                questionUI.collected = saved
            } catch {
                if ownsDeskWork(generation) {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    func undoSelectionCollection() {
        guard !questionUI.collecting, !account.workspaceLocked, let card = questionUI.collected else { return }
        let scope = library.workspace
        let generation = account.generation
        questionUI.collecting = true
        questionUI.collection = Task {
            defer {
                questionUI.collection = nil
                questionUI.collecting = false
            }
            guard ownsDeskWork(generation) else { return }
            do {
                try await TutorMistakeStore.shared.undoCollectedSelection(card, scope: scope)
                guard library.workspace == scope, ownsDeskWork(generation),
                      !account.workspaceLocked else { return }
                questionUI.collected = nil
            } catch {
                if ownsDeskWork(generation) {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    func observeLocalEdits() {
        let scope = library.workspace
        let note = book
        let owner = openingOwner
        // No reference to the editor or current selection is needed for intake.
        board.onSavedBlocks = { [weak board, weak savedScans, weak library, weak account] changed in
            guard let generation = owner(), let savedScans, QuestionIntake.enabled(scope) else { return }
            let recognize = InkOptions.images && !UserDefaults.standard.bool(forKey: "lowPower")
            let source = SavedQuestionScans.Source(workspace: scope, generation: generation, book: note)
            savedScans.submit(source) { [weak board, weak library, weak account] in
                guard let library, let account,
                      source.isAvailable(in: .current(library, account)),
                      QuestionIntake.enabled(scope) else { return }
                do { try await TutorMistakeStore.shared.scanBlocks(changed, book: note.id, scope: scope, recognize: recognize) }
                catch is CancellationError {}
                catch {
                    if !Task.isCancelled, owner() == generation { board?.issue = error.localizedDescription }
                }
            }
        }
    }
}
