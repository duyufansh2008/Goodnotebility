import Foundation

/// A paper edit belongs to the exact editor that presented settings, not to
/// whichever hidden notebook the shelf happens to retain.
struct SettingsPaperVisit {
    enum Target: Equatable {
        case whiteboard
        case page(index: Int, id: UUID)
        case reserve(index: Int, preceding: UUID)

        var pageIndex: Int? {
            switch self {
            case .whiteboard: nil
            case let .page(index, _), let .reserve(index, _): index
            }
        }
        var isReserve: Bool {
            if case .reserve = self { return true }
            return false
        }
    }

    let fromShelf: Bool
    private let book: UUID
    private let file: URL
    private let workspace: String
    private let canvas: String
    private let generation: UInt64

    @MainActor
    init(fromShelf: Bool, book: Notebook, account: CloudAccount, library: Library) {
        self.fromShelf = fromShelf
        self.book = book.id
        file = book.store.url
        workspace = library.workspace
        canvas = library.canvasID
        generation = account.generation
    }

    @MainActor
    func target(board: CanvasController, account: CloudAccount, library: Library) -> Target? {
        guard !fromShelf, !account.working, !account.workspaceLocked, library.workspaceIsReadable,
              account.generation == generation, account.intendedWorkspaceKey == workspace,
              library.workspace == workspace, library.canvasID == canvas,
              library.current.id == book, !library.current.archived, library.current.store.url == file,
              board.store.url == file, board.editorOwnerGeneration == generation,
              board.canEditPages, !board.typingOnCanvas, !board.committingNotebookEdit,
              !board.hasUnreportedInk else { return nil }
        guard let pages = board.pages else { return .whiteboard }
        let index = board.currentPage
        if pages.sheets.indices.contains(index) { return .page(index: index, id: pages.sheets[index].id) }
        if index == pages.sheets.count, index < pages.count, let last = pages.sheets.last {
            return .reserve(index: index, preceding: last.id)
        }
        return nil
    }

    @MainActor
    @discardableResult
    func setPattern(_ pattern: Paper.Pattern, rendered: Target, board: CanvasController,
                    account: CloudAccount, library: Library) -> Bool {
        guard target(board: board, account: account, library: library) == rendered,
              board.currentPaper.pattern != pattern else { return false }
        // Retain the editor's existing page promotion and undo behavior.
        board.setPattern(pattern)
        return true
    }

    @MainActor
    @discardableResult
    func setTone(_ tone: Paper.Tone, rendered: Target, board: CanvasController,
                 account: CloudAccount, library: Library) -> Bool {
        guard target(board: board, account: account, library: library) == rendered,
              board.paper.tone != tone else { return false }
        // The visible page's pattern may differ from the notebook's own
        // paper.pattern. Changing tone must not change either pattern.
        board.paper = Paper(pattern: board.paper.pattern, tone: tone)
        return true
    }
}
