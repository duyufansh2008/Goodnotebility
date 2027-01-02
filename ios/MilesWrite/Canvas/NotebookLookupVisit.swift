import SwiftUI

/// A search visit belongs to the desk which presented it. Its rows are only a
/// read-only snapshot; choosing a row grants neither a write nor a departure.
struct NotebookLookupVisit {
    struct Owner: Equatable {
        let opening: UUID
        let canvas: String
        let workspace: String
        let generation: UInt64
        let book: UUID
        let directory: URL
        let filename: String

        func owns(_ current: Notebook) -> Bool {
            current.id == book && current.directory == directory &&
                current.filename == filename && !current.archived
        }
    }

    let id = UUID()
    let owner: Owner
    let entries: [NotebookSwitchEntry]
    private var target: Notebook?
    private var closed = false

    init(owner: Owner, entries: [NotebookSwitchEntry]) {
        self.owner = owner
        self.entries = entries
    }

    mutating func choose(_ candidate: Notebook, ownedBy current: Owner?, books: [Notebook]) -> Bool {
        guard !closed, target == nil, current == owner,
              candidate.id != owner.book, candidate.directory == owner.directory,
              let entry = NotebookSwitchEntry.destination(candidate, in: entries.map(\.book)),
              let accepted = NotebookSwitchEntry.destination(entry, in: books) else { return false }
        target = accepted
        return true
    }

    mutating func cancel() {
        closed = true
        target = nil
    }

    mutating func finish(ownedBy current: Owner?, books: [Notebook]) -> Notebook? {
        guard !closed else { return nil }
        let selection = target
        cancel()
        guard current == owner, let selection else { return nil }
        return NotebookSwitchEntry.destination(selection, in: books)
    }
}

extension WritingDesk {
    // The prior admission rules still apply. Only the desk-owned lookup panel
    // itself is permitted during the visit and its real dismissal.
    func notebookLookupOwner(allowingLookupPanel: Bool) -> NotebookLookupVisit.Owner? {
        guard activeRecordingScene, !showLibrary, !account.working, !otherDeskPanelPresented,
              panel == nil || (allowingLookupPanel && panel == .notebookLookup),
              !showSettings, !showQuestions, !reading, !pickingPhoto, !rename,
              sharing == nil, graphLaunch == nil, sheetInPlace == nil,
              staged == nil, imports.selection == nil, !imports.dismissing,
              imports.choice == nil, imports.pages == nil, !busy,
              searchUI.selection == nil, suggestedTitle == nil,
              live?.active != true, !board.tutorWriting.presented, !board.inkBusy,
              !board.committingNotebookEdit, !board.typingOnCanvas, !board.palette,
              !filesOpen, board.pencilMenu == nil,
              // A pending question-playback offer already owns a separate
              // decision surface. Keep the old direct menu in that state.
              board.voice.questionPlaybackOffer == nil, questionUI.departure == nil,
              destination?.questionPlayback == nil,
              let generation = openingOwner(),
              library.current.filename == book.filename, !library.current.archived
        else { return nil }
        return .init(opening: openingToken, canvas: openingCanvasID, workspace: library.workspace,
                     generation: generation, book: book.id, directory: book.directory, filename: book.filename)
    }

    func beginNotebookLookup(_ entries: [NotebookSwitchEntry]) {
        guard notebookLookupVisit == nil,
              let owner = notebookLookupOwner(allowingLookupPanel: false),
              NotebookSwitchEntry.needsLookup(entries.count, owner: owner.generation) else { return }
        notebookLookupVisit = .init(owner: owner, entries: entries)
        // The existing desk sheet, not a native Menu whose host is about to
        // be torn down with the old editor, owns the search presentation.
        panel = .notebookLookup
    }

    @ViewBuilder var notebookLookupSheet: some View {
        if let visit = notebookLookupVisit,
           visit.owner == notebookLookupOwner(allowingLookupPanel: true) {
            NotebookSwitchLookup(entries: Array(visit.entries.dropFirst(3))) { item in
                selectNotebookLookup(item.book, visit: visit.id)
            }
            .privacySensitive()
        } else {
            Color(uiColor: .systemBackground).accessibilityHidden(true)
        }
    }

    private func selectNotebookLookup(_ item: Notebook, visit id: UUID) {
        guard panel == .notebookLookup, var visit = notebookLookupVisit, visit.id == id else { return }
        if !visit.choose(item, ownedBy: notebookLookupOwner(allowingLookupPanel: true), books: library.books) {
            visit.cancel()
        }
        notebookLookupVisit = visit
        panel = nil
    }

    func cancelNotebookLookup(_ id: UUID) {
        guard var visit = notebookLookupVisit, visit.id == id else { return }
        visit.cancel()
        notebookLookupVisit = visit
        if panel == .notebookLookup { panel = nil }
    }

    // Called only by the desk's actual sheet onDismiss, never by the result
    // row or a timer. Recheck entitlement before saving or ending recording.
    func finishNotebookLookupDismissal() -> Bool {
        guard var visit = notebookLookupVisit else { return false }
        guard panel != .notebookLookup else { return true }
        notebookLookupVisit = nil
        if panel == nil, let target = visit.finish(ownedBy: notebookLookupOwner(allowingLookupPanel: false),
                                                   books: library.books) {
            openFromNotebookPicker(target)
        }
        return true
    }
}
