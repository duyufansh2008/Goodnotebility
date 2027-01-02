import UIKit
import XCTest
@testable import MilesWrite

@MainActor
final class SettingsPaperVisitTests: XCTestCase {
    private func editor(_ book: Notebook, account: CloudAccount) -> CanvasController {
        let board = CanvasController(store: book.store, openingOwnerGeneration: { account.generation })
        board.view.frame = CGRect(x: 0, y: 0, width: 768, height: 650)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        return board
    }

    func testShelfCannotChangeHiddenPaperAndEditorChangesOnlyItsDisplayedPage() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root), account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        defer { account.session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        let pages = NotePages(sheets: [.init(pattern: .lines), .init(pattern: .blank)])
        // Deliberately use different notebook-level and first-page patterns.
        let original = Board(center: .zero, paper: .dots, pages: pages)
        try library.create(original, title: "Fixture paper scope")
        let book = library.current
        account.configureSync(id: book.id, title: book.name, library: library, save: { true }) { Data() }
        let board = editor(book, account: account)
        XCTAssertTrue(board.ready)
        XCTAssertTrue(board.showPage(0, explicit: true))
        let shelf = SettingsPaperVisit(fromShelf: true, book: book, account: account, library: library)
        let visit = SettingsPaperVisit(fromShelf: false, book: book, account: account, library: library)
        let first = try XCTUnwrap(visit.target(board: board, account: account, library: library))
        XCTAssertEqual(first, .page(index: 0, id: pages.sheets[0].id))
        XCTAssertNil(shelf.target(board: board, account: account, library: library))
        XCTAssertFalse(shelf.setPattern(.grid, rendered: first, board: board, account: account, library: library))
        XCTAssertFalse(shelf.setTone(.cream, rendered: first, board: board, account: account, library: library))
        XCTAssertEqual(board.pages, pages)
        XCTAssertEqual(board.paper, .dots)
        let unopened = CanvasController(store: book.store, openingOwnerGeneration: { account.generation })
        XCTAssertNil(visit.target(board: unopened, account: account, library: library))

        // Pattern transaction affects page zero only, and retains its existing
        // undo and redo semantics through the checkpoint/reopen path.
        board.history.groupsByEvent = false
        board.history.beginUndoGrouping()
        XCTAssertTrue(visit.setPattern(.grid, rendered: first, board: board, account: account, library: library))
        board.history.endUndoGrouping()
        XCTAssertEqual(board.pages?.sheets.map(\.pattern), [.grid, .blank])
        XCTAssertEqual(board.pages?.sheets.map(\.id), pages.sheets.map(\.id))
        board.save()
        XCTAssertEqual(try book.store.load().pages?.sheets.map(\.pattern), [.grid, .blank])
        XCTAssertTrue(board.history.canUndo)
        board.undo()
        board.save()
        XCTAssertEqual(try book.store.load().pages, pages)
        board.redo()
        board.save()
        XCTAssertEqual(try book.store.load().pages?.sheets.map(\.pattern), [.grid, .blank])

        XCTAssertTrue(board.showPage(1, explicit: true))
        let second = try XCTUnwrap(visit.target(board: board, account: account, library: library))
        XCTAssertEqual(second, .page(index: 1, id: pages.sheets[1].id))
        XCTAssertFalse(visit.setPattern(.lines, rendered: first, board: board, account: account, library: library),
                       "A menu opened for the first page may not act on the newly displayed second page")
        board.zoomingBoard = true
        XCTAssertNil(visit.target(board: board, account: account, library: library))
        XCTAssertFalse(visit.setTone(.cream, rendered: second, board: board, account: account, library: library))
        board.zoomingBoard = false

        // Previously the tone setter copied currentPaper.pattern into paper.
        // Here the visible page is blank but the notebook's base pattern is dots.
        XCTAssertTrue(visit.setTone(.cream, rendered: second, board: board, account: account, library: library))
        board.save()
        let restored = try book.store.load()
        XCTAssertEqual(restored.paper, Paper(pattern: .dots, tone: .cream))
        XCTAssertEqual(restored.pages?.sheets.map(\.pattern), [.grid, .blank])
        XCTAssertEqual(restored.pages?.sheets.map(\.id), pages.sheets.map(\.id))
        XCTAssertTrue(restored.drawing.strokes.isEmpty)
    }

    func testExplicitReserveEditUsesOriginalPromotionAndCannotRetargetAStaleMenu() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root), account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        defer { account.session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        let original = Board.notebook()
        try library.create(original, title: "Reserve")
        let book = library.current
        account.configureSync(id: book.id, title: book.name, library: library, save: { true }) { Data() }
        let board = editor(book, account: account)
        XCTAssertTrue(board.ready)
        let saved = try XCTUnwrap(board.pages)
        XCTAssertTrue(board.showPage(saved.sheets.count, explicit: true))
        let visit = SettingsPaperVisit(fromShelf: false, book: book, account: account, library: library)
        let reserve = try XCTUnwrap(visit.target(board: board, account: account, library: library))
        XCTAssertEqual(reserve.pageIndex, saved.sheets.count)
        XCTAssertTrue(reserve.isReserve)
        XCTAssertFalse(visit.setPattern(board.currentPaper.pattern, rendered: reserve, board: board, account: account, library: library))
        XCTAssertEqual(board.pages?.sheets.count, saved.sheets.count)
        board.history.groupsByEvent = false
        board.history.beginUndoGrouping()
        XCTAssertTrue(visit.setPattern(.lines, rendered: reserve, board: board, account: account, library: library))
        board.history.endUndoGrouping()
        XCTAssertEqual(board.pages?.sheets.count, saved.sheets.count + 1)
        XCTAssertEqual(board.pages?.sheets.last?.pattern, .lines)
        XCTAssertFalse(visit.setPattern(.grid, rendered: reserve, board: board, account: account, library: library))
        board.save()
        XCTAssertEqual(try book.store.load().pages?.sheets.count, saved.sheets.count + 1)
        board.undo()
        board.save()
        XCTAssertEqual(try book.store.load().pages, saved)
    }

    func testWhiteboardAndStaleBookOrLockedWorkspaceNeverMutateAnotherFile() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root), account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        defer { account.session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        try library.create(Board(paper: .plain), title: "Other board")
        let other = library.current
        try library.create(Board(paper: .dots), title: "Whiteboard")
        let book = library.current
        account.configureSync(id: book.id, title: book.name, library: library, save: { true }) { Data() }
        let board = editor(book, account: account)
        XCTAssertTrue(board.ready)
        let visit = SettingsPaperVisit(fromShelf: false, book: book, account: account, library: library)
        let target = try XCTUnwrap(visit.target(board: board, account: account, library: library))
        XCTAssertEqual(target, .whiteboard)
        XCTAssertTrue(visit.setPattern(.lines, rendered: target, board: board, account: account, library: library))
        board.save()
        let saved = try Data(contentsOf: book.store.url)
        XCTAssertEqual(try book.store.load().paper, Paper(pattern: .lines, tone: .auto))
        try library.open(other)
        XCTAssertNil(visit.target(board: board, account: account, library: library))
        XCTAssertFalse(visit.setPattern(.grid, rendered: target, board: board, account: account, library: library))
        XCTAssertFalse(visit.setTone(.black, rendered: target, board: board, account: account, library: library))
        XCTAssertEqual(try Data(contentsOf: book.store.url), saved)
        XCTAssertEqual(try other.store.load().paper, .plain)

        // A failed identity switch can hold the old editor/directory behind a
        // lock. Neither the old presentation nor a new shelf has edit authority.
        try library.activate(subject: "fixture-locked")
        account.configureSync(id: library.current.id, title: library.current.name, library: library,
                              save: { false }) { XCTFail("Must not export"); return Data() }
        XCTAssertTrue(account.workspaceLocked)
        XCTAssertNil(visit.target(board: board, account: account, library: library))
        XCTAssertFalse(visit.setTone(.black, rendered: target, board: board, account: account, library: library))
        XCTAssertEqual(try Data(contentsOf: book.store.url), saved)
    }
}
