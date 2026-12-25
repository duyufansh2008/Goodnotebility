import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testRotatingFromTallSplitKeepsTheChosenSheetUntilScrolling() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BoardStore(url: root.appending(path: "rotation.mwpk"))
        var pages = NotePages()
        pages.sheets += [.init(pattern: .grid), .init(pattern: .lines), .init(pattern: .dots)]
        var board = Board.notebook()
        board.pages = pages
        board.drawing = PKDrawing(strokes: [mark(CGPoint(x: 80, y: 120), PKInk(.pen, color: .black))])
        try store.save(board)
        let original = try store.load()
        let c = makeBoard(store.url)
        XCTAssertTrue(c.ready)
        let revision = c.contentRevision
        let history = try XCTUnwrap(c.undoManager)
        history.removeAllActions()
        let split = CGSize(width: 320, height: 1180), wide = CGSize(width: 1180, height: 320)
        func resize(_ size: CGSize, line: UInt = #line) {
            c.view.frame = CGRect(origin: .zero, size: size)
            c.view.setNeedsLayout()
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.canvas.bounds.size, size, line: line)
            XCTAssertEqual(c.canvas.zoomScale, NotePages.fit(size), accuracy: 0.001, line: line)
        }
        func check(_ index: Int, line: UInt = #line) {
            XCTAssertEqual(c.currentPage, index, line: line)
            XCTAssertTrue(c.visible.intersects(pages.frame(index)), line: line)
            XCTAssertEqual(c.contentRevision, revision, line: line)
            XCTAssertFalse(history.canUndo, line: line)
        }

        resize(split)
        let reserve = pages.sheets.count
        XCTAssertTrue(c.showPage(reserve, explicit: true))
        check(reserve)
        XCTAssertNotEqual(pages.index(c.boardCenter.y), reserve, "The tall viewport must exercise the clamped edge.")
        c.save()
        XCTAssertEqual(c.status, .saved)
        resize(wide)
        check(reserve)
        XCTAssertEqual(pages.index(c.boardCenter.y), reserve)
        XCTAssertEqual(c.status, .pending)
        c.save()
        XCTAssertEqual(c.status, .saved)
        let saved = try store.load()
        XCTAssertEqual(saved.center, c.boardCenter)
        XCTAssertEqual(saved.zoom, c.canvas.zoomScale)
        XCTAssertEqual(saved.pages, pages, "Reading the trailing surface must not turn it into a new sheet.")
        XCTAssertEqual(saved.drawing.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(saved.drawing.strokes, original.drawing))
        let receipt = try store.journalFiles()
        c.save()
        XCTAssertEqual(try store.journalFiles(), receipt)

        resize(split)
        check(reserve)
        c.canvas.setContentOffset(CGPoint(x: c.canvas.contentOffset.x, y: 100), animated: false)
        c.scrollViewDidScroll(c.canvas)
        let center = c.boardCenter
        let scrolledPage = pages.index(center.y)
        XCTAssertNotEqual(scrolledPage, reserve)
        check(scrolledPage)
        resize(wide)
        check(scrolledPage)
        XCTAssertEqual(c.boardCenter.y, center.y, accuracy: 2)

        // A choice made while the page fits must also survive a later clamp.
        XCTAssertTrue(c.showPage(0, explicit: true))
        resize(split)
        check(0)
        XCTAssertNotEqual(pages.index(c.boardCenter.y), 0)
        resize(wide)
        check(0)

        // Retain the offset on an ordinary page, not just the page number.
        XCTAssertTrue(c.showPage(2, explicit: true))
        let readingY = c.boardCenter.y
        resize(split)
        check(2)
        XCTAssertEqual(c.boardCenter.y, readingY, accuracy: 2)
        XCTAssertTrue(c.showPage(reserve, explicit: true))
        check(reserve)
        c.setZoom(c.canvas.zoomScale * 1.5)
        check(pages.index(c.boardCenter.y))
        XCTAssertNotEqual(c.currentPage, reserve)
    }
}
