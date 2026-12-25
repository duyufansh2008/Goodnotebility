import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    // Measure unchanged callbacks on the same editor and drawing. The control
    // restores the previous eager count read. Keep the result observable and
    // alternate order to avoid always charging warmup to the same code path.
    @MainActor
    func testRepeatedNativeCallbacksKeepLargeDrawingAndRevisionUnchanged() throws {
        struct Sample: Encodable {
            let strokes, iteration, callbacks: Int
            let eagerCountMS, deferredCountMS, comparisonMS: Double
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ink = PKInk(.pen, color: .black)
        let callbacks = 8
        var rows = [Sample]()
        for count in [2_000, 10_000] {
            let store = BoardStore(url: root.appending(path: "\(count).mwpk"))
            let strokes = (0..<count).map { i in
                mark(CGPoint(x: (i % 100) * 16, y: (i / 100) * 16), ink,
                     date: Date(timeIntervalSince1970: Double(i)), seed: UInt32(i + 1))
            }
            try store.save(Board(drawing: PKDrawing(strokes: strokes), paper: .plain))
            let editor = makeBoard(store.url)
            XCTAssertTrue(editor.ready)
            let files = try store.journalFiles()
            let revision = editor.contentRevision
            let original = editor.canvas.drawing
            XCTAssertEqual(original.strokes.count, count)

            @MainActor func duration(eager: Bool) -> Double {
                var total = 0
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<callbacks {
                    if eager { total += editor.observedDrawing.strokes.count }
                    editor.canvasViewDrawingDidChange(editor.canvas)
                }
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                XCTAssertEqual(total, eager ? callbacks * count : 0)
                return ms
            }
            _ = duration(eager: false)
            _ = duration(eager: true)
            for iteration in 1...6 {
                let eagerFirst = iteration.isMultiple(of: 2)
                let first = duration(eager: eagerFirst)
                let second = duration(eager: !eagerFirst)
                var changed = 0
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<callbacks where editor.hasUnreportedInk { changed += 1 }
                let comparison = (ProcessInfo.processInfo.systemUptime - start) * 1000
                XCTAssertEqual(changed, 0)
                rows.append(Sample(strokes: count, iteration: iteration, callbacks: callbacks,
                                   eagerCountMS: eagerFirst ? first : second,
                                   deferredCountMS: eagerFirst ? second : first, comparisonMS: comparison))
            }
            XCTAssertEqual(editor.contentRevision, revision)
            XCTAssertEqual(editor.status, .saved)
            XCTAssertEqual(editor.canvas.drawing, original)
            XCTAssertEqual(editor.canvas.accessibilityValue, String(count))
            XCTAssertEqual(try store.journalFiles(), files)
        }
        #if targetEnvironment(simulator)
        let platform = "simulator"
        #else
        let platform = "device"
        #endif
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        let label = "native-ink-v1 \(platform) \(configuration) iOS-\(UIDevice.current.systemVersion) n=\(rows.count)"
        print(label)
        for line in lines { print("native-ink-v1 \(line)") }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = label + ".jsonl"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testUnchangedToolEndStillSettlesOriginalInkWithoutAnotherEdit() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BoardStore(url: root.appending(path: "dark.mwpk"))
        try store.save(Board(paper: .dark))
        let editor = makeBoard(store.url)
        XCTAssertTrue(editor.darkPaper)
        let tool = try XCTUnwrap(editor.canvas.tool as? PKInkingTool)
        editor.canvasViewDidBeginUsingTool(editor.canvas)
        let point = CGPoint(x: editor.inkOrigin.x + 100, y: editor.inkOrigin.y + 100)
        let stroke = mark(point, PKInk(tool.inkType, color: tool.color))
        editor.canvas.drawing = PKDrawing(strokes: [stroke])
        editor.canvasViewDrawingDidChange(editor.canvas)
        let revision = editor.contentRevision
        XCTAssertTrue(editor.hasNativeContact)
        XCTAssertFalse(editor.hasUnreportedInk)
        editor.canvasViewDidEndUsingTool(editor.canvas)
        editor.canvasViewDrawingDidChange(editor.canvas)
        XCTAssertFalse(editor.hasNativeContact)
        XCTAssertEqual(editor.contentRevision, revision)
        XCTAssertEqual(editor.canvas.drawing.strokes.first?.ink.color.inkHex, "#FFFFFF")
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.load().drawing.strokes.map { $0.ink.color.inkHex }, ["#000000"])
    }
}
