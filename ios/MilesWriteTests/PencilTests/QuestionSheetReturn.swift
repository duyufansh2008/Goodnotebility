import PencilKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testQuestionFollowsOriginalSheetThroughReorderUndoRedoReopenAndDeletion() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Notebook(id: UUID(), name: "Notes", filename: "Notebook.mwpk", directory: folder)
        let ledgerFolder = folder.appending(path: "questions")
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(.init(pattern: .grid))
        board.pages = pages
        let other = mark(CGPoint(x: 90, y: 150), PKInk(.pen, color: .black), seed: 11)
        let selected = mark(CGPoint(x: 90, y: 150 + NotePages.pitch), PKInk(.pen, color: .red), seed: 22)
        board.drawing = PKDrawing(strokes: [other, selected])
        try book.store.save(board)
        let editor = makeBoard(book.store.url)
        let bounds = PKDrawing(strokes: [selected]).bounds
        let sheet = try XCTUnwrap(QuestionSheetAnchor(bounds, in: editor.pages))
        XCTAssertEqual(sheet.id, pages.sheets[1].id)
        let source = QuestionSource(book: book.id, bounds: bounds, sheet: sheet)
        let card = TutorMistake(id: UUID(), book: book.id, bounds: bounds, prompt: "test", reason: "", solution: "", source: source)
        do {
            let ledger = try QuestionLedger(folder: ledgerFolder)
            try ledger.transaction { try ledger.put(card) }
        }

        func verify(_ current: CanvasController, _ source: QuestionSource, index: Int) throws {
            let destination = source.destination(listen: false)
            let target = try XCTUnwrap(destination.resolvingSheet(in: current.pages))
            let rect = try XCTUnwrap(target.bounds)
            XCTAssertEqual(current.pages?.ownedSheetIndex(for: rect), index)
            XCTAssertEqual(current.pages?.sheets[index].id, sheet.id)
            let matching = current.drawing.strokes.filter { rect.intersects($0.renderBounds) }
            XCTAssertEqual(matching.map(\.randomSeed), [22])
            XCTAssertEqual(target.point, CGPoint(x: rect.midX, y: rect.midY))
            XCTAssertEqual(LiveRecordingSearchRoute.resolve(destination, block: nil, focused: false, pages: current.pages),
                           .point(target.point, rect))
        }

        try verify(editor, source, index: 1)
        let review = source.destination(listen: true)
        let witness = try XCTUnwrap(QuestionPlaybackLiveSource.capture(review, board: editor))
        let anchor = try XCTUnwrap(QuestionPlaybackAnchor(target: review, source: nil))
        XCTAssertTrue(anchor.stillMatches(in: [], pages: editor.pages))
        editor.undoManager?.removeAllActions()
        XCTAssertTrue(editor.editPages(Array(pages.sheets.reversed()), focus: 0))
        XCTAssertFalse(witness.matches(review, board: editor))
        XCTAssertFalse(anchor.stillMatches(in: [], pages: editor.pages))
        try verify(editor, source, index: 0)
        let moved = try XCTUnwrap(review.resolvingSheet(in: editor.pages))
        let playback = try XCTUnwrap(QuestionPlaybackAnchor(target: moved, source: nil))
        XCTAssertTrue(playback.stillMatches(in: [], pages: editor.pages))
        XCTAssertEqual(QuestionPlaybackLiveSource.capture(review, board: editor),
                       .ink(playback.world, Set(editor.drawing.strokes.filter { $0.randomSeed == 22 }.map(\.groupKey))))
        editor.undo()
        try verify(editor, source, index: 1)
        editor.redo()
        try verify(editor, source, index: 0)
        editor.save()
        XCTAssertEqual(editor.status, .saved)

        let reopened = makeBoard(book.store.url)
        let ledger = try QuestionLedger(folder: ledgerFolder)
        let restored = try XCTUnwrap(ledger.cards(id: card.id).first?.source)
        XCTAssertEqual(restored, source)
        try verify(reopened, restored, index: 0)
        XCTAssertTrue(reopened.editPages([pages.sheets[0]], focus: 0))
        let missing = restored.destination(listen: false)
        XCTAssertNil(missing.resolvingSheet(in: reopened.pages))
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(missing, block: nil, focused: false, pages: reopened.pages), .missing)
        XCTAssertNil(QuestionPlaybackLiveSource.capture(review, board: reopened))
        XCTAssertEqual(reopened.drawing.strokes.map(\.randomSeed), [11])
        XCTAssertEqual(try ledger.cards(id: card.id).first?.source, restored)
    }

    func testQuestionSheetLeavesOldCardsAndDocumentsAloneAndRejectsAmbiguousPages() throws {
        let book = UUID()
        var pages = NotePages()
        let rect = CGRect(x: 20, y: 40, width: 60, height: 40)
        let old = QuestionSource(book: book, bounds: rect)
        let bytes = try PropertyListEncoder().encode(old)
        let legacy = try PropertyListDecoder().decode(QuestionSource.self, from: bytes)
        XCTAssertNil(legacy.sheet)
        XCTAssertEqual(legacy.destination(listen: false).resolvingSheet(in: nil)?.bounds, rect)
        let pdf = QuestionSource(book: book, block: "handout", page: 2, bounds: rect, pageCoordinates: true)
        let target = try XCTUnwrap(pdf.destination(listen: false).resolvingSheet(in: pages))
        XCTAssertEqual(target.block, "handout")
        XCTAssertEqual(target.page, 2)
        XCTAssertTrue(target.pageCoordinates)
        XCTAssertNil(QuestionSheetAnchor(rect, in: nil))
        XCTAssertNil(QuestionSheetAnchor(rect.offsetBy(dx: 0, dy: NotePages.pitch), in: pages))
        XCTAssertNil(QuestionSheetAnchor(CGRect(x: 30, y: 1060, width: 30, height: 80), in: pages))
        let anchor = try XCTUnwrap(QuestionSheetAnchor(rect, in: pages))
        pages.sheets.append(pages.sheets[0])
        XCTAssertNil(anchor.resolve(in: pages))
        XCTAssertNil(QuestionSheetAnchor(rect, in: pages))
    }
}
