#if DEBUG
import os
import PencilKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    private func waitForRaster(_ task: Task<Void, Never>, _ name: String) async throws {
        let finished = XCTestExpectation(description: name)
        Task {
            await task.value
            finished.fulfill()
        }
        guard await XCTWaiter.fulfillment(of: [finished], timeout: 5) == .completed else {
            task.cancel()
            XCTFail("Unfinished PDF task: \(name)")
            throw CancellationError()
        }
    }

    @MainActor
    func testShelfCancelsWaitingPDFNeighbourAndResumesWithoutDiscardingVisiblePageOrUndo() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "Test.mwpk"))
        let frame = CGRect(x: 3900, y: 3500, width: 400, height: 600)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for color in [UIColor.blue, .orange] {
                context.beginPage()
                context.cgContext.setFillColor(color.cgColor)
                context.cgContext.fill(bounds)
            }
        }
        let file = BoardBlock(kind: .pdf, title: "Handout", frame: frame, data: bytes,
                              pdfSizes: [frame.size, frame.size])
        try store.save(Board(center: file.focusCenter, blocks: [file], paper: .plain))

        // Hold the real one-at-a-time permit. Observe actual contention, not a
        // sleep or an assumption about task priority on the simulator.
        let queued = XCTestExpectation(description: "Offscreen page waiting for a permit")
        let requeued = XCTestExpectation(description: "Same page waiting after reopening")
        var reopening = false
        let scheduler = LocalWorkScheduler(neighbourWaitProbe: {
            if reopening { requeued.fulfill() } else { queued.fulfill() }
        })
        try await scheduler.beginNeighbourPDF()
        var held = true
        defer { if held { scheduler.endNeighbourPDF() } }
        let starts = OSAllocatedUnfairLock(initialState: [Int]())
        let worker = DocumentRasterizer { page in starts.withLock { $0.append(page) } }

        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        let center = board.boardCenter
        let neighbourFrame = try XCTUnwrap(PDFPageStrip(file).pages.last?.rect)
        XCTAssertFalse(board.visible.intersects(neighbourFrame))
        let tiles = board.view.subviews.flatMap { $0.subviews }.compactMap { $0 as? PDFPageTile }
        let first = try XCTUnwrap(tiles.first { $0.accessibilityLabel == "Handout · 1" })
        let second = try XCTUnwrap(tiles.first { $0.accessibilityLabel == "Handout · 2" })
        defer { for tile in tiles { tile.cancel() } }
        // Still on the main actor, before either newly mounted tile can start.
        for tile in tiles { tile.renderFixture = (scheduler, worker) }
        let visible = try XCTUnwrap(first.renderTask)
        let waiting = try XCTUnwrap(second.renderTask)
        let admitted = await XCTWaiter.fulfillment(of: [queued], timeout: 5)
        XCTAssertEqual(admitted, .completed)
        try await waitForRaster(visible, "Visible page bypasses prefetch gate")
        let original = try XCTUnwrap(first.image)
        XCTAssertNil(second.image)
        XCTAssertEqual(starts.withLock { $0 }, [0])

        let points = (0..<4).map { i in
            PKStrokePoint(location: CGPoint(x: center.x + CGFloat(i) * 4, y: center.y), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        board.appendInk(PKStroke(ink: PKInk(.pen, color: .black),
                                 path: PKStrokePath(controlPoints: points, creationDate: Date())))
        board.save()
        XCTAssertEqual(board.status, .saved)
        board.setPDFCoveredByShelf(true)
        scheduler.endNeighbourPDF()
        held = false
        try await waitForRaster(waiting, "Cancelled neighbour leaves the queue")
        XCTAssertTrue(waiting.isCancelled)
        board.positionObjects() // A late layout callback while covered must not resubmit.
        XCTAssertNil(second.renderTask)
        XCTAssertEqual(starts.withLock { $0 }, [0])
        XCTAssertTrue(first.image === original)

        // With the same device gate occupied, a different window still has
        // direct demand. Give it a separate cache to keep our neighbour cold.
        try await scheduler.beginNeighbourPDF()
        held = true
        let other = PDFPageTile(frame: .zero)
        other.renderFixture = (scheduler, DocumentRasterizer())
        other.render(file, page: 1, edge: 256, demanded: true)
        let direct = try XCTUnwrap(other.renderTask)
        try await waitForRaster(direct, "Another window has direct demand")
        XCTAssertNotNil(other.image)
        XCTAssertEqual(starts.withLock { $0 }, [0])

        reopening = true
        board.setPDFCoveredByShelf(false)
        let resumed = try XCTUnwrap(second.renderTask)
        let resume = await XCTWaiter.fulfillment(of: [requeued], timeout: 5)
        XCTAssertEqual(resume, .completed)
        scheduler.endNeighbourPDF()
        held = false
        try await waitForRaster(resumed, "Visible editor resumes prefetch")
        XCTAssertEqual(starts.withLock { $0 }, [0, 1])
        XCTAssertNotNil(second.image)
        XCTAssertTrue(first.image === original)
        XCTAssertEqual(board.blocks.first?.page, 0)
        XCTAssertEqual(board.boardCenter, center)
        XCTAssertEqual(board.drawing.strokes.count, 1)
        board.undo()
        XCTAssertTrue(board.drawing.strokes.isEmpty)
        board.redo()
        XCTAssertEqual(board.drawing.strokes.count, 1)
        board.save()
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)
    }
}
#endif
