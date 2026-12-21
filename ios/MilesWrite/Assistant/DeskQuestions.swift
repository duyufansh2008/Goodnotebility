import SwiftUI
import Observation
import PencilKit

@MainActor @Observable
final class DeskQuestionState {
    var seed: TutorFocus?
    var resume: UUID?
    var collected: TutorMistake?
    var collecting = false
    @ObservationIgnored var collection: Task<Void, Never>?
    @ObservationIgnored var scans = [UUID: Task<Void, Never>]()

    func cancelPending(preservingSavedScans: Bool = false) {
        collection?.cancel()
        guard !preservingSavedScans else { return }
        for task in scans.values { task.cancel() }
    }

    deinit {
        // The window can close while its editor is still covered.
        for task in scans.values { task.cancel() }
    }
}

extension WritingDesk {
    func collectSelection(_ ink: PKDrawing) {
        guard !questionUI.collecting, !account.workspaceLocked, board.ready, !board.inkBusy,
              library.current.id == book.id, let focus = TutorFocus(ink) else { return }
        guard let jpeg = focus.selectionImage.jpegData(compressionQuality: 0.72), jpeg.count <= 1_500_000 else {
            board.issue = String(localized: "选区太大，请缩小圈选后再收录。")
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
            draft.source = QuestionSource(book: book.id, bounds: ink.bounds)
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
        let id = book.id
        let owner = openingOwner
        // Preserve every saved delta. Later edits do not supersede earlier scans.
        board.onSavedBlocks = { [weak board, weak questionUI] changed in
            guard let generation = owner(), let questionUI, QuestionIntake.enabled(scope) else { return }
            let recognize = InkOptions.images && !UserDefaults.standard.bool(forKey: "lowPower")
            let key = UUID()
            questionUI.scans[key] = Task(priority: .utility) { [weak board, weak questionUI] in
                defer { questionUI?.scans[key] = nil }
                guard !Task.isCancelled, owner() == generation else { return }
                do { try await TutorMistakeStore.shared.scanBlocks(changed, book: id, scope: scope, recognize: recognize) }
                catch is CancellationError {}
                catch {
                    if !Task.isCancelled, owner() == generation { board?.issue = error.localizedDescription }
                }
            }
        }
    }
}
