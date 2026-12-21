import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testStagedDocumentsCanRetryAfterNativeInkSettles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let canvas = CanvasController(store: BoardStore(url: folder.appending(path: "placement.mwpk")))
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        XCTAssertTrue(canvas.ready)
        for kind in [BlockKind.epub, .word, .presentation] {
            let item = BoardBlock(kind: kind, frame: CGRect(x: 0, y: 0, width: 360, height: 480),
                                  text: "one\u{c}two", mode: "single")
            let before = canvas.blocks.map(\.id)
            canvas.instrument = .pen
            canvas.canvasViewDidBeginUsingTool(canvas.canvas)
            canvas.canvasViewDidEndUsingTool(canvas.canvas)
            XCTAssertTrue(canvas.inkBusy)
            XCTAssertFalse(canvas.placeStagedBlock(item, centerNew: true))
            XCTAssertNotNil(canvas.issue)
            XCTAssertEqual(canvas.blocks.map(\.id), before)

            // The delegate schedules the end-of-stroke handoff on the main queue.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            XCTAssertFalse(canvas.inkBusy)
            canvas.issue = nil
            XCTAssertTrue(canvas.placeStagedBlock(item, centerNew: true))
            XCTAssertEqual(canvas.blocks.map(\.id), before + [item.id])
            XCTAssertNil(canvas.issue)
        }
    }

    @MainActor
    func testPreparedPDFPagesRetryAfterNativeInkAndZoomThenInsertOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Lesson.pdf")
        let original = retryHandout()
        try original.write(to: url)
        let candidate = try await Documents.loadForPlacement(url, ownedTemporaryCopy: true)
        let scope = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 1)
        let selection = DeskFileImportSelection(context: scope, canvas: "editor")

        let existing = BoardBlock(kind: .text, title: "Existing", frame: CGRect(x: 30, y: 40, width: 220, height: 90),
                                  text: "Keep these notes")
        let store = BoardStore(url: folder.appending(path: "notebook.mwpk"))
        var before = Board.notebook()
        before.pages?.sheets.append(.init(pattern: .grid))
        before.blocks = [existing]
        try store.save(before)
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        XCTAssertTrue(canvas.ready)
        XCTAssertEqual(canvas.currentPage, 0)
        let page = try XCTUnwrap(canvas.pdfInsertionPage)
        var pending = try XCTUnwrap(DeskPDFPageInsertion(candidate: candidate, selection: selection, destinationPage: page))

        canvas.canvasViewDidBeginUsingTool(canvas.canvas)
        canvas.canvasViewDidEndUsingTool(canvas.canvas)
        XCTAssertTrue(canvas.inkBusy)
        XCTAssertFalse(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        XCTAssertEqual(pending.status, .retry)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        XCTAssertEqual(pending.candidate.block.data, original)

        // Let the real delegate's end-of-stroke handoff complete, not a fixed-delay guess.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(canvas.inkBusy)
        XCTAssertTrue(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        XCTAssertFalse(pending.begin(canInsert: true)) // A second button tap while splitting is ignored.
        let files = try await NotebookBackup.background { try NotePages.splitPDF(candidate.block) }
        XCTAssertEqual(files.count, 2)

        canvas.beginBoardZoom(at: CGPoint(x: 200, y: 200))
        XCTAssertFalse(canvas.canInsertPendingPDFPages)
        XCTAssertFalse(try pending.commit(canInsert: canvas.canInsertPendingPDFPages) {
            XCTFail("A temporary rejection must not call the insertion transaction.")
            return try canvas.insertPages(files, after: page)
        })
        XCTAssertEqual(pending.status, .retry)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        canvas.endBoardZoom()
        canvas.showPage(1)
        XCTAssertEqual(canvas.currentPage, 1) // The next attempt must keep the original paper anchor.
        XCTAssertFalse(try canvas.insertPages(files, after: UUID()))
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)

        XCTAssertTrue(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        let destinationPage = pending.destinationPage
        XCTAssertTrue(try pending.commit(canInsert: canvas.canInsertPendingPDFPages) {
            try canvas.insertPages(files, after: destinationPage)
        })
        XCTAssertFalse(try pending.commit(canInsert: true) { try canvas.insertPages(files, after: page) })
        XCTAssertFalse(pending.begin(canInsert: true))
        XCTAssertEqual(pending.status, .inserted)
        let accepted = try XCTUnwrap(canvas.pages)
        XCTAssertEqual(accepted.sheets.count, 4)
        XCTAssertEqual(accepted.sheets[0].id, before.pages?.sheets[0].id)
        XCTAssertEqual(accepted.sheets[3].id, before.pages?.sheets[1].id)
        XCTAssertEqual(accepted.sheets[3].pattern, .grid)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(canvas.blocks.first?.text, existing.text)
        for (offset, file) in canvas.blocks.dropFirst().enumerated() {
            XCTAssertTrue(accepted.frame(offset + 1).contains(file.frame))
            XCTAssertTrue(try Documents.document(file.data).page(at: 0)?.string?.contains("Lesson \(offset + 1)") == true)
        }

        canvas.undo()
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        canvas.redo()
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(canvas.pages?.sheets, accepted.sheets)
        canvas.save()
        XCTAssertEqual(canvas.status, .saved)
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(reopened.pages?.sheets, accepted.sheets)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor
    func testSinglePageImportCanRejectAPlanWhenNativeInkMaterializesTheSpareSheet() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "late-ink.mwpk"))
        try store.save(Board.notebook())
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }

        let source = retryHandout(pages: 1)
        let candidate = try Documents.pdfForPlacement(named: "Single page.pdf", data: source)
        let block = NotePages.singleImportPage(candidate.block)
        let initial = try XCTUnwrap(canvas.pages)
        let virtual = initial.frame(initial.sheets.count)
        let points = (0...1).map { i in
            PKStrokePoint(location: CGPoint(x: virtual.midX + CGFloat(i) * 24, y: virtual.midY),
                          timeOffset: Double(i) * 0.02, size: CGSize(width: 5, height: 5),
                          opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let native = canvas.canvas
        // Write to PencilKit before the delegate delivers its pending drawing change.
        native.delegate = nil
        native.drawing = PKDrawing(strokes: [stroke])
        defer { native.delegate = canvas }
        XCTAssertTrue(canvas.hasUnreportedInk)
        XCTAssertTrue(canvas.canEditPages)

        XCTAssertFalse(try canvas.insertPages([block]))
        XCTAssertTrue(canvas.blocks.isEmpty)
        let settled = try XCTUnwrap(canvas.pages)
        XCTAssertEqual(settled.sheets.count, 2)
        let writtenSheet = try XCTUnwrap(settled.sheets.last)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)

        XCTAssertTrue(try canvas.insertPages([block]))
        XCTAssertEqual(canvas.pages?.sheets.count, 3)
        XCTAssertEqual(canvas.blocks.first?.id, block.id)
        XCTAssertEqual(canvas.blocks.first?.data, source)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)
        XCTAssertTrue(canvas.pages?.sheets.contains(writtenSheet) == true)
    }

    @MainActor
    func testPendingPDFPageInsertionBindsExactFileDestinationAndExpiry() throws {
        let clock = ContinuousClock()
        let now = clock.now
        let scope = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 8)
        let selection = DeskFileImportSelection(context: scope, canvas: "editor")
        let candidate = try Documents.pdfForPlacement(named: "Lesson.pdf", data: retryHandout())
        let page = UUID()
        let pending = try XCTUnwrap(DeskPDFPageInsertion(candidate: candidate, selection: selection,
                                                         destinationPage: page, now: now))
        func current(_ ticket: NotebookBackupTicket? = nil, canvas: String = "editor",
                     file: String? = nil, nonce: UUID? = nil, at time: ContinuousClock.Instant? = nil) -> Bool {
            pending.isCurrent(in: ticket ?? scope, canvas: canvas, offerID: file ?? candidate.block.id,
                              nonce: nonce ?? selection.id, now: time ?? now)
        }
        XCTAssertTrue(current())
        XCTAssertFalse(current(NotebookBackupTicket(book: UUID(), workspace: scope.workspace, generation: 8)))
        XCTAssertFalse(current(NotebookBackupTicket(book: scope.book, workspace: "other", generation: 8)))
        XCTAssertFalse(current(NotebookBackupTicket(book: scope.book, workspace: scope.workspace, generation: 9)))
        XCTAssertFalse(current(canvas: "reloaded-editor"))
        XCTAssertFalse(current(file: "replacement"))
        XCTAssertFalse(current(nonce: UUID()))
        XCTAssertFalse(current(at: pending.expiresAt))
        XCTAssertFalse(pending.isCurrent(in: scope, canvas: "editor", offerID: nil, nonce: nil, now: now))

        let protected = UIGraphicsPDFRendererFormat()
        protected.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-retry-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        let encrypted = try Documents.pdfForPlacement(named: "Protected.pdf", data: retryHandout(protected))
        XCTAssertFalse(encrypted.allowsPDFPageInsertion)
        XCTAssertNil(DeskPDFPageInsertion(candidate: encrypted, selection: selection, destinationPage: page, now: now))
    }

    @MainActor
    private func retryHandout(_ format: UIGraphicsPDFRendererFormat? = nil, pages: Int = 2) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 280),
                             format: format ?? UIGraphicsPDFRendererFormat()).pdfData { context in
            for number in 1...pages {
                context.beginPage()
                ("Lesson \(number)" as NSString).draw(at: CGPoint(x: 20, y: 40), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 16)
                ])
            }
        }
    }

    @MainActor
    func testEditableBackupRestoresIndependentPagesAndPreservesTheOriginalPDF() throws {
        let pages = NotePages(sheets: [.init(), .init()])
        let data = retryHandout()
        let handout = BoardBlock(kind: .pdf, frame: CGRect(x: 20, y: 40, width: 200, height: 300),
                                 data: data, pdfSizes: [CGSize(width: 200, height: 300), CGSize(width: 200, height: 300)])
        let text = BoardBlock(kind: .text, frame: CGRect(x: 30, y: pages.frame(1).minY + 60,
                                                         width: 120, height: 70), text: "Original")
        let board = Board(blocks: [handout, text], pages: pages)
        let bytes = try BoardStore.encode(board)
        var copy = try BoardStore.decode(bytes)
        XCTAssertEqual(copy.pages?.sheets.count, 2)
        XCTAssertEqual(copy.blocks.first?.data, data)
        XCTAssertEqual(copy.blocks.last?.text, "Original")
        copy.blocks[1].text = "Edited copy"
        let edited = try BoardStore.decode(BoardStore.encode(copy))
        XCTAssertEqual(edited.blocks.last?.text, "Edited copy")
        XCTAssertEqual(try BoardStore.decode(bytes).blocks.last?.text, "Original")
        XCTAssertEqual(PDFDocument(data: NoteRenderer(board, pages: pages).pdf())?.pageCount, 2)
    }
}
