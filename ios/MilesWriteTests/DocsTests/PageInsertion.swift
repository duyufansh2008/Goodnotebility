import PDFKit
import PencilKit
import XCTest
import UIKit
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
    func testPageToolbarSinglePDFKeepsItsPhysicalOriginAcrossNavigationAndReorder() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Single lesson.pdf")
        let original = retryHandout(pages: 1)
        try original.write(to: file)
        let candidate = try await Documents.loadForPlacement(file, ownedTemporaryCopy: true)
        XCTAssertTrue(candidate.allowsPDFPageInsertion)
        XCTAssertEqual(Documents.pageCount(candidate.block), 1)
        XCTAssertEqual(candidate.block.data, original)

        let a = NotePages.Sheet(pattern: .lines), b = NotePages.Sheet(pattern: .grid)
        let c = NotePages.Sheet(pattern: .dots)
        let sheets = NotePages(sheets: [a, b, c])
        let scope = NotebookBackupTicket(book: UUID(), workspace: "synthetic guest", generation: 11)
        let desk = "synthetic editor"

        func stroke(sheet: Int, x: CGFloat, y: CGFloat) -> PKStroke {
            let points = (0...1).map { (i: Int) in
                let point = CGPoint(x: x + CGFloat(24 * i), y: sheets.frame(sheet).minY + y + CGFloat(8 * i))
                return PKStrokePoint(location: point, timeOffset: Double(i) * 0.02, size: CGSize(width: 5, height: 5),
                                     opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        let marks = [stroke(sheet: 0, x: 112, y: 190), stroke(sheet: 1, x: 260, y: 330)]
        let page0 = sheets.frame(0)
        let before = Board(drawing: PKDrawing(strokes: marks), center: CGPoint(x: page0.midX, y: page0.midY), pages: sheets)

        func editor(_ name: String, _ initial: Board) throws -> (CanvasController, BoardStore) {
            let store = BoardStore(url: folder.appending(path: name + ".mwpk"), bookID: scope.book)
            try store.save(initial, sharePDF: false)
            let board = CanvasController(store: store)
            board.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
            board.view.layoutIfNeeded()
            if !board.ready { board.restore() }
            XCTAssertTrue(board.ready)
            return (board, store)
        }

        func received(_ origin: DeskFileImportSelection.Origin, fileURL: URL? = nil) -> DeskFileImportSelection {
            var picker = DeskFileImportSelection(context: scope, canvas: desk, origin: origin)
            XCTAssertTrue(picker.receive(fileURL ?? file, id: picker.id))
            return picker
        }

        func onA(_ board: CanvasController, fileURL: URL? = nil) throws -> DeskFileImportSelection {
            XCTAssertTrue(board.showPage(0, explicit: true))
            let page = try XCTUnwrap(board.pdfInsertionPage)
            XCTAssertEqual(page, a.id)
            return received(.file(page), fileURL: fileURL)
        }

        func verify(_ state: Board, ordering: [UUID], pdfAt: Int?) throws {
            let actual = try XCTUnwrap(state.pages)
            XCTAssertEqual(actual.sheets.map(\.id), ordering)
            let ink = state.drawing.strokes
            XCTAssertEqual(ink.count, 2)
            for (offset, page) in [a, b].enumerated() {
                let index = try XCTUnwrap(actual.sheets.firstIndex(where: { $0.id == page.id }))
                XCTAssertEqual(actual.sheets[index].pattern, page.pattern)
                let mark = try XCTUnwrap(ink.indices.contains(offset) ? ink[offset] : nil)
                XCTAssertTrue(actual.frame(index).contains(mark.renderBounds))
                let want = marks[offset].renderBounds, got = mark.renderBounds
                XCTAssertEqual(mark.path.count, marks[offset].path.count)
                XCTAssertEqual(got.minX, want.minX, accuracy: 0.25)
                XCTAssertEqual(got.minY - actual.frame(index).minY, want.minY - sheets.frame(offset).minY, accuracy: 0.25)
                XCTAssertEqual(got.size.width, want.size.width, accuracy: 0.25)
                XCTAssertEqual(got.size.height, want.size.height, accuracy: 0.25)
            }
            if let pdfAt {
                XCTAssertEqual(state.blocks.map(\.id), [candidate.block.id])
                let pdf = try XCTUnwrap(state.blocks.first)
                XCTAssertEqual(pdf.data, original)
                XCTAssertTrue(actual.frame(pdfAt).contains(pdf.frame))
                XCTAssertTrue(try Documents.document(pdf.data).page(at: 0)?.string?.contains("Lesson 1") == true)
            } else {
                XCTAssertTrue(state.blocks.isEmpty)
            }
        }

        let (board, store) = try editor("navigate", before)
        XCTAssertTrue(board.showPage(sheets.sheets.count, explicit: true))
        XCTAssertEqual(board.pdfInsertionPage, c.id) // The reserve anchors to the last real sheet.
        let picker = try onA(board)
        XCTAssertTrue(board.showPage(1, explicit: true))
        XCTAssertEqual(board.pdfInsertionPage, b.id)
        XCTAssertEqual(try picker.insertSinglePDF(candidate, into: board, current: scope,
                                                         canvas: desk, writerGeneration: scope.generation), .inserted)
        let newPage = try XCTUnwrap(board.pages?.sheets.dropFirst().first?.id)
        try verify(board.scene, ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)
        board.undo()
        try verify(board.scene, ordering: [a.id, b.id, c.id], pdfAt: nil)
        board.redo()
        try verify(board.scene, ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)
        board.save()
        XCTAssertEqual(board.status, .saved)
        try verify(store.load(), ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)

        // Unlike Files, a provider or clipboard transfer has no picker URL.
        // Resolve a real file only after navigation, then commit once at A.
        let (transfer, transferStore) = try editor("transfer", before)
        XCTAssertTrue(transfer.showPage(0, explicit: true))
        let target = DeskFileImportSelection(context: scope, canvas: desk, origin: .transfer(transfer.pdfInsertionPage))
        XCTAssertTrue(transfer.showPage(1, explicit: true))
        let late = try await Documents.loadForPlacement(file, ownedTemporaryCopy: true)
        XCTAssertEqual(try target.insertSinglePDF(late, into: transfer, current: scope,
                                                   canvas: desk, writerGeneration: nil), .retry)
        XCTAssertTrue(transfer.blocks.isEmpty)
        XCTAssertEqual(try target.insertSinglePDF(late, into: transfer, current: scope,
                                                   canvas: desk, writerGeneration: scope.generation), .inserted)
        let inserted = try XCTUnwrap(transfer.pages?.sheets.dropFirst().first?.id)
        let order = [a.id, inserted, b.id, c.id]
        XCTAssertEqual(transfer.pages?.sheets.map(\.id), order)
        transfer.undo()
        try verify(transfer.scene, ordering: [a.id, b.id, c.id], pdfAt: nil)
        transfer.redo()
        transfer.save()
        XCTAssertEqual(transfer.status, .saved)
        let restored = try transferStore.load()
        XCTAssertEqual(restored.pages?.sheets.map(\.id), order)
        XCTAssertEqual(restored.blocks.map(\.id), [late.block.id])
        XCTAssertEqual(restored.blocks.first?.data, original)
        XCTAssertEqual(restored.drawing.strokes.count, 2)

        let (reordered, _) = try editor("reorder", before)
        let movePicker = try onA(reordered)
        XCTAssertTrue(reordered.applyPageListAction(.move(a.id, by: 1, across: b.id)))
        XCTAssertTrue(reordered.showPage(0, explicit: true))
        XCTAssertEqual(reordered.pdfInsertionPage, b.id)
        XCTAssertEqual(try movePicker.insertSinglePDF(candidate, into: reordered, current: scope,
                                                             canvas: desk, writerGeneration: scope.generation), .inserted)
        let movedPDF = try XCTUnwrap(reordered.pages?.sheets.dropFirst(2).first?.id)
        try verify(reordered.scene, ordering: [b.id, a.id, movedPDF, c.id], pdfAt: 2)

        let (removed, _) = try editor("remove", before)
        let removedPicker = try onA(removed)
        XCTAssertTrue(removed.applyPageListAction(.delete(a.id)))
        XCTAssertTrue(removed.showPage(0, explicit: true))
        XCTAssertFalse(removed.containsPDFInsertionPage(a.id))
        do {
            // A detached controller cannot keep a first responder. Make sure
            // the failed insertion leaves the very same live editor in place.
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            let prior = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = removed
            window.makeKeyAndVisible()
            defer { window.isHidden = true; prior?.makeKey() }
            window.layoutIfNeeded()
            removed.instrument = .text
            removed.beginCanvasText(at: CGPoint(x: 160, y: 110))
            XCTAssertTrue(removed.typingOnCanvas)
            let input = try XCTUnwrap(removed.view.subviews.flatMap(\.subviews).first {
                $0.accessibilityIdentifier == "canvas-editor"
            } as? UITextView)
            XCTAssertTrue(input.window === window && input.isFirstResponder)
            XCTAssertEqual(try removedPicker.insertSinglePDF(candidate, into: removed, current: scope,
                                                                    canvas: desk, writerGeneration: scope.generation), .retry)
            XCTAssertTrue(removed.typingOnCanvas, "Refusal must precede settling the unrelated editor.")
            XCTAssertTrue(input.window === window && input.isFirstResponder)
            XCTAssertEqual(removed.pages?.sheets.map(\.id), [b.id, c.id])
            XCTAssertTrue(removed.blocks.isEmpty)
            XCTAssertEqual(removed.drawing.strokes.count, 1)
            removed.finishCanvasText(cancel: true)
        }

        let (empty, _) = try editor("initial", Board.notebook())
        let initialPage = try XCTUnwrap(empty.pdfInsertionPage)
        let initialPicker = received(.file(initialPage))
        let freshGeneration = NotebookBackupTicket(book: scope.book, workspace: scope.workspace, generation: 12)
        let otherWorkspace = NotebookBackupTicket(book: scope.book, workspace: "synthetic other", generation: scope.generation)
        let otherBook = NotebookBackupTicket(book: UUID(), workspace: scope.workspace, generation: scope.generation)
        let refused: [(NotebookBackupTicket, String, UInt64?)] = [
            (scope, desk, nil),
            (freshGeneration, desk, freshGeneration.generation),
            (otherWorkspace, desk, scope.generation),
            (otherBook, desk, scope.generation),
            (scope, "reopened editor", scope.generation)
        ]
        for (context, canvas, writer) in refused {
            XCTAssertEqual(try initialPicker.insertSinglePDF(candidate, into: empty, current: context,
                                                                    canvas: canvas, writerGeneration: writer), .retry)
        }
        let noOrigin = received(.file(nil))
        XCTAssertEqual(try noOrigin.insertSinglePDF(candidate, into: empty, current: scope,
                                                          canvas: desk, writerGeneration: scope.generation), .retry)
        var cancelled = DeskFileImportSelection(context: scope, canvas: desk, origin: .file(initialPage))
        XCTAssertTrue(cancelled.receive(nil, id: cancelled.id))
        XCTAssertEqual(try cancelled.insertSinglePDF(candidate, into: empty, current: scope,
                                                            canvas: desk, writerGeneration: scope.generation), .retry)
        let normal = received(.ordinary)
        XCTAssertEqual(try normal.insertSinglePDF(candidate, into: empty, current: scope,
                                                        canvas: desk, writerGeneration: scope.generation), .useExistingPlacement)
        let protected = UIGraphicsPDFRendererFormat()
        protected.documentInfo = [kCGPDFContextOwnerPassword as String: "synthetic-office",
                                  kCGPDFContextAllowsCopying as String: false]
        let protectedFile = folder.appending(path: "Protected.pdf")
        let protectedBytes = retryHandout(protected, pages: 1)
        try protectedBytes.write(to: protectedFile)
        let protectedSingle = try await Documents.loadForPlacement(protectedFile, ownedTemporaryCopy: true)
        let originalProtected = try Documents.document(protectedSingle.block.data)
        XCTAssertEqual(originalProtected.pageCount, 1)
        XCTAssertTrue(originalProtected.isEncrypted)
        XCTAssertFalse(originalProtected.allowsCopying)
        XCTAssertFalse(protectedSingle.allowsPDFPageInsertion)
        let (protectedBoard, _) = try editor("retain-protection", before)
        let protectedPicker = try onA(protectedBoard, fileURL: protectedFile)
        XCTAssertTrue(protectedBoard.showPage(1, explicit: true))
        XCTAssertEqual(protectedBoard.pdfInsertionPage, b.id)
        XCTAssertEqual(try protectedPicker.insertSinglePDF(protectedSingle, into: protectedBoard, current: scope,
                                                                  canvas: desk, writerGeneration: scope.generation), .inserted)
        let protectedPages = try XCTUnwrap(protectedBoard.pages)
        XCTAssertEqual(protectedPages.sheets.count, 4)
        XCTAssertEqual(protectedPages.sheets.first?.id, a.id)
        XCTAssertEqual(protectedPages.sheets.dropFirst(2).map(\.id), [b.id, c.id])
        XCTAssertEqual(protectedBoard.blocks.map(\.id), [protectedSingle.block.id])
        let embedded = try XCTUnwrap(protectedBoard.blocks.first)
        XCTAssertTrue(protectedPages.frame(1).contains(embedded.frame))
        XCTAssertEqual(embedded.data, protectedBytes)
        let retained = try Documents.document(embedded.data)
        XCTAssertEqual(retained.pageCount, originalProtected.pageCount)
        XCTAssertEqual(retained.isEncrypted, originalProtected.isEncrypted)
        XCTAssertEqual(retained.allowsCopying, originalProtected.allowsCopying)
        XCTAssertEqual(retained.allowsDocumentAssembly, originalProtected.allowsDocumentAssembly)
        XCTAssertEqual(try Data(contentsOf: protectedFile), protectedBytes)

        let multi = try Documents.pdfForPlacement(named: "Multiple.pdf", data: retryHandout())
        XCTAssertEqual(try initialPicker.insertSinglePDF(multi, into: empty, current: scope,
                                                                canvas: desk, writerGeneration: scope.generation), .useExistingPlacement)
        XCTAssertEqual(empty.pages?.sheets.map(\.id), [initialPage])
        XCTAssertTrue(empty.blocks.isEmpty)
        XCTAssertFalse(empty.undoManager?.canUndo == true)
        XCTAssertEqual(try initialPicker.insertSinglePDF(candidate, into: empty, current: scope,
                                                               canvas: desk, writerGeneration: scope.generation), .inserted)
        XCTAssertEqual(empty.pages?.sheets.count, 1) // The first harmless import still replaces blank paper.
        XCTAssertEqual(empty.blocks.map(\.id), [candidate.block.id])
        XCTAssertEqual(empty.blocks.first?.data, original)
        XCTAssertEqual(try Data(contentsOf: file), original)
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
