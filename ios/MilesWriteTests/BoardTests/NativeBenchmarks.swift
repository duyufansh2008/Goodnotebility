import AVFoundation
import Darwin
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

/// All recorded values are scalars from a synthetic fixture. CPU is for the
/// process over the whole span. Footprint is a final snapshot, not peak RSS.
@MainActor
private struct BenchmarkSpan {
    private let cpu = Darwin.clock()
    private let start = ProcessInfo.processInfo.systemUptime

    func report(_ scenario: String, _ details: [String: Double]) throws {
        let process = ProcessInfo.processInfo
        var row = details
        row["elapsedMS"] = (process.systemUptime - start) * 1000
        let end = Darwin.clock(), unavailable = clock_t(truncatingIfNeeded: -1)
        if end >= cpu, end != unavailable, cpu != unavailable {
            row["cpuMS"] = Double(end - cpu) * 1000 / Double(CLOCKS_PER_SEC)
        }
        row["footprintMB"] = PerformanceDiagnostics.memoryMB()
        row["thermal"] = Double(process.thermalState.rawValue)
        row["lowPower"] = process.isLowPowerModeEnabled ? 1 : 0
        let json = try JSONEncoder().encode(row)
        print("native-benchmark-v1 \(scenario) " + String(decoding: json, as: UTF8.self))
    }
}

/// Drive an editor through the same viewport updates as programmatic navigation.
/// These are simulator callback intervals, not physical frame presentation times.
@MainActor
private final class PDFPanSample: NSObject {
    let board: CanvasController
    let first: CGPoint
    let last: CGPoint
    let done = XCTestExpectation(description: "Reached final PDF page")
    var start: Double?
    var previous: Double?
    var intervals = [Double]()
    var targets = [Double]()
    var zoomStep = 0
    var mainMS = 0.0

    init(board: CanvasController, first: CGPoint, last: CGPoint) {
        self.board = board
        self.first = first
        self.last = last
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = ProcessInfo.processInfo.systemUptime
        if let previous {
            intervals.append((now - previous) * 1000)
            targets.append((link.targetTimestamp - link.timestamp) * 1000)
        }
        previous = now
        if start == nil { start = now }
        let progress = min(1, (now - (start ?? now)) / 60)
        let step = Int(progress * 20)
        if step > zoomStep {
            zoomStep = step
            board.setZoom(step.isMultiple(of: 2) ? 1 : 2)
        }
        board.go(to: CGPoint(x: first.x, y: first.y + CGFloat(progress) * (last.y - first.y)), animated: false)
        mainMS += (ProcessInfo.processInfo.systemUptime - now) * 1000
        if progress == 1 {
            link.invalidate()
            done.fulfill()
        }
    }

    func run() async throws {
        let span = BenchmarkSpan()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        defer { link.invalidate() }
        link.add(to: .main, forMode: .common)
        let result = await XCTWaiter.fulfillment(of: [done], timeout: 90)
        XCTAssertEqual(result, .completed)
        guard result == .completed else { throw CancellationError() }
        let slow = zip(intervals, targets).filter { $0.0 > $0.1 * 1.5 }.count
        try span.report("pan", ["operations": Double(intervals.count), "overruns": Double(slow), "mainMS": mainMS])
        for i in stride(from: 0, to: intervals.count, by: 64) {
            let end = min(i + 64, intervals.count)
            let data = try JSONEncoder().encode(["intervalMS": Array(intervals[i..<end]), "targetMS": Array(targets[i..<end])])
            print("native-benchmark-v1 frames " + String(decoding: data, as: UTF8.self))
        }
    }
}

extension BoardTests {
    @MainActor
    func testPDFAndSearchFixturesPreserveTheRequestedPageAndText() async throws {
        let extended = ProcessInfo.processInfo.environment["MILESWRITE_BENCHMARKS"] == "1"
        let pages = extended ? 120 : 2
        let box = CGRect(x: 0, y: 0, width: 512, height: 720)
        let bytes = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            for page in 0..<pages {
                context.beginPage()
                for i in 0..<50 {
                    context.cgContext.fill(CGRect(x: 10, y: 14 * i, width: 50 + (page + i) % 420, height: 2))
                }
            }
        }
        let frame = box.offsetBy(dx: 3800, dy: 2048)
        var pdf = BoardBlock(kind: .pdf, frame: frame, data: bytes, pdfSizes: Array(repeating: box.size, count: pages))
        let raster = DocumentRasterizer()
        for index in (extended ? [0, 30, 60, 90, 119] : [1]) {
            pdf.page = index
            let span = BenchmarkSpan()
            let image = await raster.image(pdf, preferredEdge: 512)
            let cached = await raster.image(pdf, preferredEdge: 512)
            XCTAssertNotNil(image)
            XCTAssertTrue(cached === image)
            if extended {
                try span.report("raster", ["operations": 2, "hits": cached === image ? 1 : 0,
                                           "first": Double(index), "processedBytes": Double(bytes.count)])
            }
        }
        await raster.releasePDF()
        let book = shelfBook()
        let hit = BoardBlock(kind: .text, text: "uniquephysicslesson")
        let others = (0..<(extended ? 500 : 2)).map { BoardBlock(kind: .text, text: "Chapter \($0)") }
        try book.store.save(Board(blocks: [hit] + others))
        let index = BoardSearchIndex()
        for run in 1...(extended ? 5 : 1) {
            let span = BenchmarkSpan()
            let found = try await index.search(book, query: "uniquephysicslesson", recognize: false, limit: 5)
            if extended { try span.report("search", ["first": Double(run), "hits": Double(found.count)]) }
            XCTAssertEqual(found.compactMap(\.block), [hit.id])
        }

        // The regular suite always exercises the round trip above. Longer
        // offline loads are additive and only run in the fixed diagnostic.
        guard extended else { return }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 90)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 90))
            ("Physics 123" as NSString).draw(at: CGPoint(x: 20, y: 12),
                withAttributes: [.font: UIFont.systemFont(ofSize: 46), .foregroundColor: UIColor.black])
        }
        let scan = try XCTUnwrap(image.cgImage)
        let vision = BenchmarkSpan()
        // Honor the existing power gate. No download and no fallback model.
        let text = try? await Task.detached { try BoardSearchIndex.tutorText(scan) }.value
        try vision.report("vision", ["available": text == nil ? 0 : 1, "hits": text?.contains("123") == true ? 1 : 0])

        let last = pdf.focusCenter
        pdf.page = 0
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf], paper: .plain))
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        try await PDFPanSample(board: board, first: pdf.focusCenter, last: last).run()
        board.scrollViewDidEndDecelerating(board.canvas)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, pages - 1)
        try await captureAlongsideInk(board)
    }

    @MainActor
    private func captureAlongsideInk(_ board: CanvasController) async throws {
        let directory = store.url.deletingLastPathComponent().appending(path: "SyntheticAudio")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let span = BenchmarkSpan()
        let epoch = ContinuousClock.now
        // Isolate the concurrent AAC load. No AVAudioSession, input node,
        // permission request, external speech engine or host microphone.
        let encoding = Task.detached {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: AudioCapture.rate, channels: 1))
            let scratch = RecordingOutputScratch(format: format)
            let file = try AVAudioFile(forWriting: directory.appending(path: "synthetic.m4a"), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioCapture.rate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000
            ])
            for i in 0..<60 {
                try await Task.sleep(until: epoch + .milliseconds(i * 100), clock: .continuous)
                let buffer = try XCTUnwrap(scratch.prepare(capacity: 1600))
                buffer.frameLength = 1600
                let data = try XCTUnwrap(buffer.floatChannelData)[0]
                for j in 0..<1600 { data[j] = j.isMultiple(of: 32) ? 0.2 : 0 }
                try file.write(from: buffer)
            }
        }
        defer { encoding.cancel() }
        var active = 0.0
        for i in 0..<60 {
            try await Task.sleep(until: epoch + .milliseconds(i * 100), clock: .continuous)
            let begin = ProcessInfo.processInfo.systemUptime
            let stroke = sample().transformed(using: CGAffineTransform(
                translationX: board.inkOrigin.x, y: board.inkOrigin.y + board.boardCenter.y - 4100 + CGFloat(i)))
            board.canvasViewDidBeginUsingTool(board.canvas)
            var drawing = board.canvas.drawing
            drawing.strokes.append(contentsOf: stroke.strokes)
            board.canvas.drawing = drawing
            board.canvasViewDrawingDidChange(board.canvas)
            board.canvasViewDidEndUsingTool(board.canvas)
            active += (ProcessInfo.processInfo.systemUptime - begin) * 1000
        }
        try await encoding.value
        board.save()
        try span.report("audioInk", ["operations": 60, "mainMS": active])
        XCTAssertEqual(try store.load().drawing.strokes.count, 60)
        let clips = try AudioCapture.clips(in: directory)
        XCTAssertEqual(clips.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(clips.first).duration, 5)
    }
}
