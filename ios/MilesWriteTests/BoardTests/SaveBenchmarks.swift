import Combine
import Darwin
import os
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

/// One sample per operation. Keep logging, attachment encoding and correctness
/// reads out of all measured intervals. No hardware-dependent pass thresholds.
@MainActor
private final class SaveSamples {
    private struct Sample: Encodable {
        let scenario: String
        let iteration: Int
        let actionMS: Double
        let cpuMS: Double?
        let footprintMB: Double?
        let storage: BoardStore.SaveMetrics
    }

    let meter = OSAllocatedUnfairLock(initialState: BoardStore.SaveMetrics())
    private var rows = [Sample]()

    func capture(_ scenario: String, _ iteration: Int = 1, saving board: CanvasController? = nil,
                 _ action: () throws -> Void) async throws {
        meter.withLock { $0 = BoardStore.SaveMetrics() }
        let cpu = Darwin.clock()
        let start = ProcessInfo.processInfo.systemUptime
        try action()
        let actionMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        if let board {
            // Wait for the actual acknowledgment. Recording queue and writer
            // intervals inside the snapshot avoids measuring the waiter's wakeup.
            XCTAssertEqual(board.status, .pending, scenario)
            let terminal = XCTestExpectation(description: scenario)
            let observation = board.$status.first { $0 == .saved || $0 == .failed }
                .sink { _ in terminal.fulfill() }
            defer { observation.cancel() }
            if board.inkBusy {
                // PencilKit closes this transaction on the next main-queue turn.
                await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.async { next.resume() }
                }
                XCTAssertFalse(board.inkBusy)
            }
            board.saveForInactivity()
            let result = await XCTWaiter.fulfillment(of: [terminal], timeout: 10)
            XCTAssertEqual(result, .completed, scenario)
            guard board.status == .saved else {
                XCTFail("Save did not complete for \(scenario): \(board.status)")
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let endCPU = Darwin.clock()
        let unavailable = clock_t(truncatingIfNeeded: -1)
        let data = meter.withLock { $0 }
        rows.append(Sample(scenario: scenario, iteration: iteration, actionMS: actionMS,
                           cpuMS: endCPU >= cpu && cpu != unavailable && endCPU != unavailable
                               ? Double(endCPU - cpu) * 1000 / Double(CLOCKS_PER_SEC) : nil,
                           footprintMB: PerformanceDiagnostics.memoryMB(), storage: data))
        if board != nil {
            XCTAssertEqual(data.checkpoints + data.journals, 1, scenario)
            XCTAssertEqual(data.encodedBytes, data.writtenBytes, scenario)
            XCTAssertGreaterThan(data.writtenBytes, 0, scenario)
        }
    }

    func report(in test: XCTestCase) throws {
        #if targetEnvironment(simulator)
        let target = "simulator"
        #else
        let target = "device"
        #endif
        let environment = "\(target) Debug iOS-\(UIDevice.current.systemVersion)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        print("native-save-v1 \(environment) n=\(rows.count)")
        for line in lines { print("native-save-v1 \(line)") }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = "native-save-v1 \(environment).jsonl"
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}

extension BoardTests {
    private func benchmarkInk(_ count: Int) -> PKDrawing {
        let nib = PKInk(.pen, color: .black)
        let points = (0..<12).map { i in
            PKStrokePoint(location: CGPoint(x: i, y: i % 3), timeOffset: Double(i) / 120,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: (0..<count).map { i in
            let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(i)))
            let dx = CGFloat(3800 + (i % 32) * 18), dy = CGFloat(3000 + (i / 32) * 12)
            return PKStroke(ink: nib, path: path, transform: CGAffineTransform(translationX: dx, y: dy),
                            mask: nil, randomSeed: UInt32(i + 1))
        })
    }

    @MainActor
    func testThirtyContinuousPDFScrollStopsPreserveInkViewportAndOriginal() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        let rect = CGRect(x: 3968, y: 2048, width: 256, height: 128)
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: rect.size)).pdfData { context in
            for index in 0...30 {
                context.beginPage()
                context.cgContext.fill(CGRect(x: index * 6, y: 10, width: 4, height: 20))
            }
        }
        var document = BoardBlock(id: "reader", kind: .pdf, frame: rect, data: pdf, pdfSizes: Array(repeating: rect.size, count: 31))
        let ink = benchmarkInk(200)
        try store.save(Board(drawing: ink, center: document.focusCenter, blocks: [document], paper: .plain))
        let checkpoint = try Data(contentsOf: store.url)
        let samples = SaveSamples()
        store.saveMeter = samples.meter
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        for index in 1...30 {
            document.page = index
            let center = document.focusCenter
            try await samples.capture("continuous-pdf-scroll-stop", index, saving: board) {
                board.go(to: center, animated: false)
                let coast = index.isMultiple(of: 2)
                board.scrollViewDidEndDragging(board.canvas, willDecelerate: coast)
                if coast { board.scrollViewDidEndDecelerating(board.canvas) }
            }
            XCTAssertEqual(board.blocks.first?.page, index)
            let metrics = samples.meter.withLock { $0 }
            XCTAssertEqual(metrics.journals, 1)
            XCTAssertEqual(metrics.checkpoints, 0)
            XCTAssertEqual(metrics.snapshots, 1)
            XCTAssertEqual(metrics.reusedInkArchives, index == 1 ? 0 : 1)
            // A second end callback on the same page must not dirty the book.
            board.scrollViewDidEndDecelerating(board.canvas)
            XCTAssertEqual(board.status, .saved)
        }
        try samples.report(in: self)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        let loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.id, document.id)
        XCTAssertEqual(loaded.blocks.first?.page, 30)
        XCTAssertEqual(loaded.blocks.first?.data, pdf)
        XCTAssertEqual(loaded.drawing.strokes.count, 200)
        XCTAssertEqual(loaded.drawing.bounds.midY, ink.bounds.midY, accuracy: 1)
        XCTAssertEqual(loaded.center, board.boardCenter)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertEqual(reopened.blocks.first?.page, 30)
        XCTAssertEqual(reopened.boardCenter.y, document.focusCenter.y, accuracy: 1)
    }

    @MainActor
    func testEditorSaveSamplesRoundTripAfterAppendPanEraseHistoryAndSwitch() async throws {
        try store.save(Board(drawing: benchmarkInk(200), paper: .plain))
        let samples = SaveSamples()
        store.saveMeter = samples.meter
        let board = openBoard()
        if !board.ready { board.restore() }
        let nibs = benchmarkInk(200).transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y + 400))
        for batch in 0..<4 {
            try await samples.capture("append-50", batch + 1, saving: board) {
                board.canvasViewDidBeginUsingTool(board.canvas)
                var drawing = board.canvas.drawing
                drawing.strokes.append(contentsOf: nibs.strokes.dropFirst(batch * 50).prefix(50))
                board.canvas.drawing = drawing
                board.canvasViewDrawingDidChange(board.canvas)
                board.canvasViewDidEndUsingTool(board.canvas)
            }
            XCTAssertEqual(try store.load().drawing.strokes.count, 250 + batch * 50)
        }
        try await samples.capture("pan-zoom", saving: board) {
            board.setZoom(1.5)
            board.go(to: CGPoint(x: 4200, y: 3800), animated: false)
        }
        XCTAssertEqual(try store.load().center, board.boardCenter)
        try await samples.capture("tool", saving: board) { board.instrument = .eraser }
        XCTAssertEqual(try store.load().tools.lastTool, "eraser")
        try await samples.capture("erase-50", saving: board) {
            board.canvasViewDidBeginUsingTool(board.canvas)
            var drawing = board.canvas.drawing
            drawing.strokes.removeLast(50)
            board.canvas.drawing = drawing
            board.canvasViewDrawingDidChange(board.canvas)
            board.canvasViewDidEndUsingTool(board.canvas)
        }
        XCTAssertEqual(try store.load().drawing.strokes.count, 350)
        try await samples.capture("dark-paper", saving: board) { board.paper = .dark }
        let note = BoardBlock(id: "note", kind: .text, text: "Fixture")
        try await samples.capture("object", saving: board) { board.apply(note) }
        try await samples.capture("undo", saving: board) { board.undo() }
        XCTAssertTrue(try store.load().blocks.isEmpty)
        try await samples.capture("redo", saving: board) { board.redo() }
        XCTAssertEqual(try store.load().blocks.first?.id, note.id)
        board.setZoom(2)
        try await samples.capture("synchronous-switch-flush") { board.save() }
        XCTAssertEqual(board.status, .saved)
        XCTAssertEqual(samples.meter.withLock { $0.checkpoints }, 1)
        try samples.report(in: self)
        let loaded = try store.load()
        XCTAssertEqual(loaded.paper, .dark)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(loaded.drawing.strokes.count, 350)
        XCTAssertEqual(loaded.blocks.first?.text, note.text)
    }

    @MainActor
    func testReadingDepartureAndFullSaveOnTheSameAnnotatedPDF() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        let frame = CGRect(x: 3900, y: 2600, width: 400, height: 600)
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: frame.size)).pdfData { context in
            for i in 0...8 {
                context.beginPage()
                context.cgContext.fill(CGRect(x: 30, y: i * 30, width: 160, height: 12))
            }
        }
        var pdf = BoardBlock(kind: .pdf, frame: frame, data: bytes, pdfSizes: Array(repeating: frame.size, count: 9))
        let ink = benchmarkInk(2000)
        try store.save(Board(drawing: ink, center: pdf.focusCenter, blocks: [pdf], paper: .plain))
        let samples = SaveSamples()
        store.saveMeter = samples.meter
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        for page in 1...8 {
            let before = try store.journalFiles()
            pdf.page = page
            board.go(to: pdf.focusCenter, animated: false)
            board.scrollViewDidEndDecelerating(board.canvas)
            XCTAssertEqual(board.blocks.first?.page, page)
            XCTAssertEqual(board.status, .pending)
            // Counterbalance the order of both paths in successive pairs.
            let journal = [1, 4, 5, 8].contains(page)
            let name = journal ? "reading-departure" : "reading-full"
            try await samples.capture(name, (page + 1) / 2) {
                if journal { board.saveBeforeNotebookDeparture() }
                else { board.save() }
            }
            XCTAssertEqual(board.status, .saved)
            let metrics = samples.meter.withLock { $0 }
            XCTAssertEqual(metrics.checkpoints, journal ? 0 : 1)
            XCTAssertEqual(metrics.journals, journal ? 1 : 0)
            XCTAssertEqual(metrics.encodedBytes, metrics.writtenBytes)
            let after = try store.journalFiles()
            XCTAssertEqual(before.base == after.base, journal)
            let size = try XCTUnwrap(journal ? after.suffix?.size : after.base?.size)
            XCTAssertEqual(metrics.writtenBytes, Int(size))
            if journal { XCTAssertLessThan(size, try XCTUnwrap(before.base?.size)) }
            let loaded = try store.load()
            XCTAssertEqual(loaded.blocks.first?.page, page)
            XCTAssertEqual(loaded.blocks.first?.data, bytes)
            XCTAssertEqual(loaded.center, board.boardCenter)
            XCTAssertEqual(loaded.drawing.strokes.count, 2000)
            if !journal { XCTAssertEqual(try store.loadPrevious().blocks.first?.page, page - 1) }
        }
        try samples.report(in: self)
        let committed = try store.journalFiles()
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(try store.journalFiles(), committed)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertEqual(reopened.blocks.first?.page, 8)
        XCTAssertEqual(reopened.boardCenter, board.boardCenter)
        XCTAssertEqual(reopened.drawing.strokes.count, 2000)
        // Replayed journals have no live append ticket until compaction.
        reopened.setZoom(1.5)
        reopened.saveBeforeNotebookDeparture()
        XCTAssertNotEqual(try store.journalFiles().base, committed.base)
        XCTAssertEqual(try store.load().blocks.first?.page, 8)
        XCTAssertEqual(try store.load().zoom, 1.5)
        XCTAssertEqual(try store.loadPrevious().blocks.first?.page, 8)
    }

    @MainActor
    func testSyntheticStorageOpenAndCheckpointSamples() async throws {
        let samples = SaveSamples()
        store.saveMeter = samples.meter
        for count in [200, 2000, 10000] {
            // Stroke and object scaling in isolation, without simulating a
            // particular PDF, application launch, or a cold filesystem cache.
            let drawing = benchmarkInk(count)
            let objects = (0..<(count / 20)).map { index in
                BoardBlock(id: "block-\(index)", kind: .text, text: "Fixture \(index)")
            }
            try await samples.capture("checkpoint-\(count)") {
                try store.save(Board(drawing: drawing, blocks: objects))
            }
            let size = try XCTUnwrap(store.journalFiles().base?.size)
            let metrics = samples.meter.withLock { $0 }
            XCTAssertEqual(metrics.checkpoints, 1)
            XCTAssertEqual(metrics.journals, 0)
            XCTAssertEqual(metrics.writtenBytes, Int(size))
            XCTAssertEqual(metrics.encodedBytes, Int(size))
            for iteration in 1...3 {
                var loaded = Board()
                try await samples.capture("store-open-\(count)", iteration) { loaded = try store.load() }
                XCTAssertEqual(loaded.drawing.strokes.count, count)
                XCTAssertEqual(loaded.blocks.count, objects.count)
                XCTAssertEqual(loaded.blocks.last?.text, objects.last?.text)
            }
        }
        try samples.report(in: self)
    }

    func testSaveMetricsSeparateEncodedJournalFromFailedAndSuccessfulWrites() throws {
        let base = try store.save(Board(drawing: sample()))
        let checkpoint = try Data(contentsOf: store.url)
        let before = try store.journalFiles()
        let meter = OSAllocatedUnfairLock(initialState: BoardStore.SaveMetrics())
        store.saveMeter = meter
        store.beforeWrite = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 2, center: .zero, base: base, expected: before))
        XCTAssertEqual(try store.journalFiles(), before)
        let failure = meter.withLock { $0 }
        XCTAssertGreaterThan(failure.encodedBytes, 0)
        XCTAssertEqual(failure.writtenBytes, 0)
        XCTAssertEqual(failure.journals, 0)
        store.beforeWrite = nil
        meter.withLock { $0 = BoardStore.SaveMetrics() }
        let receipt = try store.saveSuffix([], zoom: 2, center: .zero, base: base, expected: before)
        let bytes = try Data(contentsOf: store.url.appendingPathExtension("ink"))
        let success = meter.withLock { $0 }
        XCTAssertEqual(receipt, try store.journalFiles())
        XCTAssertEqual(success.encodedBytes, bytes.count)
        XCTAssertEqual(success.writtenBytes, bytes.count)
        XCTAssertEqual(success.checkpoints, 0)
        XCTAssertEqual(success.journals, 1)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        store.saveMeter = nil
        XCTAssertEqual(try store.load().zoom, 2)
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)
    }
}
