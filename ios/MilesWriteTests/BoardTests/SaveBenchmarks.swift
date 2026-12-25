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
        let acknowledgmentWaitMS: Double?
        let cpuMS: Double?
        let footprintMB: Double?
        let storage: BoardStore.SaveMetrics
        var inlinePDFBytes: Int? = nil
    }

    enum Trigger { case inactivity, scheduled }
    let meter = OSAllocatedUnfairLock(initialState: BoardStore.SaveMetrics())
    private var rows = [Sample]()

    func capture(_ scenario: String, _ iteration: Int = 1, saving board: CanvasController? = nil,
                 trigger: Trigger = .inactivity, inlinePDF: Data? = nil,
                 _ action: () throws -> Void) async throws {
        meter.withLock { $0 = BoardStore.SaveMetrics() }
        let cpu = Darwin.clock()
        let start = ProcessInfo.processInfo.systemUptime
        try action()
        let actionEnd = ProcessInfo.processInfo.systemUptime
        var waitMS: Double?
        if let board {
            // Wait for the actual acknowledgment. Recording queue and writer
            // intervals inside the snapshot avoids measuring the waiter's wakeup.
            XCTAssertEqual(board.status, .pending, scenario)
            let terminal = XCTestExpectation(description: scenario)
            let received = OSAllocatedUnfairLock(initialState: Double?.none)
            let observation = board.$status.first { $0 == .saved || $0 == .failed }
                .sink { _ in
                    let elapsed = (ProcessInfo.processInfo.systemUptime - actionEnd) * 1000
                    received.withLock { $0 = elapsed }
                    terminal.fulfill()
                }
            defer { observation.cancel() }
            if board.inkBusy {
                // PencilKit closes this transaction on the next main-queue turn.
                await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.async { next.resume() }
                }
                XCTAssertFalse(board.inkBusy)
            }
            if trigger == .inactivity { board.saveForInactivity() }
            let result = await XCTWaiter.fulfillment(of: [terminal], timeout: 10)
            XCTAssertEqual(result, .completed, scenario)
            guard board.status == .saved else {
                XCTFail("Save did not complete for \(scenario): \(board.status)")
                throw CocoaError(.fileWriteUnknown)
            }
            waitMS = try XCTUnwrap(received.withLock { $0 })
        }
        let endCPU = Darwin.clock()
        let unavailable = clock_t(truncatingIfNeeded: -1)
        let data = meter.withLock { $0 }
        var row = Sample(scenario: scenario, iteration: iteration, actionMS: (actionEnd - start) * 1000,
                         acknowledgmentWaitMS: waitMS,
                         cpuMS: endCPU >= cpu && cpu != unavailable && endCPU != unavailable
                             ? Double(endCPU - cpu) * 1000 / Double(CLOCKS_PER_SEC) : nil,
                         footprintMB: PerformanceDiagnostics.memoryMB(), storage: data)
        if let board {
            XCTAssertEqual(data.checkpoints + data.journals, 1, scenario)
            XCTAssertEqual(data.encodedBytes, data.writtenBytes, scenario)
            XCTAssertGreaterThan(data.writtenBytes, 0, scenario)
            if let inlinePDF {
                // A single embedded document in a binary plist. Examine only
                // the file just written, after every timing sample is frozen.
                let file = data.checkpoints == 1 ? board.store.url : board.store.url.appendingPathExtension("ink")
                let payload = try Data(contentsOf: file)
                XCTAssertEqual(payload.count, data.writtenBytes, scenario)
                let embedded = payload.range(of: inlinePDF)
                XCTAssertEqual(embedded != nil, data.checkpoints == 1, scenario)
                if let embedded {
                    XCTAssertNil(payload.range(of: inlinePDF, in: embedded.upperBound..<payload.endIndex), scenario)
                }
                row.inlinePDFBytes = embedded?.count ?? 0
            }
        }
        rows.append(row)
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

extension BoardTests {
    @MainActor
    func testScheduledAutosaveCoalescesEraserCallbacksAndKeepsThePDFOnZoom() async throws {
        let box = CGRect(x: 0, y: 0, width: 480, height: 640)
        let bytes = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            for page in 0..<12 {
                context.beginPage()
                context.cgContext.fill(CGRect(x: 20, y: 30 * page, width: 100, height: 8))
            }
        }
        let pdf = BoardBlock(kind: .pdf, frame: box.offsetBy(dx: 3750, dy: 2960), data: bytes,
                             pdfSizes: Array(repeating: box.size, count: 12))
        let ink = benchmarkInk(2_000)
        var scene = Board(drawing: ink, center: pdf.focusCenter, blocks: [pdf], paper: .plain)
        scene.tools.lastTool = Instrument.eraser.web
        try store.save(scene, sharePDF: false)
        let samples = SaveSamples()
        store.saveMeter = samples.meter
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.instrument == .eraser else {
            return XCTFail("The stored eraser fixture did not open with the expected tool")
        }
        let dates = board.canvas.drawing.strokes.map { $0.path.creationDate }
        guard dates.count == 2_000 else { return XCTFail("Loaded \(dates.count) strokes") }
        let changes = 12, removed = 5
        for pass in 1...2 {
            let prior = board.contentRevision
            let before = try store.journalFiles()
            // One continuous gesture per burst. Feed successive PencilKit
            // results and let the real debounce and writer finish unassisted.
            try await samples.capture("erase-burst-autosave", pass, saving: board,
                                      trigger: .scheduled, inlinePDF: bytes) {
                board.canvasViewDidBeginUsingTool(board.canvas)
                var drawing = board.canvas.drawing
                guard drawing.strokes.count >= changes * removed else { throw CocoaError(.fileReadCorruptFile) }
                for _ in 0..<changes {
                    drawing.strokes.removeLast(removed)
                    board.canvas.drawing = drawing
                    board.canvasViewDrawingDidChange(board.canvas)
                }
                board.canvasViewDidEndUsingTool(board.canvas)
            }
            XCTAssertEqual(board.contentRevision - prior, changes)
            let metrics = samples.meter.withLock { $0 }
            XCTAssertEqual(metrics.snapshots, 1)
            XCTAssertEqual(metrics.checkpoints, 1)
            let after = try store.journalFiles()
            XCTAssertNotEqual(after.base, before.base)
            XCTAssertNil(after.suffix)
            let saved = try store.load()
            XCTAssertEqual(saved.blocks.first?.data, bytes)
            let retained = dates.dropLast(changes * removed * pass)
            XCTAssertTrue(saved.drawing.strokes.map { $0.path.creationDate }.elementsEqual(retained))
            XCTAssertEqual(try store.loadPrevious().drawing.strokes.count, dates.count - changes * removed * (pass - 1))
        }

        let checkpoint = try Data(contentsOf: store.url)
        try await samples.capture("zoom-autosave", saving: board, trigger: .scheduled, inlinePDF: bytes) {
            board.setZoom(1.5)
        }
        XCTAssertEqual(samples.meter.withLock { $0.journals }, 1)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        let restored = try store.load()
        XCTAssertEqual(restored.zoom, 1.5)
        XCTAssertEqual(restored.center, board.boardCenter)
        XCTAssertEqual(restored.blocks.first?.data, bytes)
        XCTAssertEqual(restored.drawing.strokes.count, dates.count - 2 * changes * removed)
        try samples.report(in: self)
    }
}
