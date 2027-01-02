import CoreGraphics
import Foundation
import XCTest
@testable import MilesWrite

extension DocsTests {
    func testNavigatorRejectsDelayedRowsAndCompletionsAcrossRepeatedQuery() {
        let block = BoardBlock(kind: .pdf, title: "Synthetic.pdf", page: 0)
        let oldMark = CGRect(x: 8, y: 12, width: 10, height: 14)
        let newMark = CGRect(x: 20, y: 24, width: 30, height: 34)
        var state = ReaderNavigatorSearch()
        let allPages = state.selectionRequest
        state.updateQuery("A")
        let firstA = state.request
        XCTAssertTrue(state.searching)
        XCTAssertEqual(state.visiblePages(count: 5, filter: 0, block: block), [0, 1, 2, 3, 4])
        XCTAssertNil(state.destination(0, renderedBy: allPages, count: 5, filter: 0, block: block))
        state.publish(firstA, pages: [1, 3], marks: [3: oldMark])
        XCTAssertEqual(state.destination(3, renderedBy: firstA, count: 5, filter: 0, block: block),
                       .init(page: 3, bounds: oldMark))

        state.updateQuery("B")
        let b = state.request
        // The previously displayed pages stay in place during the new search,
        // but neither a delayed tap nor a freshly drawn disabled row may jump.
        XCTAssertTrue(state.searching)
        XCTAssertNil(state.selectionRequest)
        XCTAssertEqual(state.visiblePages(count: 5, filter: 0, block: block), [1, 3])
        XCTAssertTrue(state.marks.isEmpty)
        XCTAssertNil(state.destination(3, renderedBy: firstA, count: 5, filter: 0, block: block))
        XCTAssertNil(state.destination(3, renderedBy: nil, count: 5, filter: 0, block: block))
        state.updateQuery(" A ")
        let secondA = state.request
        XCTAssertEqual(secondA.term, firstA.term)
        XCTAssertNotEqual(secondA, firstA)
        // Manually release the earlier requests in the wrong order. No sleep
        // or assumption about the executor's timing is needed.
        state.publish(b, pages: [2], marks: [2: oldMark])
        state.publish(firstA, pages: [0], marks: [0: oldMark])
        XCTAssertTrue(state.searching)
        XCTAssertEqual(state.visiblePages(count: 5, filter: 0, block: block), [1, 3])
        XCTAssertTrue(state.marks.isEmpty)
        state.publish(secondA, pages: [3, 4], marks: [3: newMark])
        XCTAssertFalse(state.searching)
        XCTAssertEqual(state.destination(3, renderedBy: secondA, count: 5, filter: 0, block: block),
                       .init(page: 3, bounds: newMark))
        XCTAssertNil(state.destination(3, renderedBy: firstA, count: 5, filter: 0, block: block))
        XCTAssertNil(state.destination(1, renderedBy: secondA, count: 5, filter: 0, block: block))
        state.publish(b, pages: [2], marks: [2: oldMark])
        XCTAssertEqual(state.marks, [3: newMark])
        state.updateQuery("A")
        XCTAssertEqual(state.request, secondA) // Trimming does not restart the same query.
    }

    func testNavigatorClearAndCloseRestoreManualJumpWithoutLateMarks() {
        let block = BoardBlock(kind: .pdf, title: "Synthetic.pdf", page: 0)
        let mark = CGRect(x: 6, y: 7, width: 8, height: 9)
        var state = ReaderNavigatorSearch()
        state.updateQuery("text")
        let pending = state.request
        state.updateQuery(" \n")
        let manual = state.selectionRequest
        XCTAssertNotNil(manual)
        XCTAssertFalse(state.searching)
        XCTAssertEqual(state.visiblePages(count: 3, filter: 0, block: block), [0, 1, 2])
        XCTAssertEqual(state.destination(2, renderedBy: manual, count: 3, filter: 0, block: block),
                       .init(page: 2, bounds: nil))
        state.publish(pending, pages: [1], marks: [1: mark])
        XCTAssertTrue(state.marks.isEmpty)
        XCTAssertEqual(state.visiblePages(count: 3, filter: 0, block: block), [0, 1, 2])
        state.endVisit()
        XCTAssertNil(state.destination(2, renderedBy: manual, count: 3, filter: 0, block: block))

        state.resumeVisit()
        state.updateQuery("text")
        let earlierVisit = state.request
        state.endVisit()
        state.publish(earlierVisit, pages: [1], marks: [1: mark])
        XCTAssertNil(state.selectionRequest)
        state.resumeVisit()
        let nextVisit = state.request
        XCTAssertNotEqual(nextVisit, earlierVisit)
        state.publish(earlierVisit, pages: [1], marks: [1: mark])
        XCTAssertTrue(state.searching)
        state.publish(nextVisit, pages: [], marks: [:])
        XCTAssertFalse(state.searching)
        XCTAssertTrue(state.visiblePages(count: 3, filter: 0, block: block).isEmpty)
        XCTAssertNil(state.destination(0, renderedBy: nextVisit, count: 3, filter: 0, block: block))
    }

    func testNavigatorDestinationsRespectCurrentFiltersAndPhysicalPages() {
        let block = BoardBlock(kind: .pdf, title: "Synthetic.pdf", page: 0,
                               notes: [2: "annotation"], pageInk: [3: Data([1])],
                               chapterNames: [4: "Chapter"], bookmarks: [1, 4])
        var state = ReaderNavigatorSearch()
        let mark = CGRect(x: 10, y: 15, width: 30, height: 35)
        let cases: [(Int, [Int])] = [(0, [0, 1, 2, 3, 4]), (1, [1, 4]), (2, [2, 3]), (3, [4])]
        for (filter, pages) in cases {
            XCTAssertEqual(state.visiblePages(count: 5, filter: filter, block: block), pages)
        }
        state.updateQuery("note")
        let search = state.request
        for (filter, pages) in cases {
            XCTAssertEqual(state.visiblePages(count: 5, filter: filter, block: block), pages)
            for page in pages {
                XCTAssertNil(state.destination(page, renderedBy: state.selectionRequest,
                                               count: 5, filter: filter, block: block))
            }
        }
        state.publish(search, pages: [0, 2, 3, 4, 5], marks: [3: mark])
        XCTAssertEqual(state.visiblePages(count: 5, filter: 1, block: block), [4])
        XCTAssertEqual(state.visiblePages(count: 5, filter: 2, block: block), [2, 3])
        XCTAssertEqual(state.visiblePages(count: 5, filter: 3, block: block), [4])
        XCTAssertEqual(state.destination(3, renderedBy: search, count: 5, filter: 2, block: block),
                       .init(page: 3, bounds: mark))
        XCTAssertNil(state.destination(3, renderedBy: search, count: 5, filter: 1, block: block))
        XCTAssertNil(state.destination(5, renderedBy: search, count: 5, filter: 0, block: block))
    }
}
