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

#if DEBUG
extension DocsTests {
    @MainActor
    func testSelectedPDFInkChecksExactPageAndWriterBeforePublishingAndSurvivesUndoRedo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Notebook.mwpk")
        let bookID = UUID()
        var store = BoardStore(url: url, bookID: bookID)
        let rect = CGRect(x: 0, y: 0, width: 260, height: 330)
        func pdf(_ titles: [String]) -> Data {
            UIGraphicsPDFRenderer(bounds: rect).pdfData { output in
                for title in titles {
                    output.beginPage()
                    (title as NSString).draw(at: CGPoint(x: 15, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
                }
            }
        }
        func mark(_ color: UIColor, x: CGFloat, y: CGFloat, opacity: CGFloat = 1) -> PKStroke {
            let points = (0..<4).map { (i: Int) in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(8 * i), y: y), timeOffset: Double(i) / 60,
                              size: CGSize(width: 4, height: 4), opacity: opacity, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: color),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(y))))
        }
        let original = pdf(["SOURCE ONE", "SOURCE TWO"])
        let otherBytes = pdf(["DIFFERENT ONE", "DIFFERENT TWO"])
        var a = BoardBlock(kind: .pdf, title: "Lesson.pdf", frame: rect.offsetBy(dx: 3900, dy: 3900),
                           data: original, pdfSizes: [rect.size, rect.size])
        a.mode = "single"
        a.page = 1
        a.pageInk = [1: PKDrawing(strokes: [mark(.blue, x: 45, y: 95)]).dataRepresentation()]
        var b = BoardBlock(kind: .pdf, title: "Lesson.pdf", frame: rect.offsetBy(dx: 2200, dy: 2700),
                           data: otherBytes, pdfSizes: [rect.size, rect.size])
        b.mode = "single"
        let transform = try XCTUnwrap(Documents.tutorPDFLayout(page: 1, in: a)).toWorld
        let selectedDisplay = CGRect(x: 110, y: 183, width: 108, height: 72)
        let selected = selectedDisplay.applying(transform)
        // This synthetic original has a zero-origin, nonrotated PDF page.
        // Its known display box maps Y-down points to PDFKit's Y-up space.
        let selectedPDF = CGRect(x: selectedDisplay.minX, y: rect.height - selectedDisplay.maxY,
                                 width: selectedDisplay.width, height: selectedDisplay.height)
        let sourceBaseline = try Documents.document(Documents.annotatedPDF(a, drawing: PKDrawing()))
        let baselineLeaf = try XCTUnwrap(sourceBaseline.page(at: 1))
        XCTAssertEqual(baselineLeaf.annotations.count, 1)
        let oldBounds = try XCTUnwrap(baselineLeaf.annotations.first).bounds
        let addition = PKDrawing(strokes: [mark(.red, x: 138, y: 217)])
        var initial = Board()
        initial.center = CGPoint(x: 130, y: 160).applying(transform)
        initial.blocks = [b, a]
        try store.save(initial, sharePDF: false)
        let initialReceipt = try store.journalFiles()
        let initialFile = try Data(contentsOf: url)
        let stop = ReaderCheckpointRejection()
        store.beforeWrite = { point in try stop.check(point) }
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        XCTAssertTrue(canvas.ready)
        let liveA = try XCTUnwrap(canvas.blocks.first { $0.id == a.id })
        let initialBlocks = canvas.blocks
        let initialDrawing = canvas.drawing
        XCTAssertEqual(liveA.data, original)
        XCTAssertEqual(liveA.page, 1)
        XCTAssertEqual(canvas.drawing.strokes.count, 1) // Existing pageInk was restored by the real loader.
        let startingRegion = canvas.visible
        let startingRevision = canvas.savedContentRevision

        func attempt(leaf: Int = 1, region: CGRect? = nil, previewSource: BoardBlock? = nil,
                     ink: PKDrawing? = nil, owns: @escaping @MainActor () -> Bool) -> CanvasPDFAnnotationAttempt {
            let site = CanvasPDFAnnotationAttempt.Site(
                editor: ObjectIdentifier(canvas), notebook: bookID, checkpointURL: url.standardizedFileURL,
                source: previewSource ?? canvas.blocks.first(where: { $0.id == a.id }) ?? liveA,
                leaf: leaf, revision: canvas.contentRevision, viewport: canvas.visible,
                zoom: canvas.canvas.zoomScale, beforeInk: canvas.drawing, selectedWorld: region ?? selected)
            return .init(site: site, displayInk: ink ?? addition, ownsConfirmation: owns)
        }

        func assertFailure(_ input: CanvasPDFAnnotationAttempt, _ expected: CanvasController.SelectedPDFInkError,
                           file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try canvas.checkpointSelectedPDFInk(input), file: file, line: line) { error in
                XCTAssertEqual(error as? CanvasController.SelectedPDFInkError, expected, file: file, line: line)
            }
        }

        func cold() -> BoardStore { BoardStore(url: url, bookID: bookID) }

        func verifyExport(_ persisted: Board, secondCount: Int, cursor: Int = 1, otherCursor: Int = 0) throws {
            let source = try XCTUnwrap(persisted.blocks.first { $0.id == a.id })
            let other = try XCTUnwrap(persisted.blocks.first { $0.id == b.id })
            XCTAssertEqual(source.data, original)
            XCTAssertEqual(source.page, cursor)
            XCTAssertEqual(other.id, b.id)
            XCTAssertEqual(other.data, otherBytes)
            XCTAssertEqual(other.title, b.title)
            XCTAssertEqual(other.page, otherCursor)
            XCTAssertNil(other.pageInk)
            let originalDocument = try Documents.document(original)
            let result = try Documents.document(Documents.annotatedPDF(source, drawing: persisted.drawing,
                                                 above: Documents.blocksAbove(a.id, in: persisted.blocks)))
            let sameNameResult = try Documents.document(Documents.annotatedPDF(other, drawing: persisted.drawing,
                                                         above: Documents.blocksAbove(b.id, in: persisted.blocks)))
            XCTAssertEqual(result.pageCount, 2)
            XCTAssertEqual(sameNameResult.pageCount, 2)
            let first = try XCTUnwrap(result.page(at: 0)), second = try XCTUnwrap(result.page(at: 1))
            XCTAssertTrue(first.string?.contains("SOURCE ONE") == true)
            XCTAssertTrue(second.string?.contains("SOURCE TWO") == true)
            let otherFirst = try XCTUnwrap(sameNameResult.page(at: 0))
            let otherSecond = try XCTUnwrap(sameNameResult.page(at: 1))
            XCTAssertTrue(otherFirst.string?.contains("DIFFERENT ONE") == true)
            XCTAssertTrue(otherSecond.string?.contains("DIFFERENT TWO") == true)
            XCTAssertTrue(first.annotations.isEmpty)
            XCTAssertTrue(otherFirst.annotations.isEmpty && otherSecond.annotations.isEmpty)
            XCTAssertEqual(second.annotations.count, secondCount)
            XCTAssertTrue(second.annotations.allSatisfy { $0.type == "Ink" })
            let originalLeaf = try XCTUnwrap(originalDocument.page(at: 1))
            XCTAssertEqual(second.bounds(for: .cropBox), originalLeaf.bounds(for: .cropBox))
            let outside = second.annotations.filter { !selectedPDF.intersects($0.bounds) }
            XCTAssertEqual(outside.count, 1)
            let old = try XCTUnwrap(outside.first).bounds
            XCTAssertEqual(old.minX, oldBounds.minX, accuracy: 0.5)
            XCTAssertEqual(old.minY, oldBounds.minY, accuracy: 0.5)
            XCTAssertEqual(old.width, oldBounds.width, accuracy: 0.5)
            XCTAssertEqual(old.height, oldBounds.height, accuracy: 0.5)
            if secondCount == 2 {
                let inside = second.annotations.filter { selectedPDF.contains($0.bounds) }
                XCTAssertEqual(inside.count, 1, "All of the added Ink is inside the selected native PDF rectangle")
            }
        }

        // Local component admissions only, not a stand-in for a Tutor issuer.
        var ownerAllows = false
        let retired = attempt { ownerAllows }
        assertFailure(retired, .stale)
        ownerAllows = true
        assertFailure(retired, .stale)
        let faint = PKDrawing(strokes: [mark(.red, x: 138, y: 217, opacity: 0.95)])
        assertFailure(attempt(ink: faint) { true }, .unsupportedPlacement)
        var checks = 0
        assertFailure(attempt { checks += 1; return checks == 1 }, .stale)
        XCTAssertEqual(checks, 2, "The same local selection must still be authorized at the actual write")
        var replacedPreview = liveA
        replacedPreview.data = otherBytes
        assertFailure(attempt(previewSource: replacedPreview) { ownerAllows }, .stale)
        assertFailure(attempt(leaf: 0) { ownerAllows }, .unsupportedPlacement)
        assertFailure(attempt(region: CGRect(x: 20, y: 20, width: 60, height: 60).applying(transform)) { ownerAllows },
                      .unsupportedPlacement)
        let unconfirmed = attempt { ownerAllows }
        stop.arm() // Real pre-replacement fault; the product caller cannot assume all such errors are pre-replacement.
        assertFailure(unconfirmed, .commitUnconfirmed)
        assertFailure(unconfirmed, .stale)
        XCTAssertEqual(try Data(contentsOf: url), initialFile)
        XCTAssertEqual(try cold().journalFiles(), initialReceipt)
        XCTAssertEqual(canvas.savedContentRevision, startingRevision)
        XCTAssertEqual(canvas.blocks, initialBlocks)
        XCTAssertEqual(canvas.drawing.strokes.count, initialDrawing.strokes.count)
        XCTAssertTrue(BoardStore.hasPrefix(canvas.drawing.strokes, initialDrawing))
        XCTAssertFalse(canvas.history.canUndo)
        XCTAssertTrue(canvas.durableChanges.isEmpty)
        try verifyExport(cold().load(), secondCount: 1)

        // The test has verified current old bytes; use a new manual admission.
        canvas.history.groupsByEvent = false
        canvas.history.beginUndoGrouping()
        let acknowledged: NotebookChangeSet.Commit
        do { acknowledged = try canvas.checkpointSelectedPDFInk(attempt { ownerAllows }) }
        catch { canvas.history.endUndoGrouping(); throw error }
        canvas.history.endUndoGrouping()
        XCTAssertEqual(acknowledged.after, try cold().journalFiles())
        XCTAssertEqual(canvas.durableChanges.last?.commit.after, acknowledged.after)
        XCTAssertEqual(canvas.visible, startingRegion)
        XCTAssertTrue(canvas.history.canUndo)
        XCTAssertEqual(canvas.drawing.strokes.count, 1) // No second copy of newly parked ink in the world drawing.
        try verifyExport(cold().load(), secondCount: 2)

        // The real continuous PDF viewport advances its reading cursor
        // without creating a separate Undo. Both history directions must
        // edit leaf 2 while the reader stays on leaf 1.
        XCTAssertTrue(liveA.continuousPDF)
        let firstTransform = try XCTUnwrap(Documents.tutorPDFLayout(page: 0, in: liveA)).toWorld
        canvas.go(to: CGPoint(x: 130, y: 160).applying(firstTransform), animated: false)
        canvas.trackPDFPage()
        XCTAssertEqual(canvas.hit(canvas.boardCenter, reading: true)?.id, a.id)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == a.id })?.page, 0)
        let neighborViewport = canvas.visible
        canvas.undo()
        XCTAssertTrue(canvas.history.canRedo)
        XCTAssertFalse(canvas.history.canUndo)
        XCTAssertEqual(canvas.visible, neighborViewport)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == a.id })?.page, 0)
        canvas.save()
        try verifyExport(cold().load(), secondCount: 1, cursor: 0)
        canvas.redo()
        XCTAssertTrue(canvas.history.canUndo)
        XCTAssertFalse(canvas.history.canRedo)
        XCTAssertEqual(canvas.visible, neighborViewport)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == a.id })?.page, 0)
        canvas.save()
        try verifyExport(cold().load(), secondCount: 2, cursor: 0)
        let reopened = CanvasController(store: cold())
        reopened.view.frame = canvas.view.frame
        reopened.view.layoutIfNeeded()
        if !reopened.ready { reopened.restore() }
        XCTAssertTrue(reopened.ready)
        XCTAssertEqual(reopened.drawing.strokes.count, 2) // Real loader restores this page's two edits only once.
        try verifyExport(reopened.scene, secondCount: 2, cursor: 0)

        // A second, same-named continuous attachment has independent
        // coordinates and cursor. Merely going to its second physical leaf
        // must not steal the original annotation's native Undo or Redo.
        let liveB = try XCTUnwrap(canvas.blocks.first(where: { $0.id == b.id }))
        XCTAssertTrue(liveB.continuousPDF)
        let bSecond = try XCTUnwrap(Documents.tutorPDFLayout(page: 1, in: liveB)).toWorld
        canvas.go(to: CGPoint(x: 130, y: 160).applying(bSecond), animated: false)
        canvas.trackPDFPage()
        let currentHit = canvas.hit(canvas.boardCenter, reading: true)
        XCTAssertEqual(currentHit?.id, b.id)
        XCTAssertEqual(currentHit?.page, 1)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == b.id })?.page, 1)
        let secondPDFViewport = canvas.visible
        canvas.undo()
        XCTAssertTrue(canvas.history.canRedo)
        XCTAssertFalse(canvas.history.canUndo)
        XCTAssertEqual(canvas.visible, secondPDFViewport)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == b.id })?.page, 1)
        canvas.save()
        try verifyExport(cold().load(), secondCount: 1, cursor: 0, otherCursor: 1)
        canvas.redo()
        XCTAssertTrue(canvas.history.canUndo)
        XCTAssertFalse(canvas.history.canRedo)
        XCTAssertEqual(canvas.visible, secondPDFViewport)
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == b.id })?.page, 1)
        canvas.save()
        try verifyExport(cold().load(), secondCount: 2, cursor: 0, otherCursor: 1)

        canvas.go(to: initial.center, animated: false)
        canvas.trackPDFPage()
        XCTAssertEqual(canvas.blocks.first(where: { $0.id == a.id })?.page, 1)
        canvas.save()
        // Use a distinct eligible region so the attempted write reaches CAS,
        // rather than being rejected earlier for colliding with the new Ink.
        let anotherRegion = CGRect(x: 110, y: 245, width: 108, height: 64).applying(transform)
        let anotherInk = PKDrawing(strokes: [mark(.red, x: 138, y: 273)])
        let stale = attempt(region: anotherRegion, ink: anotherInk) { ownerAllows }
        let competing = cold()
        var different = try competing.load()
        let index = try XCTUnwrap(different.blocks.firstIndex { $0.id == a.id })
        different.blocks[index].title = "Written by the other editor"
        try competing.save(different, sharePDF: false)
        let racingBytes = try Data(contentsOf: url)
        assertFailure(stale, .checkpointConflict)
        assertFailure(stale, .stale)
        XCTAssertEqual(try Data(contentsOf: url), racingBytes)
        XCTAssertEqual(try cold().load().blocks.first(where: { $0.id == a.id })?.title, "Written by the other editor")
    }
}
#endif
