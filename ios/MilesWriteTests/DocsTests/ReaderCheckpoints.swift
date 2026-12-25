import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    func testMarkupDraftIsWorkspaceDocumentPageAndRevisionScoped() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentMarkupDrafts(directory: directory)
        let bytes = Data([1, 2, 3])
        let key = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 2, source: bytes)
        let another = DocumentMarkupDrafts.key(scope: "second", document: "doc", page: 2, source: bytes)
        let otherPage = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 3, source: bytes)
        let replaced = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 2, source: Data([1, 2]))
        let revision = DocumentMarkupDrafts.digest(nil)
        let different = DocumentMarkupDrafts.digest(bytes)
        let draft = DocumentMarkupDrafts.Payload(base: revision, ink: bytes)
        try await store.write(draft, key: key)
        let reopened = DocumentMarkupDrafts(directory: directory)
        let restored = try await reopened.read(key, base: revision)
        XCTAssertEqual(restored, draft)
        for differentKey in [another, otherPage, replaced] {
            let unrelated = try await reopened.read(differentKey, base: revision)
            XCTAssertNil(unrelated)
        }
        let stale = try await reopened.read(key, base: different)
        XCTAssertNil(stale)
        // Erasing all ink still has a draft; it is not the same as no draft.
        let empty = DocumentMarkupDrafts.Payload(base: revision, ink: nil)
        try await reopened.write(empty, key: key)
        let erased = try await reopened.read(key, base: revision)
        XCTAssertEqual(erased, empty)
        try await reopened.remove(key, base: revision)
        let discarded = try await reopened.read(key, base: revision)
        XCTAssertNil(discarded)

        let consumed = DocumentMarkupDrafts.Payload(base: revision, ink: bytes, commitID: UUID())
        let replacement = DocumentMarkupDrafts.Payload(base: revision, ink: bytes, commitID: UUID())
        try await reopened.write(replacement, key: key)
        try await reopened.remove(key, matching: consumed)
        let preserved = try await reopened.read(key, base: revision)
        XCTAssertEqual(preserved, replacement, "A successful older write must not remove another draft, even with identical ink")
    }
}

#if DEBUG
extension DocsTests {
    /// A one-time rejection for this test notebook only; production is never
    /// given a fault toggle, and the owner's notes are not used.
    private final class ReaderCheckpointRejection: @unchecked Sendable {
        private let lock = NSLock()
        private var reject = false

        func arm() { lock.withLock { reject = true } }

        func check(_ point: BoardStore.WritePoint) throws {
            guard case .checkpoint = point else { return }
            let first = lock.withLock {
                let first = reject
                reject = false
                return first
            }
            if first { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    @MainActor
    func testReaderMarkupKeepsDraftUntilExactNotebookCheckpointAndExportsThatPage() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Reader.mwpk")
        var store = BoardStore(url: url, bookID: UUID())
        let rect = CGRect(x: 0, y: 0, width: 260, height: 330)
        let original = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for title in ["PAGE ONE", "PAGE TWO"] {
                context.beginPage()
                (title as NSString).draw(at: CGPoint(x: 15, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        let file = BoardBlock(kind: .pdf, title: "Handout.pdf", frame: rect.offsetBy(dx: 3900, dy: 3900),
                              data: original, pdfSizes: [rect.size, rect.size])
        func mark(_ color: UIColor, at point: CGPoint, width: CGFloat) -> PKStroke {
            let points = (0..<4).map {
                PKStrokePoint(location: CGPoint(x: point.x + CGFloat($0) * width / 3, y: point.y),
                              timeOffset: Double($0) / 60, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: color),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(point.y))))
        }

        var secondPage = file
        secondPage.page = 1
        let firstRect = try XCTUnwrap(PDFPageStrip.currentPlacement(in: file)).page
        let secondRect = try XCTUnwrap(PDFPageStrip.currentPlacement(in: secondPage)).page
        let oldFirst = mark(.blue, at: CGPoint(x: firstRect.minX + 40, y: firstRect.minY + 70), width: 25)
        let oldSecond = mark(.green, at: CGPoint(x: secondRect.minX + 40, y: secondRect.minY + 70), width: 55)
        var initial = Board(drawing: PKDrawing(strokes: [oldFirst, oldSecond]))
        initial.blocks = [file]
        try store.save(initial, sharePDF: false)
        let before = try store.journalFiles()
        let stop = ReaderCheckpointRejection()
        store.beforeWrite = { point in try stop.check(point) }
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        let live = try XCTUnwrap(canvas.blocks.first)
        let originalUndo = canvas.canUndo
        let revision = canvas.savedContentRevision
        var displayed = try canvas.beginReading(live)
        let surface = canvas.canvas
        let viewport = surface.bounds
        canvas.setReaderCover(true)
        XCTAssertTrue(canvas.view.accessibilityElementsHidden)
        XCTAssertTrue(surface.isHidden)
        XCTAssertFalse(surface.isAccessibilityElement)
        XCTAssertTrue(surface.accessibilityElementsHidden)
        XCTAssertTrue(surface.superview === canvas.view)
        XCTAssertEqual(surface.bounds, viewport)
        displayed.page = 1
        let target = displayed

        let ink = PKDrawing(strokes: [mark(.red, at: CGPoint(x: 116, y: 205), width: 32)]).dataRepresentation()
        let unchangedOutput = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        func markBounds(_ document: PDFDocument, page: Int) throws -> CGRect {
            let leaf = try XCTUnwrap(document.page(at: page))
            XCTAssertFalse(leaf.annotations.isEmpty)
            return leaf.annotations.reduce(CGRect.null) { $0.union($1.bounds) }
        }
        func sameBounds(_ actual: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.width, expected.width, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.height, expected.height, accuracy: 1, file: file, line: line)
        }
        let unchangedFirst = try markBounds(unchangedOutput, page: 0)
        let oldSecondBounds = try markBounds(unchangedOutput, page: 1)
        let draftFolder = folder.appending(path: "Drafts", directoryHint: .isDirectory)
        let drafts = DocumentMarkupDrafts(directory: draftFolder)
        let base = DocumentMarkupDrafts.digest(target.markupInk?[1])
        let key = DocumentMarkupDrafts.key(scope: "synthetic-notebook", document: file.id, page: 1, source: original)

        do {
            try await ReaderMarkupSave.perform(ink, key: key, base: base, drafts: drafts) {
                stop.arm()
                displayed = try ReaderMarkupSave.confirm(ink, target: target, displayed: displayed, commit: canvas.commitReaderMarkup)
            }
            XCTFail("A rejected notebook checkpoint must not confirm the reader's new version")
        } catch ReaderMarkupSave.Failure.notebook(let error) {
            guard case .some(.write(.space)) = error as? ReaderMarkupCommitError else { throw error }
            // The draft must already be durable when this exact checkpoint fails.
        } catch { throw error }

        let recovered = try await DocumentMarkupDrafts(directory: draftFolder).read(key, base: base)
        XCTAssertEqual(recovered?.ink, ink)
        XCTAssertEqual(try store.journalFiles(), before)
        XCTAssertEqual(canvas.savedContentRevision, revision)
        XCTAssertEqual(canvas.blocks, [live])
        XCTAssertEqual(canvas.canUndo, originalUndo)
        XCTAssertEqual(displayed, target)
        let stillOld = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        sameBounds(try markBounds(stillOld, page: 0), unchangedFirst)
        sameBounds(try markBounds(stillOld, page: 1), oldSecondBounds)

        var otherPage = displayed
        otherPage.page = 0
        XCTAssertThrowsError(try ReaderMarkupSave.confirm(ink, target: target, displayed: otherPage,
                                                          commit: canvas.commitReaderMarkup))
        XCTAssertEqual(try store.journalFiles(), before)

        try await ReaderMarkupSave.perform(ink, key: key, base: base, drafts: drafts) {
            displayed = try ReaderMarkupSave.confirm(ink, target: target, displayed: displayed, commit: canvas.commitReaderMarkup)
        }
        let after = try store.journalFiles()
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(canvas.durableChanges.last?.commit.after, after)
        XCTAssertGreaterThan(canvas.savedContentRevision, revision)
        XCTAssertEqual(displayed.markupInk?[1], ink)
        XCTAssertTrue(canvas.canUndo)

        // This reopen needs neither a later reader dismissal nor a page jump.
        let reopened = try BoardStore(url: url, bookID: store.bookID).load()
        let reloaded = try XCTUnwrap(reopened.blocks.first)
        XCTAssertEqual(reloaded.id, file.id)
        XCTAssertEqual(reloaded.page, 1)
        XCTAssertEqual(reloaded.data, original)
        XCTAssertEqual(reopened.center.y, secondRect.midY, accuracy: 1)
        let readerOutput = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        let reopenedOutput = try Documents.document(Documents.annotatedPDF(reloaded, drawing: reopened.drawing))
        let newSecondBounds = try markBounds(readerOutput, page: 1)
        XCTAssertNotEqual(oldSecondBounds, newSecondBounds)
        for output in [readerOutput, reopenedOutput] {
            XCTAssertEqual(output.pageCount, 2)
            let first = try XCTUnwrap(output.page(at: 0))
            let second = try XCTUnwrap(output.page(at: 1))
            XCTAssertTrue(first.string?.contains("PAGE ONE") == true)
            XCTAssertTrue(second.string?.contains("PAGE TWO") == true)
            sameBounds(try markBounds(output, page: 0), unchangedFirst)
            sameBounds(try markBounds(output, page: 1), newSecondBounds)
        }

        canvas.setReaderCover(false)
        XCTAssertFalse(canvas.view.accessibilityElementsHidden)
        XCTAssertTrue(surface === canvas.canvas)
        XCTAssertFalse(surface.isHidden)
        XCTAssertTrue(surface.isAccessibilityElement)
        XCTAssertFalse(surface.accessibilityElementsHidden)
        canvas.finishReading(displayed)
        canvas.undo()
        canvas.save()
        let undone = try store.load()
        let undoneFile = try XCTUnwrap(undone.blocks.first)
        XCTAssertEqual(undoneFile.page, 1)
        let undoneOutput = try Documents.document(Documents.annotatedPDF(undoneFile, drawing: undone.drawing))
        sameBounds(try markBounds(undoneOutput, page: 0), unchangedFirst)
        sameBounds(try markBounds(undoneOutput, page: 1), oldSecondBounds)
        let stale = try await DocumentMarkupDrafts(directory: draftFolder).read(key, base: base)
        XCTAssertNil(stale, "Undo must not revive a draft already consumed by a successful Save")

        let current = try XCTUnwrap(canvas.blocks.first)
        var outdatedReader = try canvas.beginReading(current)
        outdatedReader.notes[1] = "Only in the old reader"
        let newOriginal = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            context.beginPage()
            context.beginPage()
        }
        var replacedInSameNotebook = current
        replacedInSameNotebook.data = newOriginal
        canvas.change(current.id, to: replacedInSameNotebook)
        XCTAssertThrowsError(try canvas.commitReaderMarkup(from: outdatedReader, ink: ink))
        canvas.finishReading(outdatedReader)
        canvas.save()
        let final = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(final.id, current.id)
        XCTAssertEqual(final.data, newOriginal, "Closing the obsolete reader must not restore the earlier PDF")
        XCTAssertNil(final.notes[1])
    }
}
#endif
